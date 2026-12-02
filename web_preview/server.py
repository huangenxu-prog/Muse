"""Standalone LAN-only MUSE web preview. No engine or native app changes."""
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import time
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

import httpx
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, Response

HERE = Path(__file__).resolve().parent
DB = Path(os.environ.get("MUSE_WEB_DB", str(HERE / "preview.sqlite3")))
INVITE = os.environ.get("MUSE_WEB_INVITE") or secrets.token_urlsafe(24)
KEY = os.environ.get("ACESTEP_API_KEY", "")
UPSTREAM = "http://127.0.0.1:8001"
HOST = os.environ.get("MUSE_WEB_HOST", "192.168.1.102")
PORT = int(os.environ.get("MUSE_WEB_PORT", "8003"))
TTL = 7 * 86400
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

def connect():
    conn = sqlite3.connect(DB, timeout=10)
    conn.execute("PRAGMA foreign_keys=ON")
    return conn

def initialize():
    with connect() as db:
        db.executescript("""
        CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY, expires INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY, owner TEXT NOT NULL, kind TEXT NOT NULL, digest TEXT NOT NULL, FOREIGN KEY(owner) REFERENCES sessions(id));
        CREATE TABLE IF NOT EXISTS assets(owner TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(owner,name), FOREIGN KEY(owner) REFERENCES sessions(id));
        """)

@app.middleware("http")
async def security(request, call_next):
    if request.headers.get("host") != f"{HOST}:{PORT}" and request.headers.get("host") != f"127.0.0.1:{PORT}" and request.headers.get("host") != f"localhost:{PORT}":
        return Response("Invalid host", 400)
    if request.method == "POST":
        origin = request.headers.get("origin")
        if origin != "http://" + request.headers.get("host", ""):
            return JSONResponse({"detail":"请求来源不合法"},403)
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Content-Security-Policy"] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; media-src 'self' blob:; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
    return response

@app.get("/")
def home():
    return FileResponse(HERE / "index.html", media_type="text/html")

@app.get("/app.css")
def css():
    return FileResponse(HERE / "app.css", media_type="text/css")

@app.get("/app.js")
def js():
    return FileResponse(HERE / "app.js", media_type="application/javascript")

def session(request):
    cookie = request.cookies.get("muse_preview", "")
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", cookie):
        raise HTTPException(401, "请使用同事测试邀请链接")
    with connect() as db:
        row = db.execute("SELECT expires FROM sessions WHERE id=?", (cookie,)).fetchone()
    if row is None or row[0] <= time.time():
        raise HTTPException(401, "邀请会话已过期，请重新打开邀请链接")
    return cookie

@app.post("/api/invite")
def redeem(body:dict, request:Request):
    value = body.get("invite", "")
    if not isinstance(value,str) or not hmac.compare_digest(value, INVITE):
        raise HTTPException(403,"邀请链接无效")
    try:
        session(request)
        return {"ok":True}
    except HTTPException:
        pass
    sid = secrets.token_urlsafe(32)
    with connect() as db:
        db.execute("INSERT INTO sessions VALUES(?,?)", (sid,int(time.time())+TTL))
    response = JSONResponse({"ok":True})
    # LAN HTTP only; never deploy this cookie configuration to public internet.
    response.set_cookie("muse_preview",sid,max_age=TTL,httponly=True,samesite="strict",path="/")
    return response

def upstream(path, body=None, params=None):
    if not KEY:
        raise HTTPException(503,"服务器尚未设置访问密钥")
    try:
        with httpx.Client(timeout=httpx.Timeout(15,read=120),trust_env=False,follow_redirects=False) as client:
            reply=client.request("GET" if body is None else "POST",UPSTREAM+path,json=body,params=params,headers={"Authorization":"Bearer "+KEY})
    except httpx.RequestError:
        raise HTTPException(503,"音乐服务连接暂时中断，请继续获取原任务")
    if reply.status_code != 200:
        try: msg=reply.json().get("detail","音乐服务请求失败")
        except Exception: msg="音乐服务请求失败"
        raise HTTPException(reply.status_code if 400<=reply.status_code<600 else 502,str(msg)[:400])
    return reply

def data(reply):
    try:
        obj=reply.json()
        if obj.get("code",200)!=200:
            raise ValueError()
        return obj["data"]
    except Exception:
        raise HTTPException(502,"音乐服务返回异常")

@app.get("/api/health")
def health(request:Request):
    session(request)
    d=data(upstream("/health"))
    if not isinstance(d,dict) or not d.get("gateway") or not d.get("idempotent_submit") or not d.get("single_task"):
        raise HTTPException(503,"请更新电脑端 MUSE 单任务网关")
    return {"ok":True}

def owned(owner,ident):
    if not isinstance(ident,str) or not re.fullmatch(r"[a-f0-9]{48}",ident):
        raise HTTPException(422,"任务编号不合法")
    with connect() as db:
        row=db.execute("SELECT kind FROM jobs WHERE id=? AND owner=?",(ident,owner)).fetchone()
    if not row: raise HTTPException(404,"任务不存在")
    return row[0]

