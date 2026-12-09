"""Local MUSE queue supervisor. ACE-Step remains an isolated child process.
Copy this directory into the ACE-Step root (or set MUSE_ACE_ROOT).
Only use on a trusted LAN, not a public server.
"""
import json
import os
import secrets
import re
import subprocess
import sys
import threading
import time
import urllib.request
import urllib.parse
import urllib.error
from pathlib import Path
from collections import deque
from contextlib import asynccontextmanager
from fastapi import FastAPI, HTTPException, Header
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

HERE=Path(__file__).resolve().parent
ROOT=Path(os.environ.get("MUSE_ACE_ROOT", str(HERE))).resolve()
MAC_PROFILE=os.environ.get("MUSE_MAC_PROFILE")=="1"
DATA=ROOT/"muse_data"
DATA.mkdir(mode=0o700,exist_ok=True)
if MAC_PROFILE: DATA.chmod(0o700)
AUDIO=DATA/"audio"
AUDIO.mkdir(exist_ok=True)
GGUF=Path(os.environ.get("MUSE_GGUF_DIR",str(DATA/"lyrics_models"))).resolve() if MAC_PROFILE else DATA/"lyrics_models"
LLAMA=DATA/"llama_cpp"
CONFIG=DATA/"config.json"
GOOD=DATA/"last_good_config.json"
STATE=DATA/"jobs.json"
KEYFILE=DATA/"admin_key.txt"
if not KEYFILE.exists():
    KEYFILE.write_text(secrets.token_urlsafe(32),encoding="utf-8")
if MAC_PROFILE: KEYFILE.chmod(0o600)
ADMIN=KEYFILE.read_text(encoding="utf-8").strip()
ACCESS=os.environ.get("ACESTEP_API_KEY","")
DEFAULT={"music_model":"acestep-v15-turbo","lyrics_model":"acestep-5Hz-lm-0.6B","device":"cpu","dtype":"float32","offload":False,"dit_offload":False,"queue_limit":20,"audio_format":"wav","steps":8}
if MAC_PROFILE:
    if not ACCESS or not os.environ.get("MUSE_API_KEY_FILE"):
        raise RuntimeError("Mac MUSE 必须配置访问密钥文件")
    DEFAULT.update(device="auto",dtype="auto",lyrics_model=os.environ.get("MUSE_MAC_LYRICS_MODEL","off"))
def read(path,default):
    try: return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError: return default
def write(path,obj):
    text=json.dumps(obj,ensure_ascii=False)
    tmp=path.with_suffix(".tmp")
    try:
        tmp.write_text(text,encoding="utf-8")
        tmp.replace(path)
    except PermissionError:
        # macOS TCC may allow writing but deny rename on Desktop; fall back to direct write
        path.write_text(text,encoding="utf-8")
        try: tmp.unlink()
        except OSError: pass
config={**DEFAULT,**read(CONFIG,{})}
last_good=read(GOOD,None)
verified_config=None
verified_kinds=set()
config_notice=""
jobs=read(STATE,{})
queue=deque()
cv=threading.Condition(threading.RLock())
active=None
child=None
engine_health={}
last_cfg=None
stop=False
for j in jobs.values():
    if j["state"]=="queued":
        queue.append(j["id"])
    elif j["state"] in ("running","cancelling"):
        j["state"]="failed"
        j["error"]="服务曾重启，运行中的任务已中断，请重新提交创作"
write(STATE,jobs)

def auth(value,admin=False):
    expected=ADMIN if admin else ACCESS
    if expected and not secrets.compare_digest(value or "", "Bearer "+expected):
        raise HTTPException(401,"Unauthorized")
def envelope(data=None,code=200,error=None): return {"data":data,"code":code,"error":error}
def save(): write(STATE,jobs)
def check_cancel(j):
    with cv:
        if j["state"]=="cancelling" or stop: raise InterruptedError()
