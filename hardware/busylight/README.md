# BusyLight: đèn báo rảnh/bận qua Bluetooth

Mạch **ESP32-C3 Super Mini** gắn 2 LED 5mm. DeskBuddy đẩy trạng thái mà nó đang hiển thị
(mood của nhân vật, tính trong `StatusMonitor.swift`) xuống mạch qua **Bluetooth LE**
(`Sources/DeskBuddy/BusyLightLink.swift`).

| DeskBuddy | Đèn |
|---|---|
| Không có phiên Claude, hoặc tất cả rảnh (`noSession`, `idle`) | **xanh** sáng |
| Có phiên đang chạy hoặc treo (`working`, `error`) | **đỏ** sáng |
| Có phiên chờ bạn trả lời / duyệt quyền (`attention`) | **đỏ nháy** |
| Mạch chưa nối được với Mac | xanh chớp rất mờ mỗi 3 giây |

## Phần 1. Lắp đèn (không cần hàn, không cần điện trở)

### Cần gì
- 1 mạch ESP32-C3 Super Mini
- 1 LED đỏ, 1 LED xanh lá (5mm)
- Cáp USB-C **có truyền dữ liệu** (cáp chỉ sạc sẽ không nạp được)
- Dây dupont: chỉ cần nếu mạch đã hàn sẵn hàng chân (xem bước 2)

### Bước 1. Nhận biết chân LED
Mỗi LED có 2 chân:
- **Chân dài** là chân dương (+)
- **Chân ngắn** là chân âm (−). Nhìn kỹ, mép vành nhựa phía chân này bị vạt phẳng.

Nếu lỡ cắt chân bằng nhau: nhìn vào trong bóng, **miếng kim loại to hơn** là chân âm (−).

### Bước 2. Tìm 4 lỗ cần dùng trên mạch
Đặt mạch ngửa, đầu cắm USB-C quay lên trên. Một hàng lỗ có in chữ:

```
                 [ USB-C ]
               5V  o     o  5
               G   o     o  6
               3.3 o     o  7
  xanh, dài  → 4   o     o  8
  xanh, ngắn → 3   o     o  9
  (trống)      2   o     o  10
  đỏ, dài    → 1   o     o  20
  đỏ, ngắn   → 0   o     o  21
```

Hàng ghi `5V, G, 3.3, 4, 3, 2, 1, 0` là hàng ta dùng. Hãy **đọc chữ in trên mạch** cho chắc
(chữ có thể in ở mặt sau), vì mạch mỗi hãng in hơi khác.

| LED | Chân dài (+) vào lỗ | Chân ngắn (−) vào lỗ |
|---|---|---|
| Xanh | **4** | **3** |
| Đỏ | **1** | **0** |

Lỗ **2** để trống. Hai LED nằm cạnh nhau, không chạm chân vào nhau.

### Bước 3. Cắm LED
**Cách A: mạch chưa hàn hàng chân (chỉ có lỗ trống).**
Cắm thẳng chân LED vào lỗ. Khoảng cách 2 chân LED vừa đúng 2 lỗ cạnh nhau.
Lỗ hơi rộng nên LED dễ lỏng: bẻ nhẹ 2 chân LED hơi **choãi ra** một chút trước khi cắm, để
mỗi chân tì vào thành lỗ. Nếu vẫn lỏng, quấn một vòng băng dính giữ LED vào mạch.
Không để chân LED đâm xuyên chạm vào chân khác ở mặt dưới.

**Cách B: mạch đã hàn hàng chân (có các chân kim loại nhô ra).**
Dùng 4 sợi dupont **cái–cái**: một đầu chụp vào chân LED, đầu kia chụp vào chân mạch theo bảng trên.
Có thể dùng màu dây để nhớ: dây đỏ cho chân (+), dây đen cho chân (−).

### Bước 4. Kiểm tra
Cắm USB-C vào Mac. Mỗi lần mạch khởi động, **đèn đỏ sáng 1 giây rồi đèn xanh sáng 1 giây**.
- Đèn nào không sáng: rút USB, **xoay ngược LED đó** (đổi 2 chân cho nhau), cắm lại.
- Vẫn không sáng: kiểm tra chân có cắm đúng số lỗ không, LED có lỏng không.

### Vì sao không cần điện trở?
Bình thường LED phải có điện trở 220–330Ω để khỏi quá dòng. Hóa đơn không có điện trở nên
firmware làm thay: đặt 4 chân ở mức **dòng yếu nhất** của chip và băm xung để giảm độ sáng.
Chân (−) cũng là một chân GPIO kéo xuống 0V nên không cần dây GND. Cách này chạy ổn cho đèn báo,
nhưng nếu tiện đi mua thì nên lấy vài con **điện trở 220Ω hoặc 330Ω** (vài nghìn đồng), cắm nối
tiếp vào chân dài của mỗi LED cho bền lâu.

---

## Phần 2. Nạp firmware vào mạch C3

Cần ESP-IDF v6.1.1 ở `~/esp/esp-idf-v6.1.1`.

```bash
cd hardware/busylight
./flash.sh
```

Script hỏi bạn rút rồi cắm lại mạch C3, nhờ vậy nó biết cổng nào là C3 kể cả khi mạch S3 đang
cắm cùng lúc. Biết cổng rồi thì gọi thẳng `./flash.sh /dev/cu.usbmodemXXXX`.
Nạp xong, màn hình log hiện `dang quang ba BLE 'BusyLight'`. Thoát log bằng `Ctrl+]`.

Không nạp được: giữ nút **BOOT** trên mạch, cắm USB, thả nút, rồi chạy lại.

## Phần 3. Bật trong DeskBuddy

Build và mở DeskBuddy như thường (`scripts/build-app.sh`). Trên thanh menu, bấm biểu tượng
DeskBuddy và chọn **Đèn BusyLight (Bluetooth)**. Lần đầu macOS hỏi quyền **Bluetooth**: bấm
**Cho phép**. Dòng menu đó hiện trạng thái kết nối (đang tìm, đã nối…). Bỏ chọn để tắt.
Mặc định tính năng này tắt, nên máy không có đèn sẽ không bị hỏi quyền Bluetooth.

## Giao thức BLE

- Tên quảng bá: `BusyLight`
- Service `6F1C0001-3B0E-4D7A-9D2A-6B8E5C1A7F00`
- Characteristic `6F1C0002-…` (read, write, write without response)
  - byte 0: `0` rảnh, `1` bận, `2` chờ bạn, `3` tắt
  - byte 1 (tuỳ chọn): độ sáng 1–255 (DeskBuddy chỉ gửi byte 0)
- DeskBuddy ghi lại mỗi 10 giây. Mạch 45 giây không nghe gì thì về chế độ "chưa nối".
