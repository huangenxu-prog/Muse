"""Windows local manager; start with pythonw.exe. No model reinstallation."""
import os
import subprocess
import sys
import tkinter as tk
from tkinter import ttk, messagebox
from pathlib import Path
import urllib.request
HERE=Path(__file__).resolve().parent
ROOT=Path(os.environ.get("MUSE_ACE_ROOT",str(HERE))).resolve()
DATA=ROOT/"muse_data"
DATA.mkdir(exist_ok=True)
proc=None
python=ROOT/".venv"/"Scripts"/"python.exe"
app=tk.Tk();app.title("MUSE Server");app.geometry("620x420")
status=tk.StringVar(value="已停止")
ttk.Label(app,text="MUSE Server",font=("Segoe UI",22)).pack(pady=12)
ttk.Label(app,textvariable=status).pack()
ttk.Label(app,text="局域网服务 · 8001").pack(pady=5)
def start():
    global proc
    if proc and proc.poll() is None:return
    if not python.exists():messagebox.showerror("MUSE","未找到 ACE-Step .venv");return
    log=open(DATA/"gateway.log","ab",buffering=0)
    try:proc=subprocess.Popen([str(python),str(HERE/"muse_gateway.py")],cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
    finally:log.close()
    status.set("正在启动")
def stop():
    global proc
    if proc and proc.poll() is None:
        # Windows /T terminates only this gateway's process tree, including its model worker.
        subprocess.run(["taskkill","/PID",str(proc.pid),"/T","/F"],capture_output=True,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        try:proc.wait(timeout=8)
        except subprocess.TimeoutExpired:messagebox.showerror("MUSE","服务未停止");return
    proc=None;status.set("已停止")
def refresh():
    if proc and proc.poll() is None:
        try:
            with urllib.request.urlopen("http://127.0.0.1:8001/health",timeout=.4) as r:
                status.set("运行中" if r.status==200 else "启动中")
        except Exception:status.set("启动中 / 连接异常")
    elif proc:status.set("服务已退出，请查看日志")
    app.after(2000,refresh)
def show_logs():
    f=DATA/"engine.log"
    if not f.exists():f=DATA/"gateway.log"
    if f.exists():os.startfile(str(f))
def close():
    if proc and proc.poll() is None and not messagebox.askyesno("MUSE","关闭管理窗口并停止服务？"):return
    stop();app.destroy()
bar=ttk.Frame(app);bar.pack(pady=20)
for label,fn in [("启动服务",start),("停止服务",stop),("重启服务",lambda:(stop(),start())),("查看日志",show_logs)]:
    ttk.Button(bar,text=label,command=fn).pack(side="left",padx=5)
ttk.Button(app,text="打开配置目录",command=lambda:os.startfile(str(DATA))).pack(pady=8)
ttk.Label(app,text="管理员密钥在 muse_data/admin_key.txt\n关闭窗口会停止本程序启动的服务。").pack(pady=10)
app.protocol("WM_DELETE_WINDOW",close);refresh();app.mainloop()
