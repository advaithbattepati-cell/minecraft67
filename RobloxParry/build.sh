#!/bin/bash
# Build RobloxParry.app (needs Xcode command line tools: xcode-select --install; macOS 14+)
set -e
cd "$(dirname "$0")"
APP=RobloxParry.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
swiftc -parse-as-library -O main.swift -o "$APP/Contents/MacOS/RobloxParry"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RobloxParry</string>
<key>CFBundleIdentifier</key><string>local.robloxparry</string>
<key>CFBundleExecutable</key><string>RobloxParry</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PL
codesign --force --sign - "$APP"
echo "Built $APP — run: open $APP"
