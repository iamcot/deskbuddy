# Teams AX Reader — Plan

## Nguồn dữ liệu (từ ax-dump thực tế)

### Chat list
- **Nằm ở**: `AXApplication[0] → AXWindow[0] → ... → AXOutline[2]`
  - Full path: `AXWindow[0] → AXGroup[0] → AXGroup[1] → AXGroup[0] → AXGroup[0] → AXScrollArea[0] → AXWebArea[0] → AXGroup[0] → AXGroup[0] → AXGroup[0] → AXGroup[3] → AXGroup[0] → AXGroup[0] → AXGroup[3] → AXOutline[2]`
- **Mỗi chat**: `AXRow [AXOutlineRow]` con của `AXOutline[2]`, lấy từ `desc` attr
- **Format desc**: `"{type} {title} {flags?} {time}"`
  - type: `Meeting chat` | `Chat` | `Group chat`
  - flags (optional, any order): `Muted`, `Has pinned messages`, `Unread message`, `Everyone at mention`
  - presence (1:1 Chat only): `Away` | `Available` | `Offline` | `In a meeting`
  - time: `HH:mm` (hôm nay) hoặc `dd/mm` (ngày khác)
- **Title text** (xác nhận): child `AXRow → AXGroup[0] → AXGroup[0] → AXStaticText val=...`

### Calendar events
- **Nằm ở**: `AXApplication[1]` (cửa sổ thứ 2 của Teams — calendar view)
- **Từ dump buổi sáng**: `AXButton desc="{title}, {startTime} to {endTime}, {dayOfWeek}, {month} {day}, {year}, {status}"`
  - Ví dụ: `"Team Bún - Backlog Refinement, 14:30 to 15:30, Monday, November 30, 2026, By La, Vy, Tentative, Exception to recurring event"`
  - Parse được: title, start, end, date, organizer, status (Tentative/Accepted)
- **Cần verify**: path chính xác trong AXApplication[1] — cần dump thêm khi calendar tab đang mở

---

## MCP Tools cần thêm

### `list_teams_chats`
Đọc chat list sidebar từ AX, trả về danh sách chat hiện tại.

**Input**: `{ filter?: "meeting_chat" | "chat" | "group_chat", limit?: number }`

**Output** mỗi item:
```json
{
  "type": "Meeting chat",
  "title": "Team Bún - Backlog Refinement",
  "last_message_time": "15:51",
  "flags": ["Muted"],
  "presence": null
}
```

**Parse logic** từ `AXRow.desc`:
1. Strip prefix: `Meeting chat` | `Chat` | `Group chat`
2. Strip known flags từ cuối/giữa
3. Strip time (regex `\d{2}:\d{2}` hoặc `\d{2}/\d{2}`)
4. Phần còn lại = title

### `list_teams_calendar`
Đọc calendar events từ AX (cần Teams đang mở ở Calendar tab).

**Input**: `{ date?: "YYYY-MM-DD" }` — mặc định hôm nay

**Output** mỗi event:
```json
{
  "title": "Team Bún - Backlog Refinement",
  "start": "14:30",
  "end": "15:30",
  "date": "2026-11-30",
  "organizer": "La, Vy",
  "status": "Tentative",
  "is_recurring": true
}
```

**Parse logic** từ `AXButton.desc`:
- Format: `"{title}, {start} to {end}, {dayOfWeek}, {month} {day}, {year}, By {organizer}, {status?}, {recurring?}"`
- Regex parse hoặc split by `, `

---

## Implementation

### Trong `DeskBuddyMCP/main.swift`
Thêm 2 functions + 2 tool defs.

Dùng lại AX helper đã có (strAttr, child navigation).

**Chat list path** (fixed, 14 steps từ appElement):
```
windows[0] → child[0] → child[1] → child[0] → child[0] →
scrollArea[0] → webArea[0] → child[0] → child[0] → child[0] →
child[3] → child[0] → child[0] → child[3] → outline[2]
```
Lấy tất cả `AXRow` children của outline[2] mà có `AXOutlineRow` subrole.

**Calendar path** (cần verify thêm — Teams phải đang ở Calendar tab):
- Từ `AXApplication` lấy tất cả windows, tìm window có title chứa "Calendar"
- Hoặc navigate `AXApplication[1]` tương tự như caption reader

### Note quan trọng
- Read-only hoàn toàn, không click/interact
- Không cache — mỗi lần gọi tool là fresh read
- Nếu Teams không chạy → error rõ ràng
- Calendar chỉ trả về được events đang visible trên màn hình
