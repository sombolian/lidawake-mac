#!/bin/zsh
# Builds LidAwake.app and installs it to /Applications.
set -euo pipefail
cd "${0:A:h}"
rm -rf build && mkdir -p build/LidAwake.app/Contents/{MacOS,Resources} build/AppIcon.iconset

# Icon (drawn in code by MakeIcon.swift)
swiftc -O MakeIcon.swift -o build/make-icon
build/make-icon build/icon-1024.png
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon-1024.png --out build/AppIcon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon-1024.png --out build/AppIcon.iconset/icon_${n}x${n}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o build/LidAwake.app/Contents/Resources/AppIcon.icns

# App
swiftc -O -parse-as-library LidAwake.swift -o build/LidAwake.app/Contents/MacOS/LidAwake
cat > build/LidAwake.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>LidAwake</string>
  <key>CFBundleDisplayName</key><string>LidAwake</string>
  <key>CFBundleIdentifier</key><string>local.lidawake</string>
  <key>CFBundleExecutable</key><string>LidAwake</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2.1</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - build/LidAwake.app

pkill -x LidAwake 2>/dev/null || true
rm -rf /Applications/LidAwake.app
cp -R build/LidAwake.app /Applications/
open /Applications/LidAwake.app
echo "Installed and launched /Applications/LidAwake.app"
