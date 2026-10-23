#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
swift build -c release
TASK_APP_DIR="$TASK_PROJECT_ROOT/dist/Meatcheck.app"
mkdir -p "$TASK_APP_DIR/Contents/MacOS" "$TASK_APP_DIR/Contents/Resources"
cp .build/release/Meatcheck "$TASK_APP_DIR/Contents/MacOS/Meatcheck"
cat > "$TASK_APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Meatcheck</string>
<key>CFBundleDisplayName</key><string>Meatcheck</string>
<key>CFBundleIdentifier</key><string>local.meatcheck.widget</string>
<key>CFBundleExecutable</key><string>Meatcheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
swift scripts/make-icon.swift "$TASK_PROJECT_ROOT/.build/Meatcheck.iconset"
iconutil -c icns .build/Meatcheck.iconset -o "$TASK_APP_DIR/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$TASK_APP_DIR"
printf 'Built %s\n' "$TASK_APP_DIR"
