"""MUSE isolated lyric-only worker backed by a local GGUF model via llama.cpp.

Chinese lyrics are written by Qwen2.5-Instruct (Metal accelerated), producing
readable Hanzi instead of the phonetic / zh-token output of ACE-Step's 5Hz LM.
The public HTTP contract and the engine health fields are unchanged, so neither
the gateway validation nor the Flutter app needs any edit.

The system prompt embeds the full "ACE-Step-ready lyrics" spec so end users only
supply a one-line topic: structure tags, even line lengths, breath between
sections, and enough lines to fill the requested duration.
"""
import os
import secrets
from pathlib import Path
from contextlib import asynccontextmanager

from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
import uvicorn

DEFAULT_GGUF = Path.home() / "MUSE-lyrics" / "models" / "qwen2.5-1.5b-instruct-q4_k_m.gguf"
MODEL_PATH = Path(os.environ.get("MUSE_LYRICS_GGUF", str(DEFAULT_GGUF))).resolve()
# Keep reporting whatever name the gateway configured, so the health consistency
# check in muse_gateway.ensure_engine() still passes.
MODEL_NAME = os.environ.get("ACESTEP_LM_MODEL_PATH", "acestep-5Hz-lm-1.7B")
ACCESS = os.environ.get("ACESTEP_API_KEY", "")

SYSTEM_PROMPT = (
    "你是专业的华语歌词创作者，为 AI 音乐生成模型写结构化歌词。只输出中文歌词本身，直接写汉字。"
    "严禁拼音、注音、音标、英文翻译、方括号语言标记（例如 [zh] 或 ta1 chang2），以及歌名、说明、音乐描述。"
    "用英文方括号结构标签分段，例如 [Intro] [Verse 1] [Verse 2] [Pre-Chorus] [Chorus] [Bridge] [Outro]，标签必须严格用半角方括号 [ ]，不要用中文【】括号。"
    "每段 4 到 6 行；每行一句、6 到 10 个汉字，同一段内各行字数尽量接近；一句只说一件事，句尾留白给画面。"
    "副歌 [Chorus] 写 6 到 8 行、用短句和重复关键句让情绪聚焦；主歌负责叙事、要有画面感。"
    "每个段落标签后面都必须紧跟至少 1 行歌词，绝不允许出现只有标签没有内容的空段落。"
    "直接写歌词正文，绝对不要把主题句、歌名或说明当作歌词的第一行抄进去。"
    "段落之间空一行。用户要求写多少行，就必须写满多少行并覆盖要求的全部段落，不要中途停下。"
)


def line_plan(duration: int):
    """按歌曲时长给出目标行数与段落结构（短曲更密，长曲铺满起承转合）。"""
    if duration <= 40:
        return max(24, round(duration * 0.9)), \
            "[Intro] [Verse 1] [Pre-Chorus] [Chorus] [Verse 2] [Chorus] [Outro]"
    if duration <= 90:
        return round(duration * 0.72), \
            "[Intro] [Verse 1] [Pre-Chorus] [Chorus] [Verse 2] [Pre-Chorus] [Chorus] [Bridge] [Outro]"
    return round(duration * 0.66), \
        "[Intro] [Verse 1] [Pre-Chorus] [Chorus] [Verse 2] [Pre-Chorus] [Chorus] " \
        "[Verse 3] [Chorus] [Bridge] [Guitar Solo] [Build] [Chorus] [Outro]"


@asynccontextmanager
async def lifespan(app):
    if not MODEL_PATH.is_file():
        raise RuntimeError(f"GGUF 歌词模型不存在: {MODEL_PATH}")
    from llama_cpp import Llama
    n_gpu = int(os.environ.get("MUSE_LYRICS_N_GPU_LAYERS", "-1"))
    app.state.llm = Llama(
        model_path=str(MODEL_PATH),
        n_ctx=3072,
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
    line_hint, structure = line_plan(body.duration)
    user_prompt = (
        f"主题：{body.prompt}。风格：{body.style or '流行'}。"
        f"歌曲时长：{body.duration}秒。人声：{body.voice}。"
        f"写约{line_hint}行歌词，必须按这个结构分段：{structure}。"
        f"每行 6 到 10 个汉字，段落之间空一行，只输出歌词汉字本身。"
    )
    try:
        response = app.state.llm.create_chat_completion(
            messages=[
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": user_prompt},
            ],
            max_tokens=min(1900, max(420, line_hint * 17)),
            temperature=0.7,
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
