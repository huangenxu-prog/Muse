"""Windows local manager; runs through existing Python, no extra runtime.
Auto-start is per-user at Windows sign-in and opt-in.
"""
import atexit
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
from muse_caddy import CaddyController
import queue
import threading
try:
    import pystray
    from PIL import Image, ImageDraw
except ImportError:
    pystray=None
HERE=Path(__file__).resolve().parent
ROOT=Path(os.environ.get("MUSE_ACE_ROOT",str(HERE))).resolve()
DATA=ROOT/"muse_data"
DATA.mkdir(exist_ok=True)
caddy=CaddyController(ROOT,DATA)
atexit.register(caddy.stop)
SETTINGS=DATA/"manager.json"
try:options=json.loads(SETTINGS.read_text(encoding="utf-8"))
except (OSError,ValueError):options={}
proc=None
tray=None
tray_actions=queue.SimpleQueue()
wanted=False
attempts=0
retry_at=0
started_at=0
python=ROOT/".venv"/"Scripts"/"python.exe"
pythonw=ROOT/".venv"/"Scripts"/"pythonw.exe"
REG=r"Software\Microsoft\Windows\CurrentVersion\Run"
app=tk.Tk();app.title("MUSE Server");app.geometry("660x580")
status=tk.StringVar(value="已停止")
details=tk.StringVar(value="等待启动")
https_status=tk.StringVar(value="外网 HTTPS：未启动")
auto=tk.BooleanVar(value=False)
recover=tk.BooleanVar(value=bool(options.get("recover",False)))
try:
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER,REG) as key:
        auto.set(bool(winreg.QueryValueEx(key,"MUSE Server")[0]))
except OSError:pass
ttk.Label(app,text="MUSE Server",font=("Segoe UI",22)).pack(pady=12)
ttk.Label(app,textvariable=status).pack()
ttk.Label(app,textvariable=details).pack(pady=6)
ttk.Label(app,textvariable=https_status,wraplength=620).pack(pady=6)
def request(path,admin=False):
    headers={}
    if admin:headers["Authorization"]="Bearer "+(DATA/"admin_key.txt").read_text(encoding="utf-8").strip()
    with urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8001"+path,headers=headers),timeout=.6) as r:
        return json.load(r).get("data",{})