def rpc(path,body=None,timeout=10):
    req=urllib.request.Request("http://127.0.0.1:8002"+path,
        data=None if body is None else json.dumps(body).encode("utf-8"),
        headers={"Content-Type":"application/json",**({"Authorization":"Bearer "+ACCESS} if ACCESS else {})})
    with urllib.request.urlopen(req,timeout=timeout) as resp: value=json.load(resp)
    if isinstance(value,dict) and value.get("code",200)!=200: raise RuntimeError(str(value.get("error")))
    return value.get("data",value) if isinstance(value,dict) else value
def terminate():
    global child,engine_health
    engine_health={}
    p=child
    if p is None:return
    if p.poll() is None:
        p.terminate()
        try:p.wait(timeout=8)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait(timeout=10)
    child=None
def gguf_model(cfg):
    name=cfg["lyrics_model"]
    if not isinstance(name,str) or not name.startswith("gguf:"):return None
    file=name[5:]
    if Path(file).name!=file or "/" in file or "\\" in file or not file.endswith(".gguf"):raise ValueError("歌词模型名称不合法")
    model=GGUF/file
    if not model.is_file():raise RuntimeError("GGUF 歌词模型未安装")
    return model
def llama_executable():
    override=os.environ.get("MUSE_LLAMA_SERVER") if MAC_PROFILE else None
    if override:
        p=Path(override).resolve()
        if not p.is_file() or not os.access(p,os.X_OK):raise RuntimeError("llama-server 不可执行")
        return p
    files=list(LLAMA.rglob("llama-server.exe" if os.name=="nt" else "llama-server"))
    if not files:raise RuntimeError("llama.cpp 未安装，请运行安装脚本")
    return files[0]
def ensure_engine(j):
    global child,engine_health
    if child is None or child.poll() is not None:
        cfg=dict(j["config"])
        env=dict(os.environ, MUSE_BIND="127.0.0.1",MUSE_PORT="8002",
            ACESTEP_CONFIG_PATH=cfg["music_model"],ACESTEP_DEVICE=cfg["device"],
            ACESTEP_DTYPE=cfg["dtype"],ACESTEP_INIT_LLM="false",ACESTEP_NO_INIT="false",
            ACESTEP_LM_MODEL_PATH=cfg["lyrics_model"] if cfg["lyrics_model"]!="off" else DEFAULT["lyrics_model"],
            ACESTEP_LM_DEVICE=cfg["device"],ACESTEP_OFFLOAD_TO_CPU=str(cfg["offload"]).lower(),
            ACESTEP_OFFLOAD_DIT_TO_CPU=str(cfg["dit_offload"]).lower(),ACESTEP_QUEUE_WORKERS="1",
            ACESTEP_API_WORKERS="1")
        if MAC_PROFILE:
            env.update(ACESTEP_LM_BACKEND="mlx",TOKENIZERS_PARALLELISM="false",
                PYTHONPATH=str(ROOT)+(os.pathsep+env["PYTHONPATH"] if env.get("PYTHONPATH") else ""))
            if j["kind"]=="music":
                # 引擎注册时只认 0.6B（见 engine.log: Available LM Models: ['acestep-5Hz-lm-0.6B']）。
                # 1.7B 虽在磁盘上但引擎不加载，会导致歌词条件为空、唱出无关词。固定用 0.6B。
                env["ACESTEP_LM_MODEL_PATH"]="acestep-5Hz-lm-0.6B"
        model=gguf_model(cfg) if j["kind"]=="lyrics" else None
        if model:
            exe=llama_executable()
            command=[str(exe),"-m",str(model),"--host","127.0.0.1","--port","8002","-ngl","0","-t",str(min(4,os.cpu_count() or 1)),"-c","2048","-np","1"]
            if MAC_PROFILE:
                command[command.index("-ngl")+1]="99" if cfg["device"]!="cpu" else "0"
                # The access key is read from a 0600 file; never place it in argv.
                command+=["--api-key-file",os.environ["MUSE_API_KEY_FILE"]]
            elif ACCESS:command+=["--api-key",ACCESS]
            cwd=exe.parent
        elif MAC_PROFILE and j["kind"]=="music":
            # Use the installed official API entry point, not the Windows CPU wrapper
            # or the upstream installer/update shell script.
            command=[sys.executable,str(ROOT/"acestep"/"api_server.py"),"--host","127.0.0.1","--port","8002"]
            cwd=ROOT
        else:
            command=[sys.executable,str(HERE/("lyrics_worker.py" if j["kind"]=="lyrics" else "start_muse.py"))]
            cwd=ROOT
        log=open(DATA/"engine.log","ab",buffering=0)
        try:child=subprocess.Popen(command,cwd=cwd,env=env,stdout=log,stderr=subprocess.STDOUT)
        finally:log.close()
    deadline=time.monotonic()+600
    while time.monotonic()<deadline:
        check_cancel(j)
        if child.poll() is not None:raise RuntimeError("音乐引擎启动失败，请查看 engine.log")
        try:
            h=rpc("/health",timeout=2)
            if j["kind"]=="lyrics" and j["config"]["lyrics_model"].startswith("gguf:"):
                if h.get("status")=="ok":
                    engine_health={"models_initialized":False,"llm_initialized":True,"loaded_lm_model":j["config"]["lyrics_model"]}
                    return engine_health
                time.sleep(1);continue
            if "models_initialized" not in h and "llm_initialized" not in h:
                raise ValueError("ACE-Step 健康接口版本不兼容，无法确认模型是否加载")
            ready=h.get("llm_initialized") if j["kind"]=="lyrics" else h.get("models_initialized")
            if ready:
                actual=h.get("loaded_lm_model") if j["kind"]=="lyrics" else h.get("loaded_model")
                expected=j["config"]["lyrics_model" if j["kind"]=="lyrics" else "music_model"]
                if actual and actual!=expected:
                    raise ValueError("模型实际加载结果与设置不一致")
                engine_health=h
                return h
        except (OSError,RuntimeError):pass
        time.sleep(1)
    raise TimeoutError("模型加载超时")
