"""MUSE local development API: official ACE-Step + editable lyrics endpoint.
Place this file in the ACE-Step project root and run using its .venv Python.
"""
import os
import hmac
import threading

# Known-good CPU profile; no edits to ACE-Step's own source or .env.
for _key, _value in {
    "ACESTEP_CONFIG_PATH": "acestep-v15-turbo",
    "ACESTEP_DEVICE": "cpu",
    "ACESTEP_DTYPE": "float32",
    "ACESTEP_INIT_LLM": "true",
    "ACESTEP_LM_MODEL_PATH": "acestep-5Hz-lm-0.6B",
    "ACESTEP_LM_BACKEND": "pt",
    "ACESTEP_LM_DEVICE": "cpu",
    "ACESTEP_USE_FLASH_ATTENTION": "false",
    "ACESTEP_OFFLOAD_TO_CPU": "false",
    "ACESTEP_OFFLOAD_DIT_TO_CPU": "false",
    "ACESTEP_COMPILE_MODEL": "false",
    "ACESTEP_VAE_DECODE_CHUNK_SIZE": "256",
    "ACESTEP_DOWNLOAD_SOURCE": "modelscope",
    "ACESTEP_QUEUE_WORKERS": "1",
    "ACESTEP_QUEUE_MAXSIZE": "20",
    "ACESTEP_API_WORKERS": "1",
    "ACESTEP_NO_INIT": "false",
}.items():
    os.environ.setdefault(_key, _value)

from fastapi import Header, HTTPException
from pydantic import BaseModel, Field
from acestep.api_server import app
from acestep.inference import create_sample
import uvicorn

lyrics_lock = threading.Lock()

class LyricsRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=500)
    style: str = Field(default="", max_length=500)
    duration: int = Field(default=30, ge=10, le=600)
    voice: str = Field(default="自动", max_length=50)

@app.post("/v1/muse/lyrics")
def muse_lyrics(body: LyricsRequest, authorization: str = Header(default="")):
    key = os.environ.get("ACESTEP_API_KEY", "")
    if key and not hmac.compare_digest(authorization.encode(), ("Bearer " + key).encode()):
        raise HTTPException(401, "Unauthorized")
    handler = getattr(app.state, "llm_handler", None)
    if handler is None or not getattr(handler, "llm_initialized", False):
        return {"code": 503, "data": None, "error": "歌词语言模型未就绪，请检查电脑启动日志"}
    if not lyrics_lock.acquire(blocking=False):
        return {"code": 409, "data": None, "error": "正在创作其他歌词"}
    try:
        query = f"创作一首中文歌曲。主题：{body.prompt}。风格：{body.style}。时长：{body.duration}秒。人声：{body.voice}。请提供适合该时长的原创中文歌词。"
        result = create_sample(llm_handler=handler, query=query, instrumental=False, vocal_language="zh")
        if not result.success or not result.lyrics or result.lyrics.strip().lower() in ("[inst]", "[instrumental]"):
            return {"code": 500, "data": None, "error": result.error or result.status_message or "未生成有效歌词"}
        return {"code": 200, "data": {"lyrics": result.lyrics, "caption": result.caption}, "error": None}
    except Exception:
        import traceback
        traceback.print_exc()
        return {"code": 500, "data": None, "error": "歌词生成异常，请查看电脑日志"}
    finally:
        lyrics_lock.release()

if __name__ == "__main__":
    # Local LAN development only. Do not expose this unauthenticated service to the internet.
    uvicorn.run(app, host=os.environ.get("MUSE_BIND", "0.0.0.0"), port=int(os.environ.get("MUSE_PORT", "8001")), workers=1)
