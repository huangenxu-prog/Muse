"""MUSE Server native manager backend. Never prints credentials or changes Caddy."""
import hashlib
import ipaddress
import re
import stat
import http.client
import json
import os
import plistlib
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from launch_muse_macos import read_key

LABEL="com.museai.gateway.manager"
HOME=Path.home()
SUPPORT=HOME/"Library"/"Application Support"/"MUSE Server"
AGENT=HOME/"Library"/"LaunchAgents"/(LABEL+".plist")
DOMAIN=f"gui/{os.getuid()}"
TARGET=DOMAIN+"/"+LABEL
HERE=Path(__file__).resolve().parent
FILES=("launch_muse_macos.py","muse_gateway.py","start_muse.py","lyrics_worker.py")
SOURCE=HERE if (HERE/FILES[0]).is_file() else HERE.parent
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        return None
OPENER=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())

def runctl(*args):
    return subprocess.run(["/bin/launchctl",*args],capture_output=True,text=True,timeout=15)

def loaded():
    return runctl("print",TARGET).returncode==0

def resolve(v):
    return Path(v).expanduser().resolve()

def local_api(path,key,body=None):
    data=None if body is None else json.dumps(body).encode()
    req=urllib.request.Request("http://127.0.0.1:8001"+path,data=data,headers={"Authorization":"Bearer "+key,"Content-Type":"application/json"})
    try:
        with OPENER.open(req,timeout=3) as r:
            value=json.load(r)
    except urllib.error.HTTPError as e:
        raise RuntimeError("网关返回 HTTP "+str(e.code)) from None
    if value.get("code")!=200 or not isinstance(value.get("data"),dict):
        raise RuntimeError("MUSE API 响应不兼容")
    return value["data"]

def port_free(port):
    with socket.socket() as s:
        s.settimeout(.3)
        return s.connect_ex(("127.0.0.1",port))!=0

def local_host(c):
    # LAN address of the Mac host. Provide it in manager config as "local".
    # Placeholder default only; a real private IPv4 must be configured.
    addr=ipaddress.IPv4Address(c.get("local","192.168.1.2"))
    if not any(addr in ipaddress.IPv4Network(net) for net in ("10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","127.0.0.0/8")):
        raise ValueError("内网地址必须是私有 IPv4 地址")
    return str(addr)

def caddy_reachable(c):
    try:
        with socket.create_connection((local_host(c),8443),timeout=.4):
            return True
    except (OSError,ValueError):
        return False

def command_output(*args):
    try:
        result=subprocess.run(args,capture_output=True,text=True,timeout=3)
        return result.stdout if result.returncode==0 else ""
    except (OSError,subprocess.TimeoutExpired):return ""

def caddy_listener_pids():
    # lsof only examines TCP listeners; never collect command arguments or environment.
    output=command_output("/usr/sbin/lsof","-nP","-iTCP:8443","-sTCP:LISTEN","-Fp")
    pids=set()
    for line in output.splitlines():
        if re.fullmatch(r"p[0-9]+",line):
            pid=int(line[1:])
            comm=command_output("/bin/ps","-p",str(pid),"-o","comm=").strip()
            if Path(comm).name.lower()=="caddy":pids.add(pid)
    return pids

def process_ancestors(pid):
    result={pid}
    for _ in range(8):
        value=command_output("/bin/ps","-p",str(pid),"-o","ppid=").strip()
        if not value.isdigit():break
        pid=int(value)
        if pid<=1 or pid in result:break
        result.add(pid)
    return result

def caddy_agent_labels():
    labels=set()
    for f in sorted((HOME/"Library"/"LaunchAgents").glob("*.plist")):
        try:
            if f.is_symlink() or not f.is_file() or f.stat().st_size>262144:continue
            p=plistlib.loads(f.read_bytes())
            label=p.get("Label","")
            if not isinstance(label,str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,200}",label):continue
            args=p.get("ProgramArguments",[])
            program=p.get("Program") or (args[0] if isinstance(args,list) and args else "")
            if "caddy" in label.lower() or (isinstance(program,str) and Path(program).name.lower()=="caddy"):
                labels.add(label)
        except (OSError,ValueError,TypeError,AttributeError):continue
    return sorted(labels)[:20]

def caddy_agent_pid(label):
    try:
        result=runctl("print",DOMAIN+"/"+label)
        if result.returncode:return None
        # Do not return launchctl output: it can contain the configured API key.
        match=re.search(r"(?m)^\s*pid = ([0-9]+)\s*$",result.stdout)
        return int(match.group(1)) if match else None
    except (OSError,subprocess.TimeoutExpired):return None

