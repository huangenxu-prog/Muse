#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="$PWD/dist/MUSE Server.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -parse-as-library -O -target arm64-apple-macos13.0 server/macos/MUSEServer.swift -o "$APP/Contents/MacOS/MUSE Server"
cp server/{muse_gateway.py,start_muse.py,lyrics_worker.py,launch_muse_macos.py} "$APP/Contents/Resources/"
cp server/macos/manager_backend.py "$APP/Contents/Resources/"
ICONSET="$PWD/dist/MUSE.iconset"
mkdir -p "$ICONSET"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" MUSE-icon.png --out "$ICONSET/icon_${n}x${n}.png" >/dev/null
  double=$((n * 2))
  sips -z "$double" "$double" MUSE-icon.png --out "$ICONSET/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/MUSE.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MUSE Server</string>
<key>CFBundleIdentifier</key><string>com.museai.server.manager</string>
<key>CFBundleName</key><string>MUSE Server</string>
<key>CFBundleDisplayName</key><string>MUSE Server</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>MUSE</string>
<key>CFBundleShortVersionString</key><string>0.1.3</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$PWD/dist/MUSE-Server-macOS-arm64.zip"
