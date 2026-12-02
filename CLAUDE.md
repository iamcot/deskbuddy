## Tài liệu thiết kế (đọc trước khi sửa phần liên quan)

Tất cả nằm trong `docs/`:

- `docs/DECISIONS.md`: **các quyết định kiến trúc và bài học đã rút ra. Luôn đọc trước khi sửa AX, IPC, phụ đề, sprite/badge/item.** Muốn làm khác thì hỏi người dùng trước.
- `docs/PLAN.md`: kế hoạch tổng thể (hooks, main session, Outlook, AI).
- `docs/SPRITES.md`: sprite sheet, animation, badge.
- `docs/OCTOPUS.md`: skin bạch tuộc, số session trên bảng tên, giấy trên xúc tu, prompt ChatGPT.
- `docs/ITEMS.md`: vẽ phụ kiện lên sprite.
- `docs/CALIBRATE.md`: công cụ kéo thả chỉnh slot/item trong Gallery.
- `docs/BEHAVIORS.md`: hành vi của pet.
- `docs/MEETINGS.md`: ghi phụ đề Teams, tóm tắt cuộc họp.

Quy tắc ngắn:
- Ngoài proxy AI công ty, không có kết nối mạng ra ngoài.
- Chỉ app DeskBuddy giữ quyền AX; MCP gọi app qua Unix socket `~/.deskbuddy/run/app.sock`, không dùng URL scheme để đọc dữ liệu.
- Không BFS toàn cây AX, không path theo index; dùng predicate + tìm có giới hạn + cache + locator trong json.
- Toạ độ sprite luôn 0–1 trong ô, đổi qua `MascotGeometry` duy nhất.
- Làm từng phase, xong thì dừng cho người dùng test.

Khi một quyết định thay đổi hoặc rút ra bài học mới, cập nhật `docs/DECISIONS.md`.
