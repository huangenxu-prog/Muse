# MUSE 2.0 iOS acceptance checklist

Branch feature/muse-2-experience; keep main and Android build workflow unchanged.
Server contract v1: GET /v1/muse/prompt-templates?brief=false, POST /v1/muse/compose. Existing authenticated LAN/public routing. Compose returns a skeleton, not finished lyrics. Do not upload skeleton as finished lyrics. Client caches full template list keyed by configured server; free mode does not require templates. WorkBuddy owns deployed server data; no server API code changed here.

Acceptance on iPhone:
- Original banner/logo, inspiration cards, custom modes with independent drafts, no extra navigation.
- Fetch real template names, select, compose, change voice, write real lyrics, generate; verify live changes without reinstall.
- Quick creation uses matched template when available, existing free pathway otherwise.
- Real task phases, six stable randomized waiting lines, existing hold-to-cancel control, server confirmed failure and retry with preserved inputs.
- Completion auto-saves, edits name/author/photo, audition, share, export; compare layout against approved previews.
- Collapsed work groups, per-version actions, real playback, lyric history, technical labels toggle.
- iOS native 9:16 video uses actual audio segment and measured waveform; test 15/30/60 seconds and full-length on device, verify orientation and audio duration.
- Export actual WAV/source MP3 where available, TXT/PNG/ZIP; WAV->MP3 encoder not implemented. No false extension conversion.
- Server does not supply timed lyrics, so dynamic lyric video disabled, playback displays plain lyrics. Push notification when suspended not implemented; resume uses existing completion logic. Server template intelligent matching is local heuristic, not LLM classification.
- CI analyzes/tests/builds iOS only. Native media and physical appearance require actual device acceptance; successful build does not establish visual match or production backend success.