def call_lyrics(j):
    # Blocking HTTP runs separately so the supervisor can terminate the engine on cancel.
    result=[]
    def call():
        try:
            if j["config"]["lyrics_model"].startswith("gguf:"):
                p=j["payload"]
                seconds=int(p.get("duration",30))
                lines=max(4,min(48,round(seconds/4)))
                body={"messages":[{"role":"system","content":"你是中文歌曲作词人。只输出原创中文歌词，使用 [Verse] 和 [Chorus] 等段落标签，不解释，不输出歌名或音乐描述。严格控制行数。"},{"role":"user","content":f"主题：{p.get('prompt','')}。风格：{p.get('style','')}。时长：{seconds}秒。人声：{p.get('voice','自动')}。写约{lines}行歌词，每行简短自然。"}],"max_tokens":min(768,max(96,lines*15)),"temperature":0.8,"stream":False}
                response=rpc("/v1/chat/completions",body,timeout=180)
                value=response["choices"][0]["message"]["content"].strip()
                if not value:raise RuntimeError("文本模型没有返回歌词")
                result.append((True,{"lyrics":value}))
            else:result.append((True,rpc("/v1/muse/lyrics",j["payload"],timeout=900)))
        except Exception as e:result.append((False,e))
    t=threading.Thread(target=call,daemon=True);t.start()
    while t.is_alive():
        check_cancel(j);t.join(.2)
    check_cancel(j)
    ok,value=result[0]
    if not ok:raise value
    # Pass through the music caption when the lyric worker provides one, so an
    # "auto compose" caller can feed both caption and lyrics to the song engine.
    # Older clients only read "lyrics"; adding a key is backward compatible.
    return [{"lyrics":value["lyrics"],"caption":value.get("caption","")}]
