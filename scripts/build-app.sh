#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
TASK_VERSION="${MEATCHECK_VERSION:-0.8.1}"
TASK_BUILD="${MEATCHECK_BUILD:-10}"
# MEATCHECK_UNIVERSAL=1 builds one binary for Apple silicon and Intel Macs (used for releases).
if [[ "${MEATCHECK_UNIVERSAL:-0}" == "1" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  TASK_BINARY=.build/apple/Products/Release/Meatcheck
else
  swift build -c release
  TASK_BINARY=.build/release/Meatcheck
fi
TASK_APP_DIR="$TASK_PROJECT_ROOT/dist/Meatcheck.app"
rm -rf "$TASK_APP_DIR"
mkdir -p "$TASK_APP_DIR/Contents/MacOS" "$TASK_APP_DIR/Contents/Resources"
cp "$TASK_BINARY" "$TASK_APP_DIR/Contents/MacOS/Meatcheck"
cat > "$TASK_APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Meatcheck</string>
<key>CFBundleDisplayName</key><string>Meatcheck</string>
<key>CFBundleIdentifier</key><string>local.meatcheck.widget</string>
<key>CFBundleExecutable</key><string>Meatcheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$TASK_VERSION</string>
<key>CFBundleVersion</key><string>$TASK_BUILD</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
swift scripts/make-icon.swift "$TASK_PROJECT_ROOT/.build/Meatcheck.iconset"
iconutil -c icns .build/Meatcheck.iconset -o "$TASK_APP_DIR/Contents/Resources/AppIcon.icns"
# Use a stable Developer ID/Apple Development identity when configured; otherwise ad-hoc sign.
TASK_SIGNING_IDENTITY="${MEATCHECK_SIGNING_IDENTITY:--}"
codesign --force --sign "$TASK_SIGNING_IDENTITY" "$TASK_APP_DIR"
printf 'Built %s\n' "$TASK_APP_DIR"
