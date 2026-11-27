#!/bin/zsh
# Đóng gói DeskBuddy thành .app bundle để chạy có GUI (nhân vật + menu bar).
# Tên app (kỹ thuật) = DeskBuddy; tên hiển thị trên UI do Branding.swift quyết định.
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

echo "▸ Building release…"
swift build -c release

BIN="$(swift build -c release --show-bin-path)/DeskBuddy"
BUNDLE_RES="$(swift build -c release --show-bin-path)/DeskBuddy_DeskBuddy.bundle"

APP="$ROOT/DeskBuddy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/DeskBuddy"

# Copy resource bundle (sprites) cạnh binary — Bundle.module tìm ở đây.
if [ -d "$BUNDLE_RES" ]; then
  cp -R "$BUNDLE_RES" "$APP/Contents/MacOS/"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>DeskBuddy</string>
  <key>CFBundleDisplayName</key>     <string>DeskBuddy</string>
  <key>CFBundleIdentifier</key>      <string>local.deskbuddy</string>
  <key>CFBundleVersion</key>         <string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleExecutable</key>      <string>DeskBuddy</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>LSMinimumSystemVersion</key>  <string>14.0</string>
  <key>LSUIElement</key>            <true/>
  <key>NSHighResolutionCapable</key> <true/>
</dict>
</plist>
PLIST

echo "▸ Done: $APP"
echo "  Mở bằng: open \"$APP\"   (hoặc double-click trong Finder)"