def access_key():
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER,"Environment") as key:
            value=winreg.QueryValueEx(key,"ACESTEP_API_KEY")[0]
            if isinstance(value,str):return value.strip()
    except OSError:pass
    return os.environ.get("ACESTEP_API_KEY","").strip()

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
    key=access_key()
    env=os.environ.copy()
    env['ACESTEP_API_KEY']=key
    caddy.reset(key)
    https_status.set('外网 HTTPS：等待网关启动')
    log=open(DATA/"gateway.log","ab",buffering=0)
    try:
        proc=subprocess.Popen([str(python),str(HERE/"muse_gateway.py")],cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        started_at=time.monotonic()
        status.set("正在启动")
    except OSError as e:
        wanted=False;status.set(str(e))
    finally:log.close()
def stop():
    global proc,wanted
    wanted=False
    if not caddy.stop():
        https_status.set('外网 HTTPS：'+caddy.status)
        messagebox.showerror('MUSE','Caddy 未停止，请检查日志')
        return False
    https_status.set('外网 HTTPS：已停止')
    if proc and proc.poll() is None:
        subprocess.run(["taskkill","/PID",str(proc.pid),"/T","/F"],capture_output=True,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        try:proc.wait(timeout=8)
        except subprocess.TimeoutExpired:messagebox.showerror("MUSE","服务未停止");return False
    proc=None;status.set("已停止");details.set("服务已停止")
    return True
def refresh():
    global attempts,retry_at
    while not tray_actions.empty():
        fn=tray_actions.get()
        fn()
        try:
            if not app.winfo_exists():return
        except tk.TclError:return
    if proc and proc.poll() is None:
        try:
            h=request("/health")
            if h.get("gateway"):
                status.set("运行中")
                https_status.set("外网 HTTPS："+caddy.ensure(recover.get()))
                s=request("/v1/muse/stats",True).get("jobs",{})
                details.set(f"音乐模型 {'已加载' if h.get('models_initialized') else '按需加载'} · 排队 {s.get('queued',0)} · 执行 {s.get('running',0)}")
                if time.monotonic()-started_at>120:attempts=0
            else:status.set("端口服务不匹配")
        except Exception:status.set("启动中 / 连接异常")
    elif wanted and proc:
        if caddy.running():
            if not caddy.stop():
                https_status.set("外网 HTTPS："+caddy.status)
                app.after(2000,refresh)
                return
            https_status.set("外网 HTTPS：网关已退出，Caddy 已停止")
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
def show_caddy_logs():
    f=DATA/"caddy.log"
    if f.exists():os.startfile(str(f))
    else:messagebox.showinfo("MUSE","暂无 Caddy 日志")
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
def restore():
    app.deiconify();app.lift()
def hide():
    if tray is not None:
        app.withdraw()
    else:
        app.iconify()
def exit_manager():
    if ((proc and proc.poll() is None) or caddy.running()) and not messagebox.askyesno("MUSE","退出管理器并停止服务？"):return
    if not stop():return
    if tray is not None:tray.stop()
    app.destroy()
def close():
    if tray is not None:hide()
    else:exit_manager()
def setup_tray():
    global tray
    if pystray is None:return
    try:
        im=Image.new("RGBA",(64,64),(0,0,0,0))
        dr=ImageDraw.Draw(im)
        dr.rounded_rectangle((1,1,62,62),radius=15,fill="#7546cb")
        for index,height in enumerate([16,28,40,24,12]):
            x=13+index*8;dr.rounded_rectangle((x,32-height//2,x+4,32+height//2),radius=2,fill="white")
        def dispatch(fn):
            return lambda icon,item:tray_actions.put(fn)
        tray=pystray.Icon("MUSE_Server",im,"MUSE Server",pystray.Menu(
            pystray.MenuItem("打开 MUSE",dispatch(restore),default=True),
            pystray.MenuItem("启动服务",dispatch(start)),
            pystray.MenuItem("停止服务",dispatch(stop)),
            pystray.MenuItem("查看日志",dispatch(show_logs)),
            pystray.MenuItem("HTTPS 日志",dispatch(show_caddy_logs)),
            pystray.MenuItem("退出",dispatch(exit_manager))))
        tray.run_detached()
    except Exception:
        tray=None
def install_tray():
    if not messagebox.askyesno("MUSE","安装可选系统托盘组件？仅安装 pystray 及其必要依赖，不重新安装 ACE-Step 或模型。"):return
    button_tray.config(state="disabled")
    details.set("正在安装托盘组件…")
    def install():
        try:
            result=subprocess.run([str(python),"-m","pip","install","pystray==0.19.5"],capture_output=True,text=True,encoding="utf-8",errors="replace",creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0),timeout=180)
            if result.returncode!=0:raise RuntimeError(result.stderr[-1000:])
            tray_actions.put(lambda:messagebox.showinfo("MUSE","托盘组件安装成功，请退出并重新打开管理器。"))
        except Exception as exc:
            err=str(exc)
            tray_actions.put(lambda:messagebox.showerror("MUSE","托盘组件安装失败："+err))
        finally:
            tray_actions.put(lambda:button_tray.config(state="normal"))
    threading.Thread(target=install,daemon=True).start()
bar=ttk.Frame(app);bar.pack(pady=20)
for label,fn in [("启动服务",start),("停止服务",stop),("重启服务",lambda:stop() and start()),("查看日志",show_logs),("HTTPS 日志",show_caddy_logs)]:
    ttk.Button(bar,text=label,command=fn).pack(side="left",padx=5)
ttk.Checkbutton(app,text="Windows 登录后自动启动服务",variable=auto,command=toggle_auto).pack(pady=5)
ttk.Checkbutton(app,text="服务异常退出自动恢复（最多3次）",variable=recover,command=save_options).pack(pady=5)
setup_tray()
ttk.Button(app,text="最小化到系统托盘" if tray is not None else "最小化到任务栏",command=hide).pack(pady=5)
if tray is None:
    button_tray=ttk.Button(app,text="安装可选系统托盘组件",command=install_tray);button_tray.pack(pady=5)
ttk.Button(app,text="退出管理器",command=exit_manager).pack(pady=5)
ttk.Button(app,text="打开配置目录",command=lambda:os.startfile(str(DATA))).pack(pady=5)
ttk.Label(app,text="管理员密钥在 muse_data/admin_key.txt\nCaddy 复用既有配置、根证书和访问密钥，不需 Shell。\n托盘启用后，关闭窗口仅隐藏；退出管理器才停止服务。").pack(pady=10)
app.protocol("WM_DELETE_WINDOW",close)
if "--autostart" in sys.argv:
    app.after(100,start);app.after(200,hide)
refresh();app.mainloop()
