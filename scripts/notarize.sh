#!/bin/zsh
# Notarize + staple DeskBuddy.app để chạy được trên máy khác không bị Gatekeeper chặn.
# Chạy sau khi build-app.sh xong, trước khi share app.
# Yêu cầu: keychain profile "notarytool-cotlet" đã setup bằng:
#   xcrun notarytool store-credentials "notarytool-cotlet" --apple-id <email> --team-id N5986X5976
set -e

DEST="$HOME/Applications/DeskBuddy.app"
ZIP="/tmp/DeskBuddy-notarize.zip"

echo "▸ Zipping $DEST…"
ditto -c -k --keepParent "$DEST" "$ZIP"

echo "▸ Submitting to Apple notary service…"
xcrun notarytool submit "$ZIP" --keychain-profile "notarytool-cotlet" --wait

echo "▸ Stapling…"
xcrun stapler staple "$DEST"

rm -f "$ZIP"
echo "▸ Done. App sẵn sàng share."
