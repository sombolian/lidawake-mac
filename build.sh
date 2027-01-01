#!/bin/zsh
# Builds LidAwake.app. Pass --build-only to leave the installed app alone.
set -euo pipefail
cd "${0:A:h}"
case "${1:-}" in
  ""|--build-only) ;;
  *) echo "Usage: ./build.sh [--build-only]" >&2; exit 2 ;;
esac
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
target="$(uname -m)-apple-macos14.0"
xcrun clang -target "$target" -fobjc-arc -Wall -Wextra -Werror -c VirtualDisplay.m -o build/VirtualDisplay.o
swiftc -O -target "$target" -parse-as-library -import-objc-header VirtualDisplay.h \
  LidAwake.swift LidAwakePanel.swift GlassStyle.swift GlassPanel.swift PanelState.swift AwakePolicy.swift LidSessions.swift PowerModules.swift ModuleSettings.swift \
  AgentActivity.swift JournalIndex.swift Automation.swift DeviceModules.swift build/VirtualDisplay.o \
  -o build/LidAwake.app/Contents/MacOS/LidAwake
cp scripts/lidawake build/LidAwake.app/Contents/Resources/lidawake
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
  <key>CFBundleShortVersionString</key><string>2.0.1</string>
  <key>CFBundleVersion</key><string>9</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocationUsageDescription</key><string>LidAwake uses the Wi-Fi name for rules you configure.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>LidAwake uses the Wi-Fi name for rules you configure.</string>
</dict>
</plist>
PLIST
codesign --force --sign - build/LidAwake.app

if [[ "${1:-}" == --build-only ]]; then
  echo "Built $PWD/build/LidAwake.app"
  exit 0
fi

pkill -x LidAwake 2>/dev/null || true
rm -rf /Applications/LidAwake.app
cp -R build/LidAwake.app /Applications/
open /Applications/LidAwake.app
echo "Installed and launched /Applications/LidAwake.app"