def call_music(j):
    body=dict(j["payload"])
    body["audio_format"]=j["config"]["audio_format"]
    body["inference_steps"]=j["config"]["steps"]
    ident=rpc("/release_task",body)["task_id"]
    while True:
        check_cancel(j)
        data=rpc("/query_result",{"task_id_list":[ident]})
        task=data[0]
        if task["status"]==2:raise RuntimeError(str(task.get("result","生成失败")))
        if task["status"]==1:break
        time.sleep(1)
    raw=task["result"]
    rows=json.loads(raw) if isinstance(raw,str) else raw
    result=[]
    for index,row in enumerate(rows):
        check_cancel(j)
        src=urllib.parse.urlsplit(row.get("file",""))
        if src.path!="/v1/audio" or (src.netloc and src.netloc!="127.0.0.1:8002"):raise RuntimeError("引擎音频地址无效")
        name=j["id"]+"_"+str(index)+"."+j["config"]["audio_format"]
        target=AUDIO/name
        tmp=target.with_suffix(".part")
        req=urllib.request.Request("http://127.0.0.1:8002"+src.path+"?"+src.query,
          headers={"Authorization":"Bearer "+ACCESS} if ACCESS else {})
        try:
            with urllib.request.urlopen(req,timeout=30) as resp, tmp.open("wb") as f:
                while True:
                    check_cancel(j)
                    block=resp.read(65536)
                    if not block:break
                    f.write(block)
            if tmp.stat().st_size==0:raise RuntimeError("音频为空")
            try:
                tmp.replace(target)
            except PermissionError:
                # macOS TCC may deny rename on Desktop; direct write still works
                target.write_bytes(tmp.read_bytes())
                try: tmp.unlink()
                except OSError: pass
        finally:
            try: tmp.unlink(missing_ok=True)
            except OSError: pass
        metas=dict(row.get("metas") or {})
        try:
            import soundfile
            metas["duration"]=round(soundfile.info(str(target)).duration,2)
        except Exception:
            pass
        result.append({"file":"/v1/audio?path="+name,"lyrics":body.get("lyrics",""),"metas":metas})
    if not result:raise RuntimeError("未获得音频")
    return result
def _auto_prepare(kind,cfg):
    """Start the correct engine for an auto sub-phase, reusing the worker's
    signature/health rules. Updates the global last_cfg on success."""
    global last_cfg
    probe={"kind":kind,"config":cfg,"state":"running"}
    sig=engine_sig(probe)
    if last_cfg!=sig:terminate()
    health=ensure_engine(probe)
    last_cfg=sig
    if kind=="lyrics" and not health.get("llm_initialized"):
        raise RuntimeError("歌词模型未初始化，请检查模型设置")
    return health
def call_auto(j):
    """One-click compose: write lyrics from a one-line topic, then render the song.

    Two sequential engine phases inside one job: start the Chinese lyric model,
    collect lyrics, switch to the music engine, then render. Tracked by a single
    task_id through the existing query_result. The worker skips its generic
    engine setup for kind=="auto" because this function owns it end to end.
    """
    global last_cfg
    p=j["payload"]
    cfg=j["config"]
    topic=p.get("prompt","").strip()
    style=p.get("style","").strip()
    duration=int(p.get("duration",30) or 30)
    voice=p.get("voice","自动") or "自动"
    if cfg["lyrics_model"]=="off":
        raise RuntimeError("歌词模型已关闭，无法一键创作，请在设置中启用")
    check_cancel(j)
    # Phase 1: write lyrics with the configured Chinese lyric model.
    _auto_prepare("lyrics",cfg)
    lyric_payload={"prompt":topic,"style":style,"duration":duration,"voice":voice}
    lyric_job={"payload":lyric_payload,"config":cfg,"state":"running"}
    written=call_lyrics(lyric_job)
    lyrics=written[0].get("lyrics","") if written else ""
    if not lyrics.strip():raise RuntimeError("自动写词没有返回歌词")
    check_cancel(j)
    # Switch to the music engine; a lyrics child must never be reused here.
    terminate()
    last_cfg=None
    # Build the music description from the curated style template + topic.
    # The Chinese lyric worker's caption is not used as the music prompt: the
    # English template renders far more reliably in ACE-Step.
    _,rows=load_templates()
    tpl=next((t for t in rows if t.get("id")==style),None)
    if tpl:
        music_prompt=tpl.get("caption","").replace("{scene}",style or tpl.get("default_scene",""))
    else:
        music_prompt="Warm Mandarin indie pop, fingerpicked acoustic guitar, soft drums, gentle synth pads, clear female vocal, nostalgic and healing."
    music_prompt=normalize_vocal(music_prompt)
    if topic:music_prompt+=" Theme: "+topic[:100]+"."
    check_cancel(j)
    # Phase 2: render the song with the generated lyrics and curated caption.
    _auto_prepare("music",cfg)
    music_payload={"prompt":music_prompt,"lyrics":lyrics,"audio_duration":duration,
                   "vocal_language":"zh"}
    music_job={"payload":music_payload,"config":cfg,"state":"running","id":j["id"]}
    rendered=call_music(music_job)
    for row in rendered:
        row["lyrics"]=lyrics
        row["caption"]=music_prompt
    return rendered
