"""Run the MUSE gateway with the existing Apple Silicon ACE-Step Python."""
import argparse
import os
import platform
import socket
import stat
from pathlib import Path

def read_key(path):
    p=Path(path).expanduser().resolve(strict=True)
    mode=p.stat()
    if not stat.S_ISREG(mode.st_mode) or mode.st_uid!=os.getuid() or mode.st_mode & 0o077:
        raise ValueError("API key file must be a regular file owned by this user, mode 0600")
    key=p.read_text(encoding="utf-8").strip()
    if len(key)<24 or any(c.isspace() for c in key):
        raise ValueError("API key is missing or invalid")
    return p,key

def require_free_port(host,port):
    with socket.socket() as s:
        try:s.bind((host,port))
        except OSError as exc:raise RuntimeError(f"Port {port} is occupied; stop the existing service explicitly") from exc

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ace-root",required=True,type=Path)
    parser.add_argument("--api-key-file",required=True,type=Path)
    parser.add_argument("--llama-server",type=Path)
    parser.add_argument("--lyrics-model",type=Path)
    parser.add_argument("--lan-admin",action="store_true",help="Expose authenticated gateway on trusted LAN only; never forward 8001")
    args=parser.parse_args()
    if platform.system()!="Darwin" or platform.machine()!="arm64":
        parser.error("Apple Silicon macOS is required")
    root=args.ace_root.expanduser().resolve(strict=True)
    if not (root/"acestep"/"api_server.py").is_file() or not (root/"checkpoints"/"acestep-v15-turbo").is_dir():
        parser.error("ACE-Step root or installed turbo checkpoint missing")
    p,key=read_key(args.api_key_file)
    host="0.0.0.0" if args.lan_admin else "127.0.0.1"
    require_free_port(host,8001)
    require_free_port("127.0.0.1",8002)
    if bool(args.lyrics_model)!=bool(args.llama_server):
        parser.error("Provide both lyrics model and llama-server, or neither")
    os.umask(0o077)
    os.environ.update(MUSE_MAC_PROFILE="1",MUSE_ACE_ROOT=str(root),MUSE_API_KEY_FILE=str(p),
        ACESTEP_API_KEY=key,MUSE_GATEWAY_BIND=host,MUSE_MAC_LYRICS_MODEL="off")
    if args.lyrics_model:
        model=args.lyrics_model.expanduser().resolve(strict=True)
        exe=args.llama_server.expanduser().resolve(strict=True)
        if model.suffix!=".gguf" or not model.is_file() or not exe.is_file() or not os.access(exe,os.X_OK):
            parser.error("Invalid GGUF model or llama-server")
        os.environ.update(MUSE_GGUF_DIR=str(model.parent),MUSE_LLAMA_SERVER=str(exe),
            MUSE_MAC_LYRICS_MODEL="gguf:"+model.name)
    os.chdir(root)
    import uvicorn
    from muse_gateway import app
    uvicorn.run(app,host=host,port=8001,workers=1)

if __name__=="__main__":main()
