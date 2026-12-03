# MUSE macOS gateway — first integration

This branch reuses the existing single-task MUSE supervisor. No mobile build or Caddy/CA change. It requires the already installed Apple Silicon ACE-Step Python; does not install packages or download models. Real model integration must be tested on the user's Mac.

1. Extract the gateway artifact to a separate directory, e.g. ~/MUSE-gateway. Keep ACE-Step's files and existing Caddy config intact.
2. Stop the existing ACE-Step API and Gradio sessions gracefully before launching (8001/8002 must be free, avoid duplicate models). Do not kill unrelated processes. Use the existing running Python interpreter path, not the broken .venv symlink. Confirm by listing the actual interpreter path and testing imports.
3. Reuse the Caddy access key in an owner-only plain-text file (0600); never disclose it, echo it, pass it on the command line, or rotate it without updating the phone and Caddy together. If stored as an env file, create a separate 0600 file containing only the existing value locally. Confirm the Caddy allowlist and Authorization header requirement; 8001/8002 must never be publicly forwarded.
4. Run the launcher using the installed Python. Example (verify actual interpreter directory spelling):

```sh
ROOT="$HOME/Desktop/ACE-Step-1.5"
"$ROOT/python_embeded/bin/python3.11" "$HOME/MUSE-gateway/launch_muse_macos.py" --ace-root "$ROOT" --api-key-file "$HOME/.config/muse/api-key"
```

Add --llama-server /actual/path/llama-server --lyrics-model /actual/path/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf after confirming both paths and support for --api-key-file / -ngl. Without these arguments a new config has lyrics disabled. Existing muse_data/config.json overrides defaults; inspect non-secret settings before any migration. The official ACE-Step child listens only on 127.0.0.1:8002 and uses MLX configuration with automatic device/precision; actual MLX activation must be checked in engine.log. The 8001 gateway listens on loopback by default. For the existing app's LAN-only admin screen, opt in with --lan-admin ONLY on a trusted private LAN; this exposes the authenticated API on local interfaces and the legacy admin transport is HTTP. Caddy must not proxy admin routes.

5. Verify /health without a key returns 401; with the same key, verify data.service=MUSE, data.gateway=true, data.status=ok. Use a local Python request that reads the key file, not a curl command containing the secret in argv. Verify Caddy via the existing root.crt, not curl -k. Unauthenticated public access must return 401; ensure public admin routes are blocked. Then test phone connection, 15s music, lyrics, cancellation, concurrent rejection, and audio retrieval. Report measured runtime and memory; do not claim readiness from health alone.
6. Rollback: stop the new launcher with Ctrl-C, restart the previous ACE-Step service using its original command; leave Caddy and the CA unchanged. No data deletion. Install a LaunchAgent and graphical manager only after the foreground gateway and inference tests pass.

Note: CI tests the gateway contract with mocked inference, not M1 model inference. The official API version on the user's machine may differ; capture the actual health JSON and engine log (redact secrets) if a child fails. 
