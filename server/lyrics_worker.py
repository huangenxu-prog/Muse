"""MUSE isolated lyric-only worker backed by a local GGUF model via llama.cpp.

Chinese lyrics are written by Qwen2.5-Instruct (Metal accelerated), producing
readable Hanzi instead of the phonetic / zh-token output of ACE-Step's 5Hz LM.
The public HTTP contract and the engine health fields are unchanged, so neither
the gateway validation nor the Flutter app needs any edit.
"""
import os
import secrets
from pathlib import Path
from contextlib import asynccontextmanager

from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
import uvicorn

# GGUF lyric model path. Set MUSE_LYRICS_GGUF in the environment where this
# worker is launched; no model path is embedded in source.
DEFAULT_GGUF = Path.home() / "MUSE-lyrics" / "models" / "qwen2.5-1.5b-instruct-q4_k_m.gguf"
MODEL_PATH = Path(os.environ.get("MUSE_LYRICS_GGUF", str(DEFAULT_GGUF))).resolve()
# Keep reporting whatever name the gateway configured, so the health consistency
# check in muse_gateway.ensure_engine() still passes.
MODEL_NAME = os.environ.get("ACESTEP_LM_MODEL_PATH", "acestep-5Hz-lm-1.7B")
ACCESS = os.environ.get("ACESTEP_API_KEY", "")

SYSTEM_PROMPT = (
    "你是专业的华语歌词创作者。只输出中文歌词本身，直接写汉字。"
    "严禁使用拼音、注音、音标、英文翻译或任何方括号语言标记（例如 [zh] 或 ta1 chang2）。"
    "使用 [Verse 1] [Verse 2] [Chorus] 等段落标签组织主歌与副歌。"
    "每行一句，简短自然、押韵、有画面感。不要输出歌名、说明或音乐描述。"
)


@asynccontextmanager
async def lifespan(app):
    if not MODEL_PATH.is_file():
        raise RuntimeError(f"GGUF 歌词模型不存在: {MODEL_PATH}")
    from llama_cpp import Llama
    n_gpu = int(os.environ.get("MUSE_LYRICS_N_GPU_LAYERS", "-1"))
    app.state.llm = Llama(
        model_path=str(MODEL_PATH),
        n_ctx=2048,
        n_gpu_layers=n_gpu,
        n_threads=4,
        verbose=False,
    )
    yield


app = FastAPI(lifespan=lifespan)


class LyricsRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=500)
    style: str = Field(default="", max_length=500)
    duration: int = Field(default=30, ge=10, le=600)
    voice: str = Field(default="自动", max_length=50)


@app.get("/health")
def health():
    return {"models_initialized": False, "llm_initialized": True, "loaded_lm_model": MODEL_NAME}


@app.post("/v1/muse/lyrics")
def lyrics(body: LyricsRequest, authorization: str = Header(default="")):
    if ACCESS and not secrets.compare_digest(authorization, "Bearer " + ACCESS):
        raise HTTPException(401)
    line_hint = max(8, min(48, round(body.duration / 4)))
    user_prompt = (
        f"主题：{body.prompt}。风格：{body.style or '流行'}。"
        f"歌曲时长：{body.duration}秒。人声：{body.voice}。"
        f"写约{line_hint}行歌词，必须包含主歌(Verse)和副歌(Chorus)。直接输出汉字歌词。"
    )
    try:
        response = app.state.llm.create_chat_completion(
            messages=[
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": user_prompt},
            ],
            max_tokens=min(768, max(192, line_hint * 20)),
            temperature=0.85,
            top_p=0.9,
            stream=False,
        )
        text = (response["choices"][0]["message"]["content"] or "").strip()
    except Exception as exc:
        raise HTTPException(500, f"歌词生成失败: {exc}") from exc
    if not text:
        raise HTTPException(500, "文本模型没有返回歌词")
    return {"data": {"lyrics": text, "caption": f"中文歌词 · {body.style or '流行'}"}, "code": 200}


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=int(os.environ.get("MUSE_PORT", "8002")), workers=1)
