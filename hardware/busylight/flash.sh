#!/bin/bash
# Nạp firmware vào ESP32-C3 Super Mini.
#   ./flash.sh                 tự tìm cổng: rút mạch C3 ra, Enter, cắm lại
#   ./flash.sh /dev/cu.usbmodemXXXX
# Dò cổng "mới xuất hiện" để không nạp nhầm vào mạch S3 đang cắm cùng lúc.
set -euo pipefail
cd "$(dirname "$0")"
source ~/esp/esp-idf-v6.1.1/export.sh >/dev/null 2>&1

PORT="${1:-}"
if [ -z "$PORT" ]; then
  read -r -p "Rút mạch C3 ra khỏi Mac (nếu đang cắm) rồi bấm Enter… " _
  before=$(ls /dev/cu.usbmodem* 2>/dev/null || true)
  echo "Giờ cắm mạch C3 vào (cáp USB-C có dây dữ liệu). Đang chờ…"
  for _ in $(seq 1 60); do
    now=$(ls /dev/cu.usbmodem* 2>/dev/null || true)
    PORT=$(comm -13 <(echo "$before" | sort) <(echo "$now" | sort) | head -1)
    [ -n "$PORT" ] && break
    sleep 1
  done
  [ -n "$PORT" ] || { echo "Không thấy cổng mới. Thử cáp khác, hoặc giữ nút BOOT trong lúc cắm."; exit 1; }
fi
echo "Cổng C3: $PORT"
idf.py build
idf.py -p "$PORT" flash monitor
