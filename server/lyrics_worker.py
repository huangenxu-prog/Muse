"""MUSE isolated lyric-only worker using ACE-Step's public inference functions."""
import os
from pathlib import Path
from contextlib import asynccontextmanager
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
import secrets
import uvicorn

ROOT=Path(os.environ.get("MUSE_ACE_ROOT",str(Path(__file__).resolve().parent))).resolve()
MODEL=os.environ.get("ACESTEP_LM_MODEL_PATH","acestep-5Hz-lm-0.6B")
DEVICE=os.environ.get("ACESTEP_LM_DEVICE","cpu")
ACCESS=os.environ.get("ACESTEP_API_KEY","")
@asynccontextmanager
async def lifespan(app):
    import torch
    from acestep.llm_inference import LLMHandler
    from acestep.inference import create_sample
    handler=LLMHandler()
    precision=os.environ.get("ACESTEP_DTYPE","auto")
    dtype=None if precision=="auto" else getattr(torch,precision)
    if DEVICE=="cpu" and dtype is None:dtype=torch.float32
    message,ok=handler.initialize(checkpoint_dir=str(ROOT/"checkpoints"),lm_model_path=MODEL,
        backend="pt",device=DEVICE,offload_to_cpu=os.environ.get("ACESTEP_OFFLOAD_TO_CPU","false")=="true",dtype=dtype)
    if not ok or not handler.llm_initialized:raise RuntimeError(str(message))
    app.state.handler=handler
    app.state.create_sample=create_sample
    yield
app=FastAPI(lifespan=lifespan)
class LyricsRequest(BaseModel):
    prompt:str=Field(min_length=1,max_length=500)
    style:str=Field(default="",max_length=500)
    duration:int=Field(default=30,ge=10,le=600)
    voice:str=Field(default="自动",max_length=50)
@app.get("/health")
def health():
    return {"models_initialized":False,"llm_initialized":True,"loaded_lm_model":MODEL}
@app.post("/v1/muse/lyrics")
def lyrics(body:LyricsRequest,authorization:str=Header(default="")):
    if ACCESS and not secrets.compare_digest(authorization,"Bearer "+ACCESS):raise HTTPException(401)
    query=f"创作原创中文歌词。主题：{body.prompt}。风格：{body.style}。歌曲时长：{body.duration}秒。人声：{body.voice}。请控制歌词长度，使用清晰的主歌和副歌结构。歌词正文必须使用中文汉字，不要输出拼音、数字声调或发音标注。"
    result=app.state.create_sample(llm_handler=app.state.handler,query=query,instrumental=False,vocal_language="zh")
    text=result.lyrics
    if not result.success or not text or text.strip().lower() in ("[inst]","[instrumental]"):
        raise HTTPException(500,str(result.error or result.status_message or "未生成有效歌词"))
    return {"data":{"lyrics":text,"caption":result.caption},"code":200}
if __name__=="__main__":
    uvicorn.run(app,host="127.0.0.1",port=int(os.environ.get("MUSE_PORT","8002")),workers=1)
