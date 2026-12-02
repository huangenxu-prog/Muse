$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$ProgressPreference = 'SilentlyContinue'
$root = Join-Path $PSScriptRoot 'muse_data'
$models = Join-Path $root 'lyrics_models'
$llama = Join-Path $root 'llama_cpp'
New-Item -ItemType Directory -Force $models,$llama | Out-Null
$zip = Join-Path $root 'llama-b12243.zip'
$model = Join-Path $models 'qwen2.5-1.5b-instruct-q4_k_m.gguf'
function Fetch-Verified($url,$dest,$hash) {
    if ((Test-Path $dest) -and ((Get-FileHash $dest -Algorithm SHA256).Hash -eq $hash)) { return }
    $part = "$dest.part"
    Write-Host "Downloading $dest"
    & curl.exe -fL --retry 3 -C - -o $part $url
    if ($LASTEXITCODE -ne 0) { throw "Download failed. Rerun to resume: $part" }
    if ((Get-FileHash $part -Algorithm SHA256).Hash -ne $hash) { Remove-Item $part; throw "SHA256 mismatch: $dest" }
    Move-Item -Force $part $dest
}
Fetch-Verified 'https://github.com/ggml-org/llama.cpp/releases/download/b12243/llama-b12243-bin-win-cpu-x64.zip' $zip '038273c00b5a41101d02f1f1210a00f5f4441e5e2c5b0f880e576f4d013ba058'
Expand-Archive -Force $zip $llama
if (-not (Get-ChildItem $llama -Filter llama-server.exe -Recurse)) { throw 'llama-server.exe missing' }
Fetch-Verified 'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/dd26da440ef0330c47919d1ecae0966d24022222/qwen2.5-1.5b-instruct-q4_k_m.gguf' $model '6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e'
Write-Host 'Ready. Restart MUSE Server, then select gguf:qwen2.5-1.5b-instruct-q4_k_m.gguf in model settings.'
