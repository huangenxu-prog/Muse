$ErrorActionPreference = 'Stop'
$root = 'D:\MUSE\ACE-Step-1.5'
$python = Join-Path $root '.venv\Scripts\python.exe'
if (!(Test-Path $python)) { throw 'MUSE Python environment not found.' }
if (!$env:ACESTEP_API_KEY) { $env:ACESTEP_API_KEY = [Environment]::GetEnvironmentVariable('ACESTEP_API_KEY','User') }
if (!$env:ACESTEP_API_KEY) { throw 'ACESTEP_API_KEY not configured.' }
$env:MUSE_WEB_HOST = '192.168.1.102'
$env:MUSE_WEB_PORT = '8003'
$env:MUSE_WEB_DB = Join-Path $root 'muse_data\web_preview.sqlite3'
New-Item -ItemType Directory -Force (Split-Path $env:MUSE_WEB_DB) | Out-Null
& $python (Join-Path $PSScriptRoot 'server.py')
