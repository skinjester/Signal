#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "SIGNAL requires macOS and the Apple command line tools." >&2
  exit 1
fi
xcrun --find clang >/dev/null
xcrun --find swiftc >/dev/null
version="$(tr -d '[:space:]' < VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid VERSION: $version" >&2; exit 1; }
arch="$(uname -m)"
target="${arch}-apple-macos13.0"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p build/counters build/dist/macos
counter="build/counters/macos-${arch}.txt"
old=0
if [[ -f "$counter" ]]; then old="$(cat "$counter")"; fi
[[ "$old" =~ ^[0-9]+$ ]] || { echo "Invalid build counter" >&2; exit 1; }
next=$((10#$old + 1))
printf -v serial '%03d' "$next"
name="SIGNAL-${version}-b${serial}"
stage="$(mktemp -d "$PWD/build/staging.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun --sdk macosx clang -O2 -target "$target" -isysroot "$sdk" -std=gnu11 -c Sources/Clock.c -o "$stage/Clock.o"
xcrun --sdk macosx clang -O2 -target "$target" -isysroot "$sdk" -fobjc-arc -fblocks -Wno-deprecated-declarations -c Sources/Monitor.m -o "$stage/Monitor.o"
xcrun --sdk macosx clang -O2 -target "$target" -isysroot "$sdk" -fobjc-arc -fblocks -Wno-deprecated-declarations -c Sources/AudioMeter.m -o "$stage/AudioMeter.o"
xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library -target "$target" -sdk "$sdk" \
  -import-objc-header Sources/Monitor.h Sources/SIGNAL.swift Sources/Theme.swift "$stage/Monitor.o" "$stage/AudioMeter.o" "$stage/Clock.o" \
  -framework Foundation -framework AppKit -framework SwiftUI -framework CoreAudio -framework CoreMIDI -framework IOKit -framework CoreText \
  -o "$app/Contents/MacOS/SIGNAL"
cp Resources/* "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SIGNAL</string>
<key>CFBundleIdentifier</key><string>com.skinjester.signal</string>
<key>CFBundleName</key><string>SIGNAL</string>
<key>CFBundleDisplayName</key><string>SIGNAL</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$next</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>SIGNAL measures the level of audio sent to each output device. Audio is not recorded or saved.</string>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
# Prefer a Developer ID, then the local development certificate, then an ad-hoc signature.
identity="${SIGNAL_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -n 1)"
fi
if [[ -z "$identity" ]] && security find-identity -p codesigning | grep -q '"SIGNAL Development"'; then
  identity="SIGNAL Development"
fi
if [[ "$identity" == "Developer ID Application:"* ]]; then
  codesign --force --options runtime --timestamp --entitlements scripts/SIGNAL.entitlements --sign "$identity" "$app"
elif [[ -n "$identity" && "$identity" != "-" ]]; then
  codesign --force --sign "$identity" "$app"
else
  identity="ad-hoc"
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
echo "Signed with $identity"
dest="$PWD/build/dist/macos/$name"
if [[ -e "$dest" ]]; then echo "Build destination already exists: $dest" >&2; exit 1; fi
mkdir "$dest"
mv "$app" "$dest/"
printf '%d\n' "$next" > "$counter"
echo "Built $dest/$name.app"