def caddy_status(c):
    listeners=caddy_listener_pids()
    info={"caddyRunning":bool(listeners),"caddyRestartable":False}
    if not listeners:
        info["caddyMessage"]="未识别到 Caddy 的 8443 监听进程"
        return info
    ancestors=set()
    for pid in listeners:ancestors.update(process_ancestors(pid))
    matches=[]
    for label in caddy_agent_labels():
        pid=caddy_agent_pid(label)
        if pid in ancestors:matches.append(label)
    if len(listeners)==1:info["caddyPid"]=next(iter(listeners))
    if len(matches)==1 and len(listeners)==1:
        info.update(caddyRestartable=True,caddyLabel=matches[0],caddyMessage="Caddy 正在运行 · 已识别现有 LaunchAgent")
    else:
        info["caddyMessage"]="Caddy 正在运行 · 未唯一确认用户级 LaunchAgent，暂不允许重启"
    return info

def restart_caddy(c):
    before=caddy_status(c)
    if not before.get("caddyRestartable"):
        raise RuntimeError("未唯一确认 Caddy 服务，拒绝重启其他进程")
    # Avoid interrupting a known active creation. Never restart the gateway itself.
    if not port_free(8001):
        try:
            stats=local_api("/v1/muse/stats",configured_admin(c))
        except Exception:
            raise RuntimeError("无法确认创作任务状态，请先验证管理员密钥") from None
        if stats.get("active") or stats.get("jobs",{}).get("queued",0):
            raise RuntimeError("创作任务进行中，请完成后再重启 Caddy")
    label=before["caddyLabel"]
    # Recheck process identity immediately before invoking the existing service.
    latest=caddy_status(c)
    if not latest.get("caddyRestartable") or latest.get("caddyLabel")!=label or latest.get("caddyPid")!=before.get("caddyPid"):
        raise RuntimeError("Caddy 服务状态已变化，请刷新后重试")
    result=runctl("kickstart","-k",DOMAIN+"/"+label)
    if result.returncode:
        raise RuntimeError("Caddy 重启请求失败；原配置未修改")
    deadline=time.monotonic()+15
    while time.monotonic()<deadline:
        after=caddy_status(c)
        if after.get("caddyLabel")==label and after.get("caddyPid")!=before.get("caddyPid") and caddy_reachable(c):
            if c.get("cert"):
                try:
                    checked=tls_check(c)
                    return {"message":"Caddy 已重启。"+checked["message"],"caddyTLSVerified":True}
                except Exception:
                    return {"message":"Caddy 已重启，8443 已恢复；HTTPS 鉴权复检未通过，请查看证书和密钥配置。","caddyTLSVerified":False}
            return {"message":"Caddy 已重启，8443 端口已恢复；尚未验证证书和鉴权。"}
        time.sleep(.5)
    raise RuntimeError("已发出 Caddy 重启请求，但尚未确认 8443 恢复，请检查原服务日志")

def admin_key(root,override=None):
    return read_key(override or root/"muse_data"/"admin_key.txt")[1]

def configured_admin(c):
    return admin_key(resolve(c["root"]),c.get("adminKeyFile") or None)

def owned_plist():
    if AGENT.is_symlink() or not AGENT.is_file():
        return False
    try:
        p=plistlib.loads(AGENT.read_bytes())
        a=p["ProgramArguments"]
        launcher=Path(a[1])
        return p["Label"]==LABEL and launcher.name=="launch_muse_macos.py" and launcher.is_relative_to(SUPPORT/"releases")
    except (OSError,ValueError,KeyError,TypeError,IndexError):
        return False

