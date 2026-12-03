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

## Native MUSE Server manager (Apple Silicon)

Download the MUSE-Server-macOS-arm64 artifact after CI succeeds, unzip the inner ZIP, place MUSE Server.app in Applications. This is an ad-hoc signed development app, not notarized. In Settings, verify the actual Python, ACE-Step root, API key file, llama-server and GGUF model paths. Select the existing public root certificate (root.crt) for the optional HTTPS check. No key values are entered or copied into the app, only local file paths.

The manager can monitor an already running MUSE gateway without taking it over. Do not stop a running external gateway until WorkBuddy records its exact original startup mechanism, and music/lyrics are validated. When idle, stop that gateway by its original mechanism, then press Start. The manager installs only its own user LaunchAgent (com.museai.gateway.manager), uses a versioned copy of bundled server code, reuses the existing models and data, and starts automatically after user login. Stop removes its own LaunchAgent. It refuses to kill other processes or overwrite unrelated services. Closing the manager leaves the gateway running. Caddy remains independent. The model pane uses the existing local admin key file and API; it does not download models.

The HTTPS test connects to the LAN Caddy address on 8443 with the public IP identity and provided private CA, checks correct/wrong/missing access keys, and checks that even the local administrator key cannot read admin configuration through Caddy. It does not prove off-network connectivity. Use the phone on cellular for that test. A Mac which sleeps or logs out cannot be assumed to remain accessible. Real-device and GPU inference acceptance remains required.

### Manager 0.1.1
Native sidebar, status dashboard, task counters, installed-model configuration and bounded recent-log viewer. The port indicator only checks TCP reachability; the explicit HTTPS check is required to validate TLS and authentication. Logs redact known API/admin keys and Bearer values; raw files may still contain sensitive information. Existing externally started services are monitored without taking over their lifecycle. No change to the Caddy configuration, app certificate or mobile code.

### Manager 0.1.2
The default settings page shows a read-only auto-discovery action and the administrator key file selector; detailed paths are under Advanced. Discovery inspects known MUSE project directories and verifies the selected admin key against the live local config endpoint when available. It cannot infer a changed in-memory key from a stale file. Never print key values. The gateway health endpoint accepts either valid access or administrator key, preserving the existing mobile management status contract; stats/config remain admin-only and Caddy remains unchanged. Restart the actual gateway with the updated source when idle, not merely the UI, to fix mobile status. Do not overwrite a WorkBuddy deployment before recording its actual root, launch flags and key paths.

### Manager 0.1.3 — Caddy monitoring and restart
The overview identifies actual Caddy TCP listeners on 8443 with lsof and ps. It correlates the listener with the PID/ancestor of an existing user LaunchAgent whose name or executable identifies Caddy. Only when a unique match exists can the manager use launchctl kickstart -k on that existing label. It does not install, edit, unload, or regenerate Caddy configuration, certificates, secrets or routes. Running creation tasks or unavailable admin stats block restart when the gateway is reachable. After restart it confirms a changed Caddy listener PID, checks 8443 reachability and, when root.crt is configured, verifies TLS/auth. If WorkBuddy launched Caddy outside a recognizable user LaunchAgent, only monitoring is available until its actual launch mechanism is confirmed. No process arguments or launchctl environment are exposed to the UI. The mobile app remains unchanged.

### Manager 0.1.4 — deployed log compatibility
Reads the actual WorkBuddy engine log under ~/.local/share/muse-ace-root/muse_data/engine.log and the stdout/stderr paths declared in com.muse.gateway and com.caddy.server LaunchAgents. Keeps the manager's own log locations as fallback. The log viewer shows the chosen path and refreshes the selected stream every two seconds while visible. Missing or unsupported log files are reported, not fabricated; no service restart or configuration change is needed to read them. Auto-discovery recognizes the deployed root when replacing the stale Desktop default. No mobile changes.
