#!/bin/bash
# Created by Василий Маслов on 15.11.2026.
set -euo pipefail

fixture="$(cd "$(dirname "$0")" && pwd)"
output="${1:?Pass an absolute path for the fixture .app}"
case "$output" in /*/LatencyProbe.app) ;; *) exit 64;; esac
mkdir -p "$output"

sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library \
  -sdk "$sdk" -target "$(uname -m)-apple-ios18.0-simulator" \
  "$fixture/LatencyProbe.swift" -o "$output/LatencyProbe"
cat > "$output/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!-- Created by Василий Маслов on 15.11.2026. -->
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>example.test.LatencyProbe</string>
  <key>CFBundleExecutable</key><string>LatencyProbe</string>
  <key>CFBundleName</key><string>LatencyProbe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>18.0</string>
  <key>UILaunchScreen</key><dict/>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
  </dict>
</dict></plist>
PLIST
codesign --force --sign - "$output"