def validate(c):
    root=resolve(c["root"])
    python=resolve(c["python"])
    if not (root/"acestep"/"api_server.py").is_file() or not (root/"checkpoints"/"acestep-v15-turbo").is_dir():
        raise ValueError("ACE-Step 安装目录或 Turbo 模型不正确")
    if not python.is_file() or not os.access(python,os.X_OK):
        raise ValueError("Python 解释器不存在或无法执行")
    keyfile,_=read_key(c["key"])
    args=["--ace-root",str(root),"--api-key-file",str(keyfile)]
    llama=c.get("llama","").strip()
    model=c.get("model","").strip()
    if bool(llama)!=bool(model):
        raise ValueError("歌词模型及 llama-server 路径须同时填写")
    if llama:
        exe=resolve(llama); gguf=resolve(model)
        if not exe.is_file() or not os.access(exe,os.X_OK) or not gguf.is_file() or gguf.suffix!=".gguf":
            raise ValueError("歌词模型或 llama-server 路径无效")
        args+=["--llama-server",str(exe),"--lyrics-model",str(gguf)]
    conf=root/"muse_data"/"config.json"
    if conf.exists():
        old=json.loads(conf.read_text())
        selected=old.get("lyrics_model","off")
        if isinstance(selected,str) and selected.startswith("gguf:"):
            if not llama or resolve(model).name!=selected[5:]:
                raise ValueError("现有 GGUF 配置须填写原模型与 llama-server 路径，避免破坏歌词服务")
    if c.get("lanAdmin") is True:
        args+=["--lan-admin"]
    # Validate imports using the selected interpreter, without loading weights.
    check=subprocess.run([str(python),"-c","import fastapi,uvicorn; import platform; assert platform.machine()=='arm64'"],cwd=root,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
    if check.returncode:
        raise ValueError("现有 Python 缺少依赖或不是 Apple Silicon 原生解释器")
    return root,python,args

def stage():
    digest=hashlib.sha256()
    for f in FILES:
        digest.update((SOURCE/f).read_bytes())
    release=SUPPORT/"releases"/digest.hexdigest()[:16]
    release.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    if release.exists():
        if any(not (release/f).is_file() or (release/f).read_bytes()!=(SOURCE/f).read_bytes() for f in FILES):
            raise RuntimeError("已安装的网关文件不一致，请检查目录")
        return release
    with tempfile.TemporaryDirectory(dir=release.parent) as temp:
        p=Path(temp)/"payload"; p.mkdir(mode=0o700)
        for f in FILES:
            shutil.copyfile(SOURCE/f,p/f)
            (p/f).chmod(0o600)
        p.rename(release)
    return release

def start(c):
    if loaded():
        raise RuntimeError("管理器服务已运行，若需要更新请先停止")
    if AGENT.exists() and not owned_plist():
        raise RuntimeError("存在同名但非本管理器的 LaunchAgent，拒绝覆盖")
    if not port_free(8001) or not port_free(8002):
        raise RuntimeError("8001 或 8002 已有服务，请先用原方式停止旧网关；不会自动杀进程")
    root,python,args=validate(c)
    release=stage()
    logs=SUPPORT/"logs"; logs.mkdir(parents=True,exist_ok=True,mode=0o700)
    for f in ("gateway.log","gateway-error.log"):
        fd=os.open(logs/f,os.O_WRONLY|os.O_CREAT|os.O_APPEND,0o600);os.close(fd)
        (logs/f).chmod(0o600)
    AGENT.parent.mkdir(parents=True,exist_ok=True)
    env={"ACESTEP_MLX_VAE_FP16":"1","ACESTEP_VAE_DECODE_CHUNK_SIZE":"32"}
    p={"Label":LABEL,"ProgramArguments":[str(python),str(release/"launch_muse_macos.py"),*args],
       "WorkingDirectory":str(root),"RunAtLoad":True,"KeepAlive":True,"ThrottleInterval":15,
       "StandardOutPath":str(logs/"gateway.log"),"StandardErrorPath":str(logs/"gateway-error.log"),
       "EnvironmentVariables":env,"AbandonProcessGroup":False}
    old=AGENT.read_bytes() if AGENT.exists() else None
    fd,tmp=tempfile.mkstemp(dir=AGENT.parent)
    try:
        with os.fdopen(fd,"wb") as out: plistlib.dump(p,out)
        os.replace(tmp,AGENT)
        runctl("enable",TARGET)
        result=runctl("bootstrap",DOMAIN,str(AGENT))
        if result.returncode:
            if loaded():
                runctl("bootout",TARGET)
            if old is None: AGENT.unlink(missing_ok=True)
            else: AGENT.write_bytes(old)
            raise RuntimeError("LaunchAgent 启动失败，请查看系统日志")
    finally:
        Path(tmp).unlink(missing_ok=True)
    return {"message":"已提交启动请求；健康检查通过后才显示运行中。登录自启及异常恢复已启用。"}

def stop(c):
    if not owned_plist():
        raise RuntimeError("未找到本管理器的 LaunchAgent；不会停止其他服务")
    if loaded():
        result=runctl("bootout",TARGET)
        if result.returncode and loaded():
            raise RuntimeError("LaunchAgent 停止失败")
    if loaded():
        raise RuntimeError("LaunchAgent 仍在运行")
    AGENT.unlink(missing_ok=True)
    return {"message":"已停止管理器服务，并关闭下次登录自动启动"}

def status(c):
    is_owned=owned_plist()
    running=loaded()
    result={"managed":is_owned and running,"autoStart":is_owned,"health":False,"occupied":not port_free(8001)}
    result["caddyReachable"]=caddy_reachable(c)
    result.update(caddy_status(c))
    if not result["occupied"]:
        result["message"]="管理器服务启动中" if running else "服务已停止"
        return result
    try:
        key=read_key(c["key"])[1]
        h=local_api("/health",key)
        if h.get("gateway") is not True or h.get("status")!="ok":
            result["message"]="8001 已有服务，但不是 MUSE 网关"
            return result
        result.update(health=True,message="运行中 · "+("管理器托管" if result["managed"] else "外部网关（启停由原服务控制）"),musicReady=bool(h.get("models_initialized")),lyricsReady=bool(h.get("llm_initialized")),lyricsConfigured=bool(h.get("llm_configured")))
        try:
            s=local_api("/v1/muse/stats",configured_admin(c))
            result["jobs"]=s.get("jobs",{})
            result["busy"]=bool(s.get("active") or result["jobs"].get("queued",0))
        except Exception:
            result["adminUnavailable"]=True
    except Exception as e:
        result["message"]="8001 已占用，MUSE 健康检查未通过："+str(e)
    return result

def models(c):
    try:
        return local_api("/v1/muse/config",configured_admin(c))
    except RuntimeError as exc:
        if str(exc)=="网关返回 HTTP 401":
            raise RuntimeError("管理员密钥文件与运行中的网关不匹配；请在设置中自动识别或选择实际 admin_key.txt") from None
        raise

def save_models(c):
    current=models(c)
    if current.get("busy"):
        raise RuntimeError("任务运行中，不允许修改模型")
    settings=c.get("settings",{})
    allowed={"music_model","lyrics_model","device","dtype","audio_format","steps"}
    if not isinstance(settings,dict) or not settings or set(settings)-allowed:
        raise ValueError("模型设置不合法")
    if settings.get("device") not in (None,"auto","cpu"):
        raise ValueError("Apple Silicon 请选择自动或 CPU")
    return local_api("/v1/muse/config",configured_admin(c),settings)

class LocalTLS(http.client.HTTPSConnection):
    def __init__(self,host,local,context):
        super().__init__(host,8443,timeout=4,context=context)
        self.local=local
    def connect(self):
        raw=socket.create_connection((self.local,self.port),self.timeout)
        try:
            self.sock=self._context.wrap_socket(raw,server_hostname=self.host)
        except Exception:
            raw.close()
            raise

def tls_check(c):
    key=read_key(c["key"])[1]
    cert=resolve(c["cert"])
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cafile=str(cert))
    # Public host used as the TLS SNI name. Configure "public" in manager config;
    # placeholder default keeps source free of real network addresses.
    public=c.get("public","public.example.com")
    local=local_host(c)
    def request(path,auth):
        conn=LocalTLS(public,local,ctx)
        try:
            conn.request("GET",path,headers={"Authorization":"Bearer "+auth} if auth is not None else {})
            res=conn.getresponse()
            return res.status,res.read(65536)
        finally:conn.close()
    code,body=request("/health",key)
    if code!=200 or json.loads(body).get("data",{}).get("gateway") is not True or json.loads(body).get("data",{}).get("status")!="ok":
        raise RuntimeError("HTTPS 已建立，但 MUSE 健康接口未通过")
    if request("/health",None)[0]!=401 or request("/health","invalid-test-key")[0]!=401:
        raise RuntimeError("鉴权失败：无密钥或错误密钥未返回 401")
    if request("/v1/muse/config",configured_admin(c))[0] not in (401,403,404):
        raise RuntimeError("管理员接口未被拒绝，请检查 Caddy")
    return {"message":"内网直连 Caddy：证书、正确密钥、错误密钥及管理员接口拒绝验证通过。公网仍需手机5G验收。"}

