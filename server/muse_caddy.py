"""Manage only the Caddy process started by MUSE; preserve existing TLS assets."""
import http.client
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import time

LAN="192.168.1.102"
PUBLIC="39.174.168.96"
PORT=8443

def find_caddy():
    exe=shutil.which("caddy.exe") or shutil.which("caddy")
    if exe:return exe
    local=os.environ.get("LOCALAPPDATA")
    if local:
        base=Path(local)/"Microsoft"/"WinGet"
        link=base/"Links"/"caddy.exe"
        if link.is_file():return str(link)
        for p in sorted((base/"Packages").glob("CaddyServer.Caddy_*"),reverse=True):
            for candidate in p.glob("**/caddy.exe"):
                if candidate.is_file():return str(candidate)
    return None

def port_busy():
    try:
        with socket.create_connection((LAN,PORT),timeout=.25):return True
    except OSError:return False

def https_health(ca,key):
    ctx=ssl.create_default_context(cafile=str(ca))
    def call(headers):
        conn=http.client.HTTPSConnection(PUBLIC,PORT,timeout=.7,context=ctx)
        try:
            raw=socket.create_connection((LAN,PORT),timeout=.7)
            try:conn.sock=ctx.wrap_socket(raw,server_hostname=PUBLIC)
            except BaseException:
                raw.close()
                raise
            conn.request("GET","/health",headers=headers)
            response=conn.getresponse()
            return response.status,response.read(16384)
        finally:conn.close()
    denied,_=call({})
    if denied!=401:raise RuntimeError("未授权访问未被拒绝")
    status,body=call({"Authorization":"Bearer "+key})
    if status!=200:raise RuntimeError("HTTPS 返回 HTTP "+str(status))
    info=json.loads(body).get("data",{})
    if info.get("status")!="ok" or info.get("gateway") is not True:
        raise RuntimeError("HTTPS 后端不是 MUSE 网关")

class CaddyController:
    def __init__(self,root,data):
        self.root=Path(root);self.data=Path(data)
        self.config=self.root/"Caddyfile"
        self.ca=self.root.parent/"caddy-data"/"pki"/"authorities"/"local"/"root.crt"
        self.proc=None;self.key="";self.status="未启动"
        self.next_start=0;self.next_probe=0;self.launch_at=0;self.attempts=0

    def running(self):
        return self.proc is not None and self.proc.poll() is None

    def reset(self,key):
        self.key=key;self.attempts=0;self.next_start=0;self.next_probe=0
        self.status="等待网关启动"

    def ensure(self,recover=False):
        now=time.monotonic()
        if self.running():
            if now<self.next_probe:return self.status
            self.next_probe=now+10
            try:
                https_health(self.ca,self.key)
                self.status="HTTPS 就绪 · 本机鉴权与证书验证通过"
                if now-self.launch_at>120:self.attempts=0
            except Exception as exc:
                self.status="HTTPS 尚未就绪 · "+(str(exc)[:120] if isinstance(exc,(RuntimeError,ssl.SSLError)) else type(exc).__name__)
            return self.status
        if self.proc is not None:
            self.proc=None;self.status="Caddy 已退出 · 查看 caddy.log"
            self.next_start=now+15
        if self.attempts and (not recover or self.attempts>=4):return self.status
        if now<self.next_start:return self.status
        if not self.config.is_file():
            self.status="未配置外网 · 找不到 Caddyfile";return self.status
        if not self.key.strip():
            self.status="外网未启动 · 缺少 API Key";return self.status
        if not self.ca.is_file() or not self.ca.with_name("root.key").is_file():
            self.status="外网未启动 · 原证书缺失，禁止自动重建";return self.status
        try:
            config=self.config.read_text(encoding="utf-8-sig")
            if '{$ACESTEP_API_KEY}' not in config or 'tls internal' not in config:
                self.status="外网未启动 · 检查 Caddyfile 鉴权及证书配置";return self.status
        except (OSError,UnicodeError):
            self.status="外网未启动 · 无法读取 Caddyfile";return self.status
        if port_busy():
            self.status="8443 已被占用 · 请先停止手动 Caddy";return self.status
        exe=find_caddy()
        if not exe:
            self.status="外网未启动 · 未找到已安装的 Caddy";return self.status
        env=os.environ.copy();env["ACESTEP_API_KEY"]=self.key
        self.attempts+=1;self.next_start=now+15
        try:
            with (self.data/"caddy.log").open("ab",buffering=0) as log:
                self.proc=subprocess.Popen([exe,"run","--config",str(self.config),"--adapter","caddyfile"],cwd=str(self.root),env=env,stdout=log,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
            self.launch_at=now;self.next_probe=now+2
            self.status="Caddy 正在启动"
        except OSError as exc:
            self.status="Caddy 启动失败 · "+type(exc).__name__
        return self.status

    def stop(self):
        if self.running():
            try:
                self.proc.terminate();self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                try:self.proc.kill();self.proc.wait(timeout=3)
                except (OSError,subprocess.TimeoutExpired):
                    self.status="Caddy 未停止 · 请检查日志";return False
            except OSError:
                if self.running():
                    self.status="Caddy 未停止 · 请检查日志";return False
        self.proc=None;self.key="";self.attempts=0;self.status="已停止"
        return True
