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
<key>CFBundleShortVersionString</key><string>0.8.1</string>
<key>CFBundleVersion</key><string>10</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Question service for Get color back (see proxy/README.md). Without a URL the build has no code checks.
if [ -n "${MEATCHECK_QUIZ_URL:-}" ]; then
  plutil -insert MeatcheckQuizURL -string "$MEATCHECK_QUIZ_URL" "$TASK_APP_DIR/Contents/Info.plist"
  if [ -n "${MEATCHECK_QUIZ_TOKEN:-}" ]; then
    plutil -insert MeatcheckQuizToken -string "$MEATCHECK_QUIZ_TOKEN" "$TASK_APP_DIR/Contents/Info.plist"
  fi
else
  echo "Note: MEATCHECK_QUIZ_URL is not set; this build has no Get color back test." >&2
fi
swift scripts/make-icon.swift "$TASK_PROJECT_ROOT/.build/Meatcheck.iconset"
iconutil -c icns .build/Meatcheck.iconset -o "$TASK_APP_DIR/Contents/Resources/AppIcon.icns"
# Use a stable Developer ID/Apple Development identity when configured; otherwise ad-hoc sign.
TASK_SIGNING_IDENTITY="${MEATCHECK_SIGNING_IDENTITY:--}"
codesign --force --sign "$TASK_SIGNING_IDENTITY" "$TASK_APP_DIR"
printf 'Built %s\n' "$TASK_APP_DIR"
