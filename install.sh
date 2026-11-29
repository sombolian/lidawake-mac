#!/bin/bash
# Installs the latest LidAwake release into /Applications and launches it.
#   curl -fsSL https://raw.githubusercontent.com/sombolian/lidawake-mac/main/install.sh | bash
set -euo pipefail

url="https://github.com/sombolian/lidawake-mac/releases/latest/download/LidAwake.zip"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Downloading LidAwake…"
curl -fsSL "$url" -o "$tmp/LidAwake.zip"
ditto -x -k "$tmp/LidAwake.zip" "$tmp"

pkill -x LidAwake 2>/dev/null || true
rm -rf /Applications/LidAwake.app
mv "$tmp/LidAwake.app" /Applications/
# The app is signed locally, not notarized by Apple: clear the download flag so macOS lets it open.
xattr -dr com.apple.quarantine /Applications/LidAwake.app 2>/dev/null || true

open /Applications/LidAwake.app
echo "LidAwake installed. Look for the laptop icon in your menu bar."
