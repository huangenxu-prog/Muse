# MUSE 服务端（macOS / Apple Silicon 生产版）

本目录是 MUSE 音乐生成服务的**服务端源码**，从一台实际运行的 macOS（M1/16GB）生产环境同步而来。
对应分支：`server/mac-production`。

> 只含源码、配置模板、依赖清单与接口文档。**不含模型权重、API Key、证书私钥、真实公网 IP、运行日志或用户作品。**

## 架构

```
App / 客户端
    │ HTTPS (Bearer key)
    ▼
Caddy 8443  ──反代──▶  MUSE 网关 8001 (muse_gateway.py)
                          │ 任务队列（单 worker，queue_limit=20）
                          ├──音乐生成──▶ ACE-Step 引擎 8002 (子进程，常驻+预热)
                          └──歌词生成──▶ lyrics_worker.py (Qwen GGUF / llama.cpp)
```

- **muse_gateway.py**：API 网关 + 任务队列 + 状态查询 + 取消 + 声部清洗 + 引擎生命周期（常驻/预热/加载/释放）。
- **lyrics_worker.py**：独立歌词服务，llama.cpp 加载 Qwen2.5 GGUF，输出可读中文歌词。
- **launch_muse_macos.py**：进程启动器，管理环境变量、密钥加载、引擎拉起。
- **start_muse.py**：ACE-Step 侧启动入口。
- **manager_backend.py**：MUSE Server 桌面管理器后端（服务启停、状态、日志、模型配置、TLS 自检）。

## 快速部署

1. 准备 ACE-Step 1.5 环境，下载模型（见 `docs/MODELS.md`）。
2. 安装依赖：`pip install -r server/requirements.txt`。
3. 复制并填写配置模板：
   - `server/config.json.example` → `<ACE_ROOT>/muse_data/config.json`
   - `server/start-gateway.sh.example` → 填好路径后可执行
   - `server/Caddyfile.example` → `~/.config/caddy/Caddyfile`
   - `server/com.museai.gateway.manager.plist.example` → `~/Library/LaunchAgents/com.museai.gateway.manager.plist`
4. 生成 API Key（0600 权限文件），Caddy 鉴权片段与网关 `--api-key-file` 必须用同一把密钥。
5. 加载 LaunchAgent：`launchctl load ~/Library/LaunchAgents/com.museai.gateway.manager.plist`。
6. 验证：`curl -H "Authorization: Bearer <key>" https://localhost:8443/health` 应返回 `status=ok`、`models_initialized=true`、`queue_mode=true`。

## 接口文档

- `docs/接口文档_提示词模板.md`：提示词模板接口（契约 v1，冻结）。
- `docs/提示词模板库_7套风格.md`：7 套风格模板说明。
- 通用接口见下文。

## 主要 API

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/health` | 健康检查（status/models_initialized/queue_mode/queue_limit） |
| POST | `/v1/muse/music_task` | 提交音乐生成（返回 task_id） |
| POST | `/v1/muse/lyrics_task` | 提交歌词生成 |
| POST | `/query_result` | 查询任务状态与结果（含 `ahead` 排队位次） |
| POST | `/v1/muse/cancel` | 取消任务 |
| GET | `/v1/audio?path=...` | 下载生成的音频（需 Bearer） |
| GET | `/v1/muse/prompt-templates` | 提示词模板列表（`brief=true` 摘要） |
| POST | `/v1/muse/compose` | 按风格/主题/情绪补全 caption + 歌词骨架 |
| GET/POST | `/v1/muse/config` | 读取/更新服务配置（管理接口，禁止经公网反代） |
| GET | `/v1/muse/stats` | 任务统计（管理接口） |

所有接口需 Header `Authorization: Bearer <api-key>`。响应外壳 `{"data":..., "code":200, "error":null}`。

## 配置要点（M1/16GB 实测最优）

- `device=cpu`：保留 MLX 全速，避开 MPS 内存堆积导致长音频 OOM。
- 8 步 turbo DiT + 1.7B 歌词 LM。
- `ACESTEP_MLX_VAE_FP16=1` + `ACESTEP_VAE_DECODE_CHUNK_SIZE=32`：降低 VAE 解码峰值内存。
- 引擎常驻 + 启动预热：模型只在服务启动时加载一次，不长驻反复重载。
- 单 worker 队列：同时只生成一首，避免双模型推理撑爆 16GB；超出排队不拒绝。

## 安全说明

- 所有密钥来自环境变量 / 0600 文件，源码无硬编码。
- 公网 IP、内网 IP、本地路径、模型路径均已改为占位符或 `Path.home()` 相对形式。
- 管理接口 `/v1/muse/config`、`/v1/muse/stats` 在 Caddy 层返回 403，禁止公网访问。