def detect(c):
    """Read-only discovery in known MUSE locations. Never restart or install."""
    found={}
    notices=[]
    root=resolve(c.get("root") or "~/Desktop/ACE-Step-1.5")
    def valid_root(p):
        return (p/"acestep"/"api_server.py").is_file() and (p/"checkpoints"/"acestep-v15-turbo").is_dir()
    def unique(paths,check):
        result=[]
        for p in paths:
            try:
                p=p.resolve()
                if check(p) and p not in result:result.append(p)
            except (OSError,ValueError):pass
        return result[0] if len(result)==1 else None
    deployed=HOME/".local/share/muse-ace-root"
    if root==resolve(str(HOME/"Desktop"/"ACE-Step-1.5")) and valid_root(deployed):
        root=deployed.resolve()
        found["root"]=str(root)
    if not valid_root(root):
        candidate=unique([deployed,HOME/"Desktop"/"ACE-Step-1.5",*list((HOME/"Desktop").glob("ACE-Step*"))],valid_root)
        if candidate:root=candidate;found["root"]=str(root)
        else:notices.append("ACE-Step 目录需手动确认")
    if valid_root(root):
        found["root"]=str(root)
        def valid_python(p):
            return p.is_file() and os.access(p,os.X_OK)
        old=resolve(c.get("python") or "/nonexistent")
        if valid_python(old):found["python"]=str(old)
        else:
            for p in (root/"python_embeded/bin/python3.11",root/"python_embedded/bin/python3.11",root/".venv/bin/python3"):
                if valid_python(p):found["python"]=str(p.resolve());break
        if "python" not in found:notices.append("Python 路径需手动确认")
    key_path=resolve(c.get("key") or "~/.config/muse/api-key")
    try:
        keypath,key=read_key(key_path)
        found["key"]=str(keypath)
        if not port_free(8001):
            h=local_api("/health",key)
            if not h.get("gateway"):notices.append("当前端口不是 MUSE 网关")
    except Exception:notices.append("访问密钥文件或当前网关需核验")
    default_admin=root/"muse_data"/"admin_key.txt"
    explicit=c.get("adminKeyFile")
    candidate=resolve(explicit) if explicit else default_admin
    try:
        p,key=read_key(candidate)
        if not port_free(8001):
            local_api("/v1/muse/config",key)
        found["adminKeyFile"]=str(p)
    except Exception:
        try:
            p,key=read_key(default_admin)
            if not port_free(8001):local_api("/v1/muse/config",key)
            found["adminKeyFile"]=str(p)
        except Exception:notices.append("管理员密钥未通过验证；请选择运行中网关实际使用的 admin_key.txt")
    # Detect only the small project-specific folders, not the entire home directory.
    lyrics=HOME/"Desktop"/"MUSE-lyrics"
    dirs=[lyrics,root/"muse_data"/"lyrics_models",root/"muse_data"/"llama_cpp"]
    for field,pattern,check in (
        ("llama","llama-server",lambda p:p.is_file() and os.access(p,os.X_OK)),
        ("model","*.gguf",lambda p:p.is_file() and p.suffix==".gguf")):
        if c.get(field) and check(resolve(c[field])):
            found[field]=str(resolve(c[field]))
            continue
        candidates=[]
        for directory in dirs:
            if directory.is_dir():
                for base,subdirs,files in os.walk(directory,followlinks=False):
                    if len(Path(base).relative_to(directory).parts)>=3:subdirs[:]=[]
                    for name in files:
                        from fnmatch import fnmatch
                        if fnmatch(name,pattern):candidates.append(Path(base)/name)
        # Match the actual persisted GGUF selection when there are multiple models.
        if field=="model":
            try:
                selected=json.loads((root/"muse_data"/"config.json").read_text()).get("lyrics_model","")
                if selected.startswith("gguf:"):candidates=[p for p in candidates if p.name==selected[5:]]
            except (OSError,ValueError,AttributeError):pass
        p=unique(candidates,check)
        if p:found[field]=str(p)
    if c.get("cert") and resolve(c["cert"]).is_file():found["cert"]=str(resolve(c["cert"]))
    else:
        def public_ca(p):
            if not p.is_file() or p.stat().st_size>65536:return False
            raw=p.read_bytes()
            return b"BEGIN CERTIFICATE" in raw and b"PRIVATE KEY" not in raw
        p=unique([HOME/"Desktop"/"caddy-root.crt",HOME/"Desktop"/"root.crt"],public_ca)
        if p:found["cert"]=str(p)
    return {"detected":found,"message":"自动识别完成。"+("；".join(notices) if notices else "已识别可用路径，未修改正在运行的服务。")}

