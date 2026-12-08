#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
swift build
TASK_BUNDLE="$TASK_PROJECT_ROOT/.build/SessionConnectionCheck.app"
mkdir -p "$TASK_BUNDLE/Contents/MacOS"
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" -I .build/debug/Modules scripts/VerifySessionConnection.swift .build/debug/MeatcheckCore.build/*.o -o "$TASK_BUNDLE/Contents/MacOS/SessionConnectionCheck"
cat > "$TASK_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.meatcheck.session-connection-check</string>
<key>CFBundleExecutable</key><string>SessionConnectionCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$TASK_BUNDLE"
"$TASK_BUNDLE/Contents/MacOS/SessionConnectionCheck" --data-directory "$TASK_PROJECT_ROOT/.build/session-connection-check"
