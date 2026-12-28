#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="build/OSselecter.app"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
/usr/bin/swiftc -O -framework AppKit -framework ServiceManagement -target arm64-apple-macos13.0 Sources/main.swift -o "$OUT/Contents/MacOS/OSselecter"
cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>OSselecter</string>
<key>CFBundleIdentifier</key><string>org.osselecter.app</string>
<key>CFBundleName</key><string>OSselecter</string>
<key>CFBundleDisplayName</key><string>OSselecter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>OSselecter invokes macOS's normal restart only after you confirm a different startup disk.</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - --timestamp=none "$OUT"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$OUT"
