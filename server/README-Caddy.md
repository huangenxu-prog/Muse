# MUSE Server + Caddy
适用于已配置公网 8443 的 Windows 主机。更新 muse_manager.pyw 与 muse_caddy.py 到 ACE-Step 根目录，保留 MUSE-Server.bat、Caddyfile、D:\MUSE\caddy-data、muse_data、.venv 和所有模型。不要覆盖证书或密钥。
部署前等待任务完成，退出旧 MUSE 管理器（包括托盘），手动 Caddy 窗口按 Ctrl+C 停止。重新打开 MUSE-Server.bat，点击启动服务。管理器读取当前 Windows 用户 ACESTEP_API_KEY 环境变量并传给网关和 Caddy；不需要另外开 PowerShell。未配置密钥或缺少原根证书时不启动外网组件。8443 已被其他进程占用时仅提示，不强制结束。
HTTPS 状态显示本机证书和鉴权测试，不代表远端运营商或路由器可达。用手机关闭 Wi-Fi 实际验证。停止服务或退出管理器时终止自己启动的 Caddy。最小化/隐藏不停止。原自动恢复设置控制 Caddy 异常恢复最多三次。未修改路由器、防火墙、系统证书、Caddyfile、移动客户端或模型。
回滚：停止新版管理器，恢复旧 muse_manager.pyw，手动启动 Caddy。强制结束管理器可能留下 Caddy 进程；不要盲目结束未知进程。