def agent_log_paths(label):
    """Read only known agent log destinations, never its environment or arguments."""
    f=HOME/"Library"/"LaunchAgents"/(label+".plist")
    try:
        if f.is_symlink() or not f.is_file() or f.stat().st_size>262144:return {}
        p=plistlib.loads(f.read_bytes())
        if p.get("Label")!=label:return {}
        paths={}
        for key in ("StandardOutPath","StandardErrorPath"):
            value=p.get(key)
            if not isinstance(value,str) or not value:continue
            path=Path(value).expanduser()
            if path.is_absolute():paths[key]=path
        return paths
    except (OSError,ValueError,TypeError,AttributeError):return {}

def usable_log(path):
    try:
        p=path.resolve(strict=True)
        st=p.stat()
        # Do not open arbitrary files from a plist, devices, keys or certificates.
        return stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and (
            p.suffix.lower() in (".log",".out",".err") or p.name.lower().endswith((".stdout",".stderr")))
    except (OSError,ValueError):return False

def log_candidates(c,kind):
    root=resolve(c["root"])
    deployed=HOME/".local/share/muse-ace-root"
    cfg=HOME/".config/muse"
    existing=agent_log_paths("com.muse.gateway")
    managed=agent_log_paths(LABEL)
    caddy=agent_log_paths("com.caddy.server")
    if kind=="engine":
        # WorkBuddy's deployed root takes precedence over a stale desktop default;
        # an explicitly selected different custom root remains first.
        old=root==resolve(str(HOME/"Desktop/ACE-Step-1.5"))
        roots=[deployed,root] if old else [root,deployed]
        return [p/"muse_data"/"engine.log" for p in roots]
    if kind in ("gateway","error"):
        key="StandardOutPath" if kind=="gateway" else "StandardErrorPath"
        fallback=cfg/("gateway.stdout.log" if kind=="gateway" else "gateway.stderr.log")
        own=SUPPORT/"logs"/("gateway.log" if kind=="gateway" else "gateway-error.log")
        # If the manager's own agent is registered use its destinations first.
        # Otherwise prefer the deployed agent, without requiring it to be running.
        primary,secondary=(managed,existing) if managed and loaded() else (existing,managed)
        return [p for p in (primary.get(key),fallback,secondary.get(key),own) if p is not None]
    if kind in ("caddy","caddyError"):
        key="StandardOutPath" if kind=="caddy" else "StandardErrorPath"
        return [caddy[key]] if key in caddy else []
    raise ValueError("日志类型不支持")

