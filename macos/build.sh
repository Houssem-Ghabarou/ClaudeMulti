#!/bin/bash
# Builds macos/dist/ClaudeMulti.app (universal: Apple silicon + Intel) and ClaudeMulti-macOS.dmg
# for GitHub Releases. Needs only the Xcode command-line tools (xcode-select --install).
#   Usage:  ./macos/build.sh            build app + dmg
#           ./macos/build.sh --install  also copy the app to ~/Applications
#           ./macos/build.sh --dev      include the test hooks (CLAUDEMULTI_DEV); never release this
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
dist="$here/dist"
app="$dist/ClaudeMulti.app"
tmp="$(mktemp -d)"
flags=()
for a in "$@"; do [ "$a" = "--dev" ] && flags+=(-D CLAUDEMULTI_DEV); done
trap 'rm -rf "$tmp"' EXIT

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# 1. Compile for both CPU types, then join them.
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library ${flags[@]+"${flags[@]}"} \
    -target "$arch-apple-macos13.0" \
    -o "$tmp/ClaudeMulti-$arch" "$here"/Sources/*.swift
done
lipo -create -output "$app/Contents/MacOS/ClaudeMulti" "$tmp/ClaudeMulti-arm64" "$tmp/ClaudeMulti-x86_64"

# 2. Info.plist and icon (made from the same logo as the Windows app).
cp "$here/Info.plist" "$app/Contents/Info.plist"
iconset="$tmp/AppIcon.iconset"
mkdir -p "$iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$root/assets/logo-512.png" --out "$iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); [ $d -gt 512 ] && d=512
  sips -z $d $d "$root/assets/logo-512.png" --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

# 3. Ad-hoc signature (no Apple developer account needed; see README for Gatekeeper).
codesign --force --deep --sign - "$app"

# 4. Disk image for a GitHub Release: the app plus an Applications link to drag it onto.
dmg="$dist/ClaudeMulti-macOS.dmg"
stage="$tmp/dmg"
mkdir -p "$stage"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$dmg" "$dist/ClaudeMulti-macOS.zip"
hdiutil create -quiet -volname "ClaudeMulti" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"
( cd "$dist" && shasum -a 256 ClaudeMulti-macOS.dmg > SHA256SUMS-macOS.txt )
echo "Built $app ($(du -sh "$app" | cut -f1)) and $(basename "$dmg") ($(du -h "$dmg" | cut -f1))"
cat "$dist/SHA256SUMS-macOS.txt"

if [[ " $* " == *" --install "* ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/ClaudeMulti.app"
  cp -R "$app" "$HOME/Applications/"
  echo "Installed to ~/Applications/ClaudeMulti.app"
fi
