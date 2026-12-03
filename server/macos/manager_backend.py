"""MUSE Server native manager backend. Never prints credentials or changes Caddy."""
import hashlib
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
OPENER=urllib.request.build_opener(urllib.request.ProxyHandler({}))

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

def admin_key(root):
    return read_key(root/"muse_data"/"admin_key.txt")[1]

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
    p={"Label":LABEL,"ProgramArguments":[str(python),str(release/"launch_muse_macos.py"),*args],
       "WorkingDirectory":str(root),"RunAtLoad":True,"KeepAlive":True,"ThrottleInterval":15,
       "StandardOutPath":str(logs/"gateway.log"),"StandardErrorPath":str(logs/"gateway-error.log"),
       "AbandonProcessGroup":False}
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
    return {"message":"已启动后台服务；登录后自动启动，异常退出自动恢复"}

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
    if not result["occupied"]:
        result["message"]="管理器服务启动中" if running else "服务已停止"
        return result
    try:
        key=read_key(c["key"])[1]
        h=local_api("/health",key)
        if h.get("gateway") is not True or h.get("status")!="ok":
            result["message"]="8001 已有服务，但不是 MUSE 网关"
            return result
        result.update(health=True,message="运行中 · "+("管理器托管" if result["managed"] else "已有外部网关（只读监测）"),musicReady=bool(h.get("models_initialized")),lyricsReady=bool(h.get("llm_initialized")),lyricsConfigured=bool(h.get("llm_configured")))
        try:
            s=local_api("/v1/muse/stats",admin_key(resolve(c["root"])))
            result["jobs"]=s.get("jobs",{})
            result["busy"]=bool(s.get("active") or result["jobs"].get("queued",0))
        except Exception:
            result["adminUnavailable"]=True
    except Exception as e:
        result["message"]="8001 已占用，MUSE 健康检查未通过："+str(e)
    return result

def models(c):
    return local_api("/v1/muse/config",admin_key(resolve(c["root"])))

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
    return local_api("/v1/muse/config",admin_key(resolve(c["root"])),settings)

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
    public="39.174.168.96"
    local=c.get("local","192.168.1.108")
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
    if request("/v1/muse/config",admin_key(resolve(c["root"])))[0] not in (401,403,404):
        raise RuntimeError("管理员接口未被拒绝，请检查 Caddy")
    return {"message":"内网直连 Caddy：证书、正确密钥、错误密钥及管理员接口拒绝验证通过。公网仍需手机5G验收。"}

def main():
    os.umask(0o077)
    c=json.load(sys.stdin)
    op=c.pop("action")
    actions={"status":status,"start":start,"stop":stop,"models":models,"saveModels":save_models,"tls":tls_check}
    try:
        result=actions[op](c)
        print(json.dumps({"ok":True,**result},ensure_ascii=False))
    except Exception as e:
        # Do not emit tracebacks, environment, key contents, or subprocess output.
        print(json.dumps({"ok":False,"message":str(e)},ensure_ascii=False))

if __name__=="__main__":
    main()