ENGINE_KEYS=("music_model","lyrics_model","device","dtype","offload","dit_offload")
def engine_sig(j):
    # Only model-affecting fields belong in the engine signature. Scheduler/output
    # fields (queue_limit, audio_format, steps, ...) must NOT trigger an engine reload.
    return (j["kind"],tuple(sorted((k,j["config"].get(k)) for k in ENGINE_KEYS)))
def worker():
    global active,last_good,config_notice,verified_config,verified_kinds,last_cfg
    # Prewarm: load the model in background right after service start so the first
    # user task does not pay the ~50s cold start. Runs inside the worker thread ->
    # naturally serialized with task processing, no race.
    try:
        warm={"kind":"music","config":dict(config),"state":"running"}
        ensure_engine(warm)
        last_cfg=engine_sig(warm)
    except Exception:
        last_cfg=None
    while True:
        with cv:
            cv.wait_for(lambda:stop or queue)
            if stop:break
            ident=queue.popleft();j=jobs[ident]
            if j["state"]!="queued":continue
            active=ident;j["state"]="running";save()
        outcome="failed";error="";result=[]
        initialized=False
        try:
            if j["kind"]=="auto":
                # Auto owns both engine phases itself (lyrics -> music).
                initialized=True
                result=call_auto(j)
            else:
                signature=engine_sig(j)
                if j["kind"]=="lyrics" and j["config"]["lyrics_model"]=="off":
                    initialized=True
                    raise RuntimeError("歌词模型已关闭，可在设置中启用")
                if last_cfg!=signature:terminate()
                health=ensure_engine(j);last_cfg=signature
                if j["kind"]=="lyrics" and not health.get("llm_initialized"):
                    raise RuntimeError("歌词模型未初始化，请检查模型设置")
                initialized=True
                result=call_lyrics(j) if j["kind"]=="lyrics" else call_music(j)
            with cv:
                if verified_config!=j["config"]:
                    verified_config=dict(j["config"]);verified_kinds=set()
                verified_kinds.update({"lyrics","music"} if j["kind"]=="auto" else {j["kind"]})
                required={"music"} if j["config"]["lyrics_model"]=="off" else {"music","lyrics"}
                if required<=verified_kinds:
                    last_good=dict(j["config"]);write(GOOD,last_good);config_notice=""
            outcome="succeeded"
        except InterruptedError:outcome="cancelled"
        except Exception as e:
            error=str(e)
            # Do not reuse an engine that may still have an outstanding job.
            try:terminate()
            except Exception as cleanup:error+="; "+str(cleanup)
        with cv:
            if j["state"]=="cancelling" or outcome=="cancelled":
                try:
                    terminate()
                    outcome="cancelled";error="";result=[]
                    for p in AUDIO.glob(ident+"_*"):p.unlink(missing_ok=True)
                except Exception as e:
                    outcome="failed";error="无法确认推理进程终止: "+str(e)
            if outcome=="failed" and not initialized and last_good and j["config"]!=last_good and config==j["config"]:
                bad=dict(config)
                config.clear();config.update(last_good);write(CONFIG,config)
                verified_config=None;verified_kinds=set()
                config_notice="新模型初始化失败，已恢复上一次验证成功的配置"
                error+="；"+config_notice
                for queued_id in list(queue):
                    other=jobs[queued_id]
                    if other["config"]==bad:
                        queue.remove(queued_id)
                        other.update(state="failed",error="模型设置已回滚，请重新提交",result=[])
            j.update(state=outcome,error=error,result=result);active=None;save();cv.notify_all()
    terminate()