def read_logs(c):
    root=resolve(c["root"])
    kind=c.get("logKind") or "engine"
    candidates=log_candidates(c,kind)
    path=next((p.resolve() for p in candidates if usable_log(p)),None)
    if path is None:
        return {"logText":"尚未找到可读日志文件。服务未输出日志或实际日志路径未配置。","logPath":str(candidates[0]) if candidates else None,"logAvailable":False}
    
    # Read only the recent 64 KiB; discard the truncated first line.
    with path.open("rb") as f:
        size=f.seek(0,os.SEEK_END)
        f.seek(max(0,size-65536))
        raw=f.read(65536).decode("utf-8",errors="replace")
    if size>65536:raw=raw.partition("\n")[2]
    for filename in (c.get("key"),c.get("adminKeyFile"),root/"muse_data"/"admin_key.txt",HOME/".local/share/muse-ace-root/muse_data/admin_key.txt"):
        if not filename:continue
        try:
            key=read_key(filename)[1]
            raw=raw.replace(key,"[REDACTED]")
        except (OSError,ValueError):pass
    raw=re.sub(r"(?i)(Bearer\s+)[^\s\"',;]+",r"\1[REDACTED]",raw)
    raw=re.sub(r"(?i)((?:ACESTEP_API_KEY|--api-key)\s*[=: ]\s*)[^\s\"',;]+",r"\1[REDACTED]",raw)
    return {"logText":"\n".join(raw.splitlines()[-400:]) or "日志为空","logPath":str(path),"logAvailable":True}

def main():
    os.umask(0o077)
    c=json.load(sys.stdin)
    op=c.pop("action")
    actions={"status":status,"start":start,"stop":stop,"models":models,"saveModels":save_models,"tls":tls_check,"logs":read_logs,"detect":detect,"restartCaddy":restart_caddy}
    try:
        result=actions[op](c)
        print(json.dumps({"ok":True,**result},ensure_ascii=False))
    except Exception as e:
        # Do not emit tracebacks, environment, key contents, or subprocess output.
        print(json.dumps({"ok":False,"message":str(e)},ensure_ascii=False))

if __name__=="__main__":
    main()
