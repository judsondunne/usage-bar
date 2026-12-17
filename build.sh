#!/bin/zsh
# Builds UsageBar.app next to this script.
set -e
cd "$(dirname "$0")"; A="$PWD/Usage Bar.app"; rm -rf "$A" .build; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" .build/i.iconset
CLAUDE_ICON=/Applications/Claude.app/Contents/Resources/electron.icns
[[ -f "$CLAUDE_ICON" ]] || CLAUDE_ICON="$HOME/Applications/Claude.app/Contents/Resources/electron.icns"
if [[ -f "$CLAUDE_ICON" ]]; then
    iconutil -c iconset "$CLAUDE_ICON" -o .build/cl.iconset
fi
CURSOR_ICON=/Applications/Cursor.app/Contents/Resources/Cursor.icns
[[ -f "$CURSOR_ICON" ]] || CURSOR_ICON="$HOME/Applications/Cursor.app/Contents/Resources/Cursor.icns"
if [[ -f "$CURSOR_ICON" ]]; then
    sips -s format png "$CURSOR_ICON" --out .build/cursor-source.png >/dev/null
fi
python3 icons.py ".build/cl.iconset/icon_512x512@2x.png" .build
cp sessions.py "$A/Contents/Resources/"
cp .build/claude.png .build/codex.png "$A/Contents/Resources/"
[[ ! -f .build/cursor.png ]] || cp .build/cursor.png "$A/Contents/Resources/"
for s in 16 32 128 256 512; do sips -z $s $s .build/app.png --out .build/i.iconset/icon_${s}x$s.png >/dev/null; sips -z $((s*2)) $((s*2)) .build/app.png --out .build/i.iconset/icon_${s}x$s@2x.png >/dev/null; done
iconutil -c icns .build/i.iconset -o "$A/Contents/Resources/AppIcon.icns"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.usagebar.app</string><key>CFBundleName</key><string>Usage Bar</string><key>CFBundleExecutable</key><string>UsageBar</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>1</string><key>CFBundleIconFile</key><string>AppIcon</string><key>LSMinimumSystemVersion</key><string>14.0</string><key>LSUIElement</key><true/></dict></plist>
P
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.0 main.swift SessionPanel.swift ProviderSelection.swift UsageStatus.swift WeeklyPace.swift CursorUsage.swift CursorBar.swift -lsqlite3 -o "$A/Contents/MacOS/UsageBar"
codesign --force --sign - "$A"; rm -rf .build; echo built