@asynccontextmanager
async def lifespan(app):
    global stop
    stop=False
    t=threading.Thread(target=worker,daemon=True);t.start()
    yield
    with cv:stop=True;cv.notify_all()
    t.join(timeout=35)
    if t.is_alive():terminate()
app=FastAPI(lifespan=lifespan)
class Ids(BaseModel):task_id_list:list[str]=Field(max_length=50)
class JobID(BaseModel):task_id:str
def submit(kind,payload,request_id=None):
    with cv:
        if request_id is not None and (not isinstance(request_id,str) or not re.fullmatch(r"[a-f0-9]{48}",request_id)):
            raise HTTPException(422,"请求编号不合法")
        if request_id and request_id in jobs:
            previous=jobs[request_id]
            if previous["kind"]!=kind or previous["payload"]!=payload:
                raise HTTPException(409,"请求编号已用于不同任务")
            return envelope({"task_id":request_id})
        if len(queue)>=config["queue_limit"]:raise HTTPException(409,"创作队列已满（上限 %d），请稍后再提交"%config["queue_limit"])
        ident=request_id or secrets.token_hex(24)
        jobs[ident]={"id":ident,"kind":kind,"state":"queued","payload":payload,"config":dict(config),"created":time.time(),"result":[],"error":""}
        queue.append(ident);save();cv.notify_all()
        return envelope({"task_id":ident})
@app.get("/health")
def health(authorization:str=Header(default="")):
    if MAC_PROFILE:
        # Legacy mobile engine-management screen uses the administrator key
        # for both health and stats. Only health accepts either key.
        if not (ADMIN and secrets.compare_digest(authorization or "", "Bearer "+ADMIN)):
            auth(authorization)
    # Gateway readiness is different from lazy-loaded model readiness.
    return envelope({"status":"ok","service":"MUSE","models_initialized":bool(engine_health.get("models_initialized") and child and child.poll() is None),"llm_initialized":bool(engine_health.get("llm_initialized") and child and child.poll() is None),"gateway":True,"idempotent_submit":True,"single_task":False,"queue_mode":True,"queue_limit":config["queue_limit"],"llm_configured":config["lyrics_model"]!="off"})
@app.get("/v1/muse/stats")
def stats(authorization:str=Header(default="")):
    auth(authorization,True)
    with cv:
        counts={k:sum(j["state"]==k for j in jobs.values()) for k in ("queued","running","cancelling","succeeded","failed","cancelled")}
        return envelope({"jobs":counts,"active":active is not None,"notice":config_notice})
_VOCAL_WORDS=re.compile(r"\b(?:female|male|duet|falsetto|harmonies|choir|vocals?)\b",re.I)
_VOCAL_SPECIFIC=re.compile(r"\bmale and female duet\b",re.I)
def normalize_vocal(prompt):
    """客户端已选定声部时，按逗号切分剔除含声部词的从句，只保留一套人声描述。"""
    low=prompt.lower()
    if _VOCAL_SPECIFIC.search(low):voice="duet"
    elif re.search(r"\bfemale vocals?\b",low):voice="female"
    elif re.search(r"\bmale vocals?\b",low):voice="male"
    else:return prompt
    parts=[x.strip() for x in prompt.split(",")]
    kept=[x for x in parts if x and not _VOCAL_WORDS.search(x)]
    prompt=", ".join(kept)
    prompt=re.sub(r"\s{2,}"," ",prompt).strip().rstrip(",").strip()
    tail={"male":"clear male vocal only, no female vocal",
          "female":"clear female vocal only, no male vocal",
          "duet":"male and female duet"}[voice]
    return prompt+", "+tail
