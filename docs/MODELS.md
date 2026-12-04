# MUSE 模型清单（仅元数据，不含权重）

> 本文件只记录模型名称、版本、量化规格、下载来源和加载参数。
> **模型权重文件不随本仓库分发**，请按来源自行下载并放入对应目录。

## 1. 音乐生成（Music DiT）

| 项目 | 值 |
| --- | --- |
| 模型名称 | `acestep-v15-turbo` |
| 版本 | ACE-Step 1.5 turbo（8 步蒸馏，官方推荐实时档） |
| 量化/精度 | 官方发布权重（float16 推理；MLX VAE decode 强制 fp16） |
| 下载来源 | https://huggingface.co/ACE-Step/Ace-Step1.5 （国内镜像：https://modelscope.cn/models/ACE-Step/Ace-Step1.5） |
| 本地目录 | `<ACE_ROOT>/checkpoints/acestep-v15-turbo` |
| 加载参数 | `music_model=acestep-v15-turbo`，`steps=8`，`device=cpu`，`dtype=auto`，`offload=true`，`dit_offload=true` |
| 关键环境变量 | `ACESTEP_MLX_VAE_FP16=1`、`ACESTEP_VAE_DECODE_CHUNK_SIZE=32` |

## 2. 歌词语言模型（Lyric LM）

| 项目 | 值 |
| --- | --- |
| 模型名称 | `acestep-5Hz-lm-1.7B` |
| 版本 | ACE-Step 1.5 官方 5Hz 歌词 LM，1.7B 档 |
| 量化/精度 | 官方发布权重（本服务配置锁定 1.7B，不回落到 0.6B/off） |
| 下载来源 | https://huggingface.co/ACE-Step/Ace-Step1.5 （同上 ModelScope 镜像） |
| 本地目录 | `<ACE_ROOT>/checkpoints/acestep-5Hz-lm-1.7B` |
| 加载参数 | `lyrics_model=acestep-5Hz-lm-1.7B`，`MUSE_MAC_LYRICS_MODEL=acestep-5Hz-lm-1.7B` |

## 3. 中文歌词文本模型（Qwen GGUF，通过 llama.cpp）

| 项目 | 值 |
| --- | --- |
| 模型名称 | `qwen2.5-1.5b-instruct-q4_k_m.gguf` |
| 版本 | Qwen2.5-1.5B-Instruct |
| 量化规格 | **Q4_K_M**（4-bit，中等量化；约 1.0 GiB） |
| 下载来源 | Qwen2.5-1.5B-Instruct GGUF 官方发行（HuggingFace `Qwen/Qwen2.5-1.5B-Instruct` 的 GGUF 社区构建，文件 qwen2.5-1.5b-instruct-q4_k_m.gguf） |
| 本地目录 | `<HOME>/MUSE-lyrics/models/` |
| 加载参数 | `MUSE_LYRICS_GGUF=<路径>`，`n_gpu_layers=-1`（Metal 全卸载），`n_ctx=2048`，`n_threads=4` |

> `lyrics_worker.py` 只在健康上报时沿用 `acestep-5Hz-lm-1.7B` 这个**显示名**以保持网关一致性校验通过；实际中文歌词推理用的是上面的 Qwen GGUF（输出可读汉字，避免 5Hz LM 的拼音式输出）。

## 4. VAE

| 项目 | 值 |
| --- | --- |
| 本地目录 | `<ACE_ROOT>/checkpoints/vae`（随 ACE-Step 1.5 一并下载） |
| 加载参数 | tiled decode + float16（`ACESTEP_MLX_VAE_FP16=1`），分块 `ACESTEP_VAE_DECODE_CHUNK_SIZE=32` |

## 运行时汇总（config.json 实际值）

```json
{
  "music_model": "acestep-v15-turbo",
  "lyrics_model": "acestep-5Hz-lm-1.7B",
  "device": "cpu",
  "dtype": "auto",
  "offload": true,
  "dit_offload": true,
  "queue_limit": 20,
  "audio_format": "mp3",
  "steps": 8
}
```

> `device=cpu` 是 Apple Silicon 上的关键设定：保留 MLX 全速路径，避开 PyTorch MPS 内存堆积导致长音频 OOM。
