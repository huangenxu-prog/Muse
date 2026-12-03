#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="$PWD/dist/MUSE Server.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -parse-as-library -O -target arm64-apple-macos13.0 server/macos/MUSEServer.swift -o "$APP/Contents/MacOS/MUSE Server"
cp server/{muse_gateway.py,start_muse.py,lyrics_worker.py,launch_muse_macos.py} "$APP/Contents/Resources/"
cp server/macos/manager_backend.py "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MUSE Server</string>
<key>CFBundleIdentifier</key><string>com.museai.server.manager</string>
<key>CFBundleName</key><string>MUSE Server</string>
<key>CFBundleDisplayName</key><string>MUSE Server</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$PWD/dist/MUSE-Server-macOS-arm64.zip"