@app.post("/release_task")
def release(body:dict,authorization:str=Header(default="")):
    auth(authorization)
    # Accept only the MUSE text-generation fields, never arbitrary server file paths.
    allowed={"prompt","lyrics","audio_duration","vocal_language","thinking","use_cot_lyrics","use_cot_caption","use_cot_metas","use_cot_language","batch_size","audio_format"}
    p={k:v for k,v in body.items() if k in allowed}
    if not isinstance(p.get("prompt"),str) or not p["prompt"].strip():raise HTTPException(422,"缺少音乐描述")
    p["prompt"]=normalize_vocal(p["prompt"])
    p["batch_size"]=1
    p["thinking"]=False
    for k in ("use_cot_lyrics","use_cot_caption","use_cot_metas","use_cot_language"):p[k]=False
    duration=p.get("audio_duration",30)
    if isinstance(duration,bool) or not isinstance(duration,(int,float)) or not 10<=duration<=600:raise HTTPException(422,"歌曲时长不合法")
    return submit("music",p,body.get("client_request_id"))
@app.post("/v1/muse/lyrics_task")
def lyrics_task(body:dict,authorization:str=Header(default="")):
    auth(authorization)
    if not isinstance(body.get("prompt"),str) or not body["prompt"].strip():raise HTTPException(422,"缺少音乐描述")
    return submit("lyrics",{k:v for k,v in body.items() if k in {"prompt","style","duration","voice"}},body.get("client_request_id"))
@app.post("/v1/muse/auto_compose")
def auto_compose(body:dict,authorization:str=Header(default="")):
    """One-click song: a one-line topic in, a finished song out.

    Writes ACE-Step-ready lyrics + picks a curated style caption, then renders
    the audio. Progress/result are read through the existing /query_result with
    the returned task_id; the result rows carry lyrics + caption + audio file.
    """
    auth(authorization)
    topic=body.get("prompt") or body.get("topic") or ""
    if not isinstance(topic,str) or not topic.strip():raise HTTPException(422,"缺少创作主题")
    duration=body.get("duration",body.get("audio_duration",60))
    if isinstance(duration,bool) or not isinstance(duration,(int,float)) or not 10<=duration<=300:
        raise HTTPException(422,"歌曲时长须在 10-300 秒之间")
    style=str(body.get("style","") or "")[:60]
    voice=str(body.get("voice","自动") or "自动")[:50]
    payload={"prompt":topic.strip()[:200],"style":style,"duration":int(duration),"voice":voice}
    return submit("auto",payload,body.get("client_request_id"))
@app.post("/query_result")
def query(body:Ids,authorization:str=Header(default="")):
    auth(authorization)
    with cv:
        rows=[]
        for ident in body.task_id_list:
            j=jobs.get(ident)
            if j is None:raise HTTPException(404,"任务不存在")
            state=j["state"]
            status=1 if state=="succeeded" else 2 if state=="failed" else 3 if state=="cancelled" else 0
            rows.append({"task_id":ident,"status":status,"state":state,"result":json.dumps(j["result"] if status==1 else j["error"],ensure_ascii=False),"ahead":list(queue).index(ident)+(1 if active else 0) if ident in queue else 0})
        return envelope(rows)
@app.post("/v1/muse/cancel")
def cancel(body:JobID,authorization:str=Header(default="")):
    auth(authorization)
    with cv:
        j=jobs.get(body.task_id)
        if not j:raise HTTPException(404,"任务不存在")
        if j["state"]=="queued":
            queue.remove(body.task_id);j["state"]="cancelled"
        elif j["state"]=="running":j["state"]="cancelling"
        save();cv.notify_all();return envelope({"state":j["state"]})
@app.get("/v1/audio")
def audio(path:str,authorization:str=Header(default="")):
    auth(authorization)
    if Path(path).name!=path or "/" in path or "\\" in path:raise HTTPException(404)
    f=AUDIO/path
    if not f.is_file() or f.suffix not in (".wav",".mp3"):raise HTTPException(404)
    return FileResponse(f,media_type="audio/wav" if f.suffix==".wav" else "audio/mpeg")
