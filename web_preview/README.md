# MUSE 手机网页版 · 公司局域网测试
独立目录，不修改原生 App 和 8001 网关，不需要停止 Caddy。以原生 0.1.3 设计为基准，原色值、三个 Tab、创作表单、歌词、作品、播放器、五秒取消。
 
## Windows 启动
确保电脑 MUSE Server 正在运行，且已更新到 single_task 网关。下载本分支 ZIP，解压后在 PowerShell 执行 web_preview/Start-Web.ps1（可用 powershell -ExecutionPolicy Bypass -File 路径）。使用既有 .venv 和当前用户 ACESTEP_API_KEY，不写密钥到文件或前端。控制台打印邀请链接，发给同一可信公司 Wi-Fi 内的同事。关闭窗口即停止网页服务。

管理员 PowerShell（首次）：New-NetFirewallRule -DisplayName "MUSE Web LAN 8003" -Direction Inbound -Protocol TCP -LocalAddress 192.168.1.102 -LocalPort 8003 -RemoteAddress 192.168.1.0/24 -Action Allow

仅限可信内网 HTTP，**不要将 8003 映射到公网**。网页浏览器无法通过 JS 内置信任私有根证书；外网版须另行配置公信 CA HTTPS、Secure cookie、限流与访问授权。当前 8443 Caddy 配置无需改动。HTTP 邀请及会话在局域网链路上不加密，不适合不可信 Wi-Fi。

## 体验
无需设置、账户或输入 API Key。邀请 fragment 自动兑换 HttpOnly 同源会话。每个浏览器各自保留 IndexedDB 作品、草稿和未完成任务。后端按会话校验任务与音频归属，只允许指定网关方法；管理接口不开放。原有网关保证全局单任务，忙时返回 409。同一任务 id 恢复，避免重复提交。邀请每次重启随机生成，已有会话有效七天。作品在本机浏览器保存，清理站点数据会删除；导出音频可备份。手机网页在后台可能被浏览器暂停，返回时恢复查询；锁屏播放、分享行为取决于系统浏览器。

## 验收
- 375/390/430px 手机宽度三个 Tab，布局颜色和原生一致性，键盘遮挡。
- 新歌词、手动编辑、使用歌词、纯音乐和带歌词生成；后台返回、断网重连；按住不足5秒不得取消，满5秒取消。
- 作品保存、刷新后播放、歌词、导出、重命名、删除；两台手机相互隔离；第二个任务被现有网关拒绝。
- 无邀请、跨会话查询/音频、跨站 POST、管理接口必须拒绝。
- 真机 Safari 和 Android Chrome 验证，浏览器的原生控件、系统字体与 Flutter 可能有差异。
