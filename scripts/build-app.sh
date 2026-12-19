#!/bin/zsh
# Đóng gói DeskBuddy thành .app bundle để chạy có GUI (nhân vật + menu bar).
# Tên app (kỹ thuật) = DeskBuddy; tên hiển thị trên UI do Branding.swift quyết định.
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)

echo "▸ Building release…"
swift build -c release

BIN="$(swift build -c release --show-bin-path)/DeskBuddy"
MCP_BIN="$(swift build -c release --show-bin-path)/DeskBuddyMCP"
BUNDLE_RES="$(swift build -c release --show-bin-path)/DeskBuddy_DeskBuddy.bundle"

APP="$ROOT/DeskBuddy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/DeskBuddy"
[ -f "$MCP_BIN" ] && cp "$MCP_BIN" "$APP/Contents/MacOS/DeskBuddyMCP"

# Copy resource bundle (sprites) vào Contents/Resources/ — Bundle.module dò ở
# Bundle.main.resourceURL (tức Contents/Resources) khi app được launch qua .app.
if [ -d "$BUNDLE_RES" ]; then
  cp -R "$BUNDLE_RES" "$APP/Contents/Resources/"
fi

# App icon
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>DeskBuddy</string>
  <key>CFBundleDisplayName</key>     <string>DeskBuddy</string>
  <key>CFBundleIdentifier</key>      <string>vn.deskbuddy</string>
  <key>CFBundleVersion</key>         <string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleExecutable</key>      <string>DeskBuddy</string>
  <key>CFBundleIconFile</key>        <string>AppIcon</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>LSMinimumSystemVersion</key>  <string>14.0</string>
  <key>LSUIElement</key>            <true/>
  <key>NSHighResolutionCapable</key> <true/>
  <key>NSAccessibilityUsageDescription</key> <string>Cotlet dùng Accessibility để đọc phụ đề Teams và trạng thái các phiên Claude.</string>
  <key>NSBluetoothAlwaysUsageDescription</key> <string>Dùng Bluetooth để bật đèn báo rảnh/bận BusyLight (chỉ khi bật trong menu).</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLSchemes</key>
      <array><string>deskbuddy</string></array>
      <key>CFBundleURLName</key>
      <string>vn.deskbuddy</string>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Ghi commit vào Info.plist để gói chẩn đoán biết đồng nghiệp đang chạy bản nào.
GIT_SHA=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
/usr/libexec/PlistBuddy -c "Add :DeskBuddyGitSHA string $GIT_SHA" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true

echo "▸ Done building: $APP"

# ── Cài vào ~/Applications để gọi tiện (Spotlight/Launchpad) ──────────────
# Không cần sudo (khác /Applications). App đang chạy sẽ được thoát + mở lại
# để "build xong là thấy bản mới" — macOS không tự thay app đang chạy.
DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/DeskBuddy.app"
mkdir -p "$DEST_DIR"

# Thoát bản đang chạy (nếu có) trước khi đè.
if pgrep -x DeskBuddy >/dev/null 2>&1; then
  echo "▸ Thoát DeskBuddy đang chạy…"
  osascript -e 'tell application id "vn.deskbuddy" to quit' 2>/dev/null || pkill -x DeskBuddy 2>/dev/null || true
  # chờ tối đa ~3s cho process thoát hẳn
  for _ in 1 2 3 4 5 6; do pgrep -x DeskBuddy >/dev/null 2>&1 || break; sleep 0.5; done
fi

rm -rf "$DEST"
cp -R "$APP" "$DEST"

# Sign với Developer ID để chạy được trên máy khác (Gatekeeper pass)
codesign --force --deep --sign "Developer ID Application: Truong Cong Thang (N5986X5976)" \
  --entitlements "$ROOT/DeskBuddy.entitlements" \
  --options runtime \
  "$DEST" 2>&1 && echo "▸ Signed (Developer ID)" || echo "▸ codesign failed, continuing unsigned"

echo "▸ Đã cài: $DEST"

# Mở lại bản mới (bỏ qua bằng NO_LAUNCH=1 ./scripts/build-app.sh)
if [ "${NO_LAUNCH:-0}" != "1" ]; then
  open "$DEST"
  echo "▸ Đã mở lại DeskBuddy (hiển thị: Cotlet)."
else
  echo "  Mở bằng: open \"$DEST\""
fi