@app.get("/v1/muse/config")
def get_config(authorization:str=Header(default="")):
    auth(authorization,True)
    dirs=[p.name for p in (ROOT/"checkpoints").glob("*") if p.is_dir()]
    with cv:return envelope({"config":dict(config),"music_models":[n for n in dirs if n.startswith("acestep-v15")],"lyrics_models":["off"]+[n for n in dirs if "5Hz-lm" in n]+["gguf:"+p.name for p in sorted(GGUF.glob("*.gguf"))],"busy":bool(active or queue),"queued":len(queue),"notice":config_notice,"last_good":last_good})
@app.post("/v1/muse/config")
def set_config(body:dict,authorization:str=Header(default="")):
    auth(authorization,True)
    with cv:
        if active or queue:raise HTTPException(409,"任务执行中，不允许切换")
        cfg={**config,**{k:v for k,v in body.items() if k in DEFAULT}}
        dirs=[p.name for p in (ROOT/"checkpoints").glob("*") if p.is_dir()]
        if cfg["music_model"] not in dirs:raise HTTPException(422,"音乐模型未安装")
        if cfg["lyrics_model"]!="off" and cfg["lyrics_model"] not in dirs:
            try:
                if not gguf_model(cfg):raise ValueError("歌词模型未安装")
                llama_executable()
            except (ValueError,RuntimeError) as exc:raise HTTPException(422,str(exc))
        if cfg["device"] not in ("auto","cpu","cuda") or cfg["dtype"] not in ("auto","float32","float16","bfloat16"):raise HTTPException(422,"设备或精度不支持")
        if cfg["audio_format"] not in ("wav","mp3") or type(cfg["queue_limit"]) is not int or not 1<=cfg["queue_limit"]<=100 or type(cfg["steps"]) is not int or not 1<=cfg["steps"]<=100:raise HTTPException(422,"配置不合法")
        if type(cfg["offload"]) is not bool or type(cfg["dit_offload"]) is not bool:raise HTTPException(422,"卸载配置不合法")
        write(CONFIG,cfg);config.update(cfg)
        return envelope({"config":dict(config),"message":"配置已保存，下次任务加载"})
# Prompt templates: shared single source of truth with the other gateway.
# Read on every request, so editing prompt_templates.json takes effect at once.
TEMPLATES_FILE=Path(os.environ.get("MUSE_TEMPLATES_FILE",str(Path.home()/"MUSE-gateway"/"prompt_templates.json")))
def load_templates():
    try:
        data=json.loads(TEMPLATES_FILE.read_text(encoding="utf-8"))
        rows=data.get("templates") if isinstance(data,dict) else None
        return data if isinstance(data,dict) else {},rows if isinstance(rows,list) else []
    except Exception:
        return {},[]
@app.get("/v1/muse/prompt-templates")
def prompt_templates(brief:bool=False,authorization:str=Header(default="")):
    auth(authorization)
    data,rows=load_templates()
    if brief:
        items=[{k:t.get(k) for k in ("id","name","scene","tags")} for t in rows]
    else:
        items=rows
    return envelope({"version":data.get("version",1),"count":len(rows),"templates":items})
class ComposeBody(BaseModel):
    style:str
    topic:str=""
    mood:str=""
@app.post("/v1/muse/compose")
def compose(body:ComposeBody,authorization:str=Header(default="")):
    auth(authorization)
    style=body.style.strip()
    topic=body.topic.strip()[:100]
    mood=body.mood.strip()[:100]
    _,rows=load_templates()
    tpl=next((t for t in rows if t.get("id")==style),None)
    if not tpl:raise HTTPException(422,"未知的风格模板")
    scene=mood if mood else tpl.get("default_scene","")
    caption=tpl.get("caption","").replace("{scene}",scene)
    if topic:caption+=" Theme: "+topic+"."
    return envelope({"style":style,"name":tpl.get("name"),"caption":caption,"lyrics":tpl.get("lyrics",""),"topic":topic,"tips":tpl.get("tips",[]),"notice":"歌词为骨架，请把主题写进 Verse 1 各行；改完再提交生成"})
if __name__=="__main__":
    import uvicorn
    uvicorn.run(app,host=os.environ.get("MUSE_GATEWAY_BIND","127.0.0.1") if MAC_PROFILE else "0.0.0.0",port=8001,workers=1)