@app.post("/api/submit")
def submit(body:dict, request:Request):
    owner=session(request)
    ident=body.get("id")
    kind=body.get("kind")
    payload=body.get("payload")
    if not isinstance(ident,str) or not re.fullmatch(r"[a-f0-9]{48}",ident) or kind not in ("music","lyrics") or not isinstance(payload,dict):
        raise HTTPException(422,"创作参数不合法")
    prompt=payload.get("prompt")
    if not isinstance(prompt,str) or not prompt.strip() or len(prompt)>1500:
        raise HTTPException(422,"描述不能为空且不能超过1500字符")
    duration=payload.get("audio_duration" if kind=="music" else "duration")
    if type(duration) is not int or duration not in (15,30,60,120,180,300):
        raise HTTPException(422,"时长不合法")
    if kind=="music":
        lyrics=payload.get("lyrics")
        if not isinstance(lyrics,str) or not lyrics.strip() or len(lyrics)>20000:
            raise HTTPException(422,"歌词为空或过长")
        clean={"prompt":prompt,"lyrics":lyrics,"audio_duration":duration,"vocal_language":"unknown" if lyrics=="[Instrumental]" else "zh","thinking":False,"use_cot_lyrics":False,"use_cot_caption":False,"use_cot_metas":False,"use_cot_language":False,"batch_size":1,"audio_format":"wav"}
    else:
        style=payload.get("style","")
        if not isinstance(style,str) or len(style)>300: raise HTTPException(422,"歌词风格过长")
        clean={"prompt":prompt,"style":style,"duration":duration,"voice":"自动"}
    clean["client_request_id"]=ident
    digest=hashlib.sha256(json.dumps(clean,sort_keys=True,ensure_ascii=False).encode()).hexdigest()
    with connect() as db:
        db.execute("BEGIN IMMEDIATE")
        existing=db.execute("SELECT owner,kind,digest FROM jobs WHERE id=?",(ident,)).fetchone()
        if existing and existing!=(owner,kind,digest):
            raise HTTPException(409,"任务编号冲突")
        if not existing:
            db.execute("INSERT INTO jobs VALUES(?,?,?,?)",(ident,owner,kind,digest))
    try:
        result=data(upstream("/release_task" if kind=="music" else "/v1/muse/lyrics_task",clean))
    except HTTPException:
        # Preserve ownership for retry after an ambiguous network response.
        raise
    if not isinstance(result,dict) or result.get("task_id")!=ident:
        raise HTTPException(502,"服务器任务编号不一致")
    return {"id":ident}

def result_name(url):
    if not isinstance(url,str): return None
    p=urlsplit(url)
    if p.scheme or p.netloc or p.path!="/v1/audio":return None
    q=parse_qs(p.query)
    v=q.get("path",[])
    if len(v)!=1 or not re.fullmatch(r"[A-Za-z0-9_.-]{1,200}\.(wav|mp3)",v[0],re.I):return None
    return v[0]

@app.post("/api/query")
def query(body:dict,request:Request):
    owner=session(request);ident=body.get("id");kind=owned(owner,ident)
    rows=data(upstream("/query_result",{"task_id_list":[ident]}))
    if not isinstance(rows,list) or len(rows)!=1:raise HTTPException(502,"任务状态异常")
    row=rows[0]
    output={"status":row.get("status"),"state":row.get("state"),"ahead":row.get("ahead",0)}
    if row.get("status")==1:
        try: result=json.loads(row["result"]) if isinstance(row["result"],str) else row["result"]
        except Exception:raise HTTPException(502,"作品结果异常")
        if not isinstance(result,list):raise HTTPException(502,"作品结果异常")
        if kind=="lyrics":
            output["lyrics"]=next((v.get("lyrics") for v in result if isinstance(v,dict) and isinstance(v.get("lyrics"),str)),"")
        else:
            files=[]
            with connect() as db:
                for item in result:
                    if not isinstance(item,dict):continue
                    name=result_name(item.get("file"))
                    if not name:continue
                    db.execute("INSERT OR IGNORE INTO assets VALUES(?,?)",(owner,name))
                    metas=item.get("metas")
                    files.append({"name":name,"duration":metas.get("duration") if isinstance(metas,dict) else None})
            output["files"]=files
    elif row.get("status")==2:
        output["error"]=str(row.get("result","创作失败"))[:400]
    return output

@app.post("/api/cancel")
def cancel(body:dict,request:Request):
    owner=session(request);ident=body.get("id");owned(owner,ident)
    return data(upstream("/v1/muse/cancel",{"task_id":ident}))

@app.get("/api/audio")
def audio(name:str,request:Request):
    owner=session(request)
    with connect() as db:
        if not db.execute("SELECT 1 FROM assets WHERE owner=? AND name=?",(owner,name)).fetchone():
            raise HTTPException(404,"作品不存在")
    reply=upstream("/v1/audio",params={"path":name})
    return Response(reply.content,media_type="audio/wav" if name.endswith(".wav") else "audio/mpeg")

initialize()
if __name__=="__main__":
    if not KEY: raise SystemExit("ACESTEP_API_KEY is missing. Start from Start-Web.ps1.")
    import uvicorn
    print("\nMUSE colleague test (trusted company LAN only)")
    print(f"http://{HOST}:{PORT}/#invite={INVITE}\n",flush=True)
    uvicorn.run(app,host=HOST,port=PORT,workers=1,access_log=False)
