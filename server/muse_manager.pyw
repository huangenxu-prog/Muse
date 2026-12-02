"""Windows local manager; runs through existing Python, no extra runtime.
Auto-start is per-user at Windows sign-in and opt-in.
"""
import json
import os
import subprocess
import sys
import time
import tkinter as tk
from tkinter import ttk, messagebox
from pathlib import Path
import urllib.request
import winreg
HERE=Path(__file__).resolve().parent
ROOT=Path(os.environ.get("MUSE_ACE_ROOT",str(HERE))).resolve()
DATA=ROOT/"muse_data"
DATA.mkdir(exist_ok=True)
SETTINGS=DATA/"manager.json"
try:options=json.loads(SETTINGS.read_text(encoding="utf-8"))
except (OSError,ValueError):options={}
proc=None
wanted=False
attempts=0
retry_at=0
started_at=0
python=ROOT/".venv"/"Scripts"/"python.exe"
pythonw=ROOT/".venv"/"Scripts"/"pythonw.exe"
REG=r"Software\Microsoft\Windows\CurrentVersion\Run"
app=tk.Tk();app.title("MUSE Server");app.geometry("640x460")
status=tk.StringVar(value="已停止")
details=tk.StringVar(value="等待启动")
auto=tk.BooleanVar(value=False)
recover=tk.BooleanVar(value=bool(options.get("recover",False)))
try:
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER,REG) as key:
        auto.set(bool(winreg.QueryValueEx(key,"MUSE Server")[0]))
except OSError:pass
ttk.Label(app,text="MUSE Server",font=("Segoe UI",22)).pack(pady=12)
ttk.Label(app,textvariable=status).pack()
ttk.Label(app,textvariable=details).pack(pady=6)
def request(path,admin=False):
    headers={}
    if admin:headers["Authorization"]="Bearer "+(DATA/"admin_key.txt").read_text(encoding="utf-8").strip()
    with urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8001"+path,headers=headers),timeout=.6) as r:
        return json.load(r).get("data",{})
def start(reset=True):
    global proc,wanted,attempts,started_at
    if proc and proc.poll() is None:return
    try:
        if request("/health").get("status")=="ok":
            status.set("8001 已有服务运行；请先停止旧服务")
            wanted=False
            return
    except Exception:pass
    if not python.exists():messagebox.showerror("MUSE","未找到 ACE-Step .venv");return
    if reset:attempts=0
    wanted=True
    log=open(DATA/"gateway.log","ab",buffering=0)
    try:
        proc=subprocess.Popen([str(python),str(HERE/"muse_gateway.py")],cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        started_at=time.monotonic()
        status.set("正在启动")
    except OSError as e:
        wanted=False;status.set(str(e))
    finally:log.close()
def stop():
    global proc,wanted
    wanted=False
    if proc and proc.poll() is None:
        subprocess.run(["taskkill","/PID",str(proc.pid),"/T","/F"],capture_output=True,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        try:proc.wait(timeout=8)
        except subprocess.TimeoutExpired:messagebox.showerror("MUSE","服务未停止");return False
    proc=None;status.set("已停止");details.set("服务已停止")
    return True
def refresh():
    global attempts,retry_at
    if proc and proc.poll() is None:
        try:
            h=request("/health")
            if h.get("gateway"):
                status.set("运行中")
                s=request("/v1/muse/stats",True).get("jobs",{})
                details.set(f"音乐模型 {'已加载' if h.get('models_initialized') else '按需加载'} · 排队 {s.get('queued',0)} · 执行 {s.get('running',0)}")
                if time.monotonic()-started_at>120:attempts=0
            else:status.set("端口服务不匹配")
        except Exception:status.set("启动中 / 连接异常")
    elif wanted and proc:
        if recover.get() and attempts<3:
            if time.monotonic()>=retry_at:
                attempts+=1;retry_at=time.monotonic()+15*attempts;start(False)
            else:status.set(f"服务异常，等待第 {attempts+1} 次恢复")
        else:status.set("服务已退出，请查看日志")
    app.after(2000,refresh)
def show_logs():
    f=DATA/"engine.log"
    if not f.exists():f=DATA/"gateway.log"
    if f.exists():os.startfile(str(f))
def toggle_auto():
    try:
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER,REG) as key:
            if auto.get():
                winreg.SetValueEx(key,"MUSE Server",0,winreg.REG_SZ,subprocess.list2cmdline([str(pythonw),str(Path(__file__).resolve()),"--autostart"]))
            else:
                try:winreg.DeleteValue(key,"MUSE Server")
                except FileNotFoundError:pass
    except OSError as e:messagebox.showerror("MUSE",str(e))
def save_options():
    SETTINGS.write_text(json.dumps({"recover":recover.get()}),encoding="utf-8")
def close():
    if proc and proc.poll() is None and not messagebox.askyesno("MUSE","关闭管理窗口并停止服务？"):return
    if stop():app.destroy()
bar=ttk.Frame(app);bar.pack(pady=20)
for label,fn in [("启动服务",start),("停止服务",stop),("重启服务",lambda:stop() and start()),("查看日志",show_logs)]:
    ttk.Button(bar,text=label,command=fn).pack(side="left",padx=5)
ttk.Checkbutton(app,text="Windows 登录后自动启动服务",variable=auto,command=toggle_auto).pack(pady=5)
ttk.Checkbutton(app,text="服务异常退出自动恢复（最多3次）",variable=recover,command=save_options).pack(pady=5)
ttk.Button(app,text="最小化到任务栏",command=app.iconify).pack(pady=5)
ttk.Button(app,text="打开配置目录",command=lambda:os.startfile(str(DATA))).pack(pady=5)
ttk.Label(app,text="管理员密钥在 muse_data/admin_key.txt\n关闭窗口会停止本程序启动的服务。").pack(pady=10)
app.protocol("WM_DELETE_WINDOW",close)
if "--autostart" in sys.argv:
    app.after(100,start);app.after(200,app.iconify)
refresh();app.mainloop()
