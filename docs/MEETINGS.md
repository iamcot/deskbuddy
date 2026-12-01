# MEETINGS: Ghi phụ đề Teams và tóm tắt cuộc họp

> Tài liệu cho Claude Code (CLI). Làm theo thứ tự phase A → F, xong mỗi phase thì dừng cho người dùng test.
> Họp chủ yếu bằng **tiếng Anh**. Chỉ cần hỗ trợ tiếng Anh; tiếng Việt không bắt buộc.

## 0. Nguyên tắc

- **Chỉ lưu chữ, không bao giờ thu âm thanh.**
- Mọi dữ liệu nằm trên máy, trong **SQLite có sẵn của app** (xem mục B.5). Ra ngoài chỉ qua main session (proxy công ty), như các tính năng khác.
- **Luôn có dấu hiệu đang ghi**: pet đeo tai nghe + chấm "CC" trên pet và trên menu bar. Bấm vào là dừng ngay.
- **Không tự động ghi** nếu người dùng chưa bật trong Settings. Mặc định: hỏi trước mỗi cuộc họp (bubble *"Ghi phụ đề cuộc họp này không?"* + nút Ghi / Bỏ qua).
- Settings có mục **giữ transcript bao lâu** (mặc định 30 ngày), quá hạn thì tự xoá. Có nút xoá từng cuộc họp.
- Chỉ đọc Teams, không click hay gõ gì vào Teams.

## Phase A — Công cụ dò cây Accessibility (làm trước, không đoán)

Mục tiêu: tìm chính xác phần tử chứa phụ đề trong cây AX của Teams, **bằng dữ liệu thật**, trước khi viết code đọc phụ đề.

### A.1 Lệnh `ax-dump`
Thêm lệnh debug (CLI đi kèm app hoặc menu Debug):
```
deskbuddy ax-dump --bundle com.microsoft.teams2 --depth 60 --out ~/Desktop/teams_ax.txt
deskbuddy ax-dump --bundle com.microsoft.teams2 --find "some words currently in the captions"
```
- In mỗi phần tử một dòng, thụt lề theo độ sâu: `role`, `subrole`, `identifier` (`AXIdentifier`), `description`, `title`, `value` (cắt 120 ký tự), `frame`.
- `--find`: in **đường đi đầy đủ** từ gốc tới mọi phần tử có `value`/`title`/`description` chứa chuỗi đó. Đây là cách nhanh nhất để biết phụ đề nằm ở đâu.
- Trước khi dump, set `AXManualAccessibility = true` **và** `AXEnhancedUserInterface = true` trên app element (bỏ qua lỗi nếu Teams không hỗ trợ), rồi chờ 1 giây. Nếu không có bước này, phần nội dung web có thể trả về rỗng.
- Gọi `AXUIElementSetMessagingTimeout(appElement, 0.5)` để Teams treo cũng không làm treo app.
- Bundle id: kiểm tra bằng `osascript -e 'id of app "Microsoft Teams"'` (New Teams thường là `com.microsoft.teams2`).

### A.2 Người dùng chạy thử
Hướng dẫn người dùng: vào một cuộc họp, bật live captions (… → Language and speech → Turn on live captions), chạy `--find` với vài từ đang hiện trên phụ đề, gửi kết quả cho Claude Code.

### A.3 Cấu hình locator (không hardcode trong code)
Dựa trên kết quả dump, viết file `Resources/Meetings/teams_captions.json`:
```json
{
  "bundleId": "com.microsoft.teams2",
  "container": { "role": "AXGroup", "match": { "description": { "contains": "Captions" } } },
  "row":       { "role": "AXGroup" },
  "speaker":   { "path": [0], "attr": "AXValue" },
  "text":      { "path": [1], "attr": "AXValue" }
}
```
(Các giá trị trên chỉ là ví dụ: thay bằng giá trị thật từ dump.) Teams cập nhật làm đổi cấu trúc thì chỉ cần sửa json, không sửa code. Locator hỗ trợ match theo `role`, `subrole`, `identifier`, `description`, `title`, với `equals` / `contains` / `regex`.

### Tiêu chí xong Phase A
- [x] Tìm được khung phụ đề trong cuộc họp thật (2026-12-01: target `captionContainer`, 9–13 ms). Không dùng path; dò bằng `teams_find` / `teams_snapshot`.
- [x] Locator nằm trong `teams_locators.json` (đã bỏ `teams_captions.json`), ghi đè được ở `~/.deskbuddy/locators/`.

## Phase B — Đọc phụ đề qua Accessibility

### B.1 Phát hiện cuộc họp
- Teams đang chạy + có cửa sổ cuộc họp (dò theo locator `meetingWindow` trong json, hoặc tiêu đề cửa sổ) + **tìm thấy container phụ đề** → coi là "đang có phụ đề".
- Có cuộc họp nhưng không thấy phụ đề → bubble nhẹ một lần: *"Bật live captions trong Teams để mình ghi lại nhé"*.
- Tên cuộc họp: ưu tiên sự kiện lịch đang diễn ra (từ Phase 2 trong PLAN.md, khớp theo thời gian), không có thì lấy tiêu đề cửa sổ Teams.

### B.2 Lấy snapshot
- Chạy trên **background queue riêng**, không bao giờ trên main thread.
- Cache phần tử container. Gặp lỗi `kAXErrorInvalidUIElement` → tìm lại container theo locator.
- Đăng ký `AXObserver` với `kAXValueChangedNotification`, `kAXCreatedNotification`, `kAXUIElementDestroyedNotification` trên container. Có thông báo thì lấy snapshot ngay.
- **Đồng thời** vẫn poll mỗi 500ms (đề phòng thông báo bị sót, rất hay gặp với nội dung web).
- Snapshot = danh sách các dòng đang hiện, theo thứ tự trên màn hình: `[(speaker, text)]`. Dòng không có tên người nói thì kế thừa tên của dòng ngay trên.

### B.3 Lọc trùng và chốt câu (phần quan trọng nhất)
Phụ đề hiện chữ dần dần, Teams hay **sửa lại** chữ vừa hiện, và dòng cũ trôi lên rồi biến mất. Thuật toán:

1. Giữ danh sách **entry đang mở**: `{id, speaker, text, firstSeen, lastChanged}`.
2. Với mỗi dòng trong snapshot, tìm entry đang mở **cùng speaker** khớp nhất:
   - khớp nếu text mới bắt đầu bằng text cũ (bỏ qua 3 từ cuối của text cũ, vì Teams hay sửa từ cuối), **hoặc**
   - độ giống nhau của phần chung ≥ 0.6 (Levenshtein theo từ).
   - Khớp → cập nhật `text`; nếu text đổi thì cập nhật `lastChanged`.
   - Không khớp → tạo entry mới.
3. **Chốt** entry (ghi vào transcript, từ đó không sửa nữa) khi:
   - text không đổi trong **2.5 giây**, **hoặc**
   - dòng đó biến mất khỏi snapshot, **hoặc**
   - cùng speaker đã có một entry mới hơn bắt đầu.
4. Chống trùng lần cuối: trước khi chốt, so với 5 entry đã chốt gần nhất. Cùng speaker và text này nằm trọn trong text cũ (hoặc ngược lại) → gộp, giữ bản dài hơn.
5. Entry quá dài (> 400 ký tự, khi một người nói liền rất lâu): cắt tại dấu chấm câu gần nhất và chốt phần trước.

### B.4 Chế độ ghi và phát lại (để test)
- Debug option **Record snapshots**: ghi mọi snapshot kèm timestamp vào `snapshots.jsonl`.
- Unit test: phát lại file snapshot đã ghi qua thuật toán B.3 → transcript ra phải **không trùng câu, không mất câu**. Tạo thêm vài fixture giả lập: chữ hiện dần, sửa từ cuối, hai người nói xen kẽ, một người nói liền 2 phút.

### B.5 Lưu trữ trong SQLite có sẵn
App **đã có** một database SQLite dùng để lưu ghi chú. Dùng chính database đó, không tạo database mới.

**Bước 1: đọc trước, chưa sửa gì.** Tìm file database và code truy cập nó. In ra schema hiện tại (`.schema`), cách app đang chạy migration (nếu có), thư viện đang dùng (GRDB, SQLite.swift, C API...). Tóm tắt cho người dùng trước khi viết migration.

**Bước 2: thêm bảng bằng migration mới** (theo đúng cơ chế migration app đang dùng; chưa có thì thêm bảng `schema_version` đơn giản). Không sửa hay xoá bảng ghi chú hiện có, ngoài việc thêm cột nếu thật sự cần.

```sql
CREATE TABLE meetings (
  id                INTEGER PRIMARY KEY,
  title             TEXT NOT NULL,
  started_at        TEXT NOT NULL,            -- ISO 8601
  ended_at          TEXT,
  status            TEXT NOT NULL,            -- recording | ended | summarized | failed
  source            TEXT NOT NULL,            -- ax | ocr
  calendar_event_id TEXT,
  summary_lang      TEXT DEFAULT 'en',
  summary_note_id   INTEGER REFERENCES <bảng ghi chú hiện có>(id) ON DELETE SET NULL,
  created_at        TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE meeting_lines (
  id          INTEGER PRIMARY KEY,
  meeting_id  INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  start_ts    TEXT NOT NULL,
  end_ts      TEXT NOT NULL,
  speaker     TEXT,
  text        TEXT NOT NULL
);
CREATE INDEX idx_meeting_lines_meeting ON meeting_lines(meeting_id, start_ts);

-- tìm kiếm full-text cho Phase E
CREATE VIRTUAL TABLE meeting_lines_fts USING fts5(
  text, speaker, content='meeting_lines', content_rowid='id'
);
-- + trigger AFTER INSERT / DELETE / UPDATE để đồng bộ FTS (theo mẫu external-content của FTS5)

CREATE TABLE meeting_actions (
  id          INTEGER PRIMARY KEY,
  meeting_id  INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  owner       TEXT,
  task        TEXT NOT NULL,
  due_text    TEXT,                           -- giữ nguyên câu chữ, ví dụ "by Friday"
  is_mine     INTEGER NOT NULL DEFAULT 0,
  status      TEXT NOT NULL DEFAULT 'open'    -- open | done | dismissed
);
```

Quy tắc:
- **Bản tóm tắt là một ghi chú bình thường** trong bảng ghi chú hiện có (nội dung markdown), có liên kết ngược bằng `meetings.summary_note_id`. Nhờ vậy tóm tắt hiện luôn trong phần ghi chú của app, người dùng sửa được như mọi ghi chú khác. Nếu bảng ghi chú có tag/loại thì gắn tag `meeting`.
- Bật **WAL mode** (`PRAGMA journal_mode=WAL`) để app ghi transcript trong khi MCP server (Phase E) đọc cùng lúc mà không bị khoá.
- `PRAGMA foreign_keys=ON` trên mọi kết nối (để `ON DELETE CASCADE` có tác dụng).
- **Ghi từng dòng ngay khi chốt** (B.3), mỗi dòng một transaction ngắn, để app crash cũng không mất phần đã ghi. Khi mở lại app, cuộc họp còn `status = recording` mà không còn đang ghi → chuyển sang `ended`.
- Xoá theo thời hạn (Settings): xoá trong `meetings`, các bảng con tự xoá theo; **ghi chú tóm tắt giữ lại** (chỉ mất liên kết), trừ khi người dùng chọn xoá cả tóm tắt.
- File `snapshots.jsonl` của chế độ debug (B.4) vẫn để ngoài database, trong `~/.deskbuddy/debug/`.

### B.6 Kết thúc
Container phụ đề biến mất > 60 giây, hoặc cửa sổ cuộc họp đóng → chốt hết entry đang mở, cập nhật `meetings.ended_at` và `status = ended`, chuyển sang Phase D.

### Tiêu chí xong Phase B
- [ ] Họp thật 15 phút: transcript đúng thứ tự, đúng người nói, không trùng câu.
- [ ] Tắt/bật lại phụ đề giữa chừng: ghi tiếp vào cùng cuộc họp.
- [ ] App không giật, CPU < 5% khi đang ghi.

## Phase C — Phương án dự phòng: OCR

Dùng khi Phase A không tìm thấy chữ trong cây AX (cây rỗng), hoặc sau này Teams đổi giao diện làm AX hỏng. Chọn nguồn trong Settings: `Auto` (AX trước, không được thì OCR) / `AX` / `OCR`.

- Chụp **đúng vùng phụ đề** của cửa sổ cuộc họp bằng ScreenCaptureKit, 2 lần/giây. Vùng lấy từ `frame` của container (nếu AX còn trả về frame) hoặc để người dùng **kéo chọn vùng một lần** (lưu lại theo kích thước cửa sổ, dạng tỷ lệ).
- Ảnh không đổi so với lần trước (so hash) → bỏ qua.
- `VNRecognizeTextRequest`: `recognitionLevel = .accurate`, `recognitionLanguages = ["en-US"]`, `usesLanguageCorrection = true`. Chạy hoàn toàn trên máy.
- Tách tên người nói: theo bố cục phụ đề Teams (tên nằm trên dòng chữ, font nhỏ hơn): dùng chiều cao của từng dòng text Vision trả về và vị trí x. Ghi heuristic này vào json cấu hình để chỉnh được.
- Kết quả đưa vào **đúng thuật toán B.3** như nguồn AX. Ghi `source = 'ocr'` trong bảng `meetings`.

## Phase D — Tóm tắt bằng main session

- Họp xong, app gửi cho **main session** (PLAN.md Phase 1.5) prompt *"Summarize meeting #<id>"*. Main session đọc transcript qua tool MCP `get_transcript(meeting_id)` (mục Phase E), không dán cả transcript vào prompt.
- Transcript dài (> khoảng 40 phút): main session gọi `get_transcript` theo từng đoạn 15 phút (`from`, `to`), tóm tắt từng đoạn rồi gộp lại.
- Ngôn ngữ của bản tóm tắt: setting, mặc định **English** (giống ngôn ngữ cuộc họp), có lựa chọn Tiếng Việt.
- Main session lưu kết quả bằng tool `save_meeting_summary(meeting_id, markdown, actions[])`: app tạo ghi chú (bảng ghi chú hiện có), gán `summary_note_id`, ghi `meeting_actions`, chuyển `status = summarized`. Mẫu markdown:
  ```markdown
  # Sprint Review — 2026-12-01 14:00 (45 min)
  Attendees (from captions): Alex Chen, Minh Tran, ...

  ## TL;DR
  3–5 bullet points.

  ## Decisions
  - ...

  ## Action items
  - [ ] Owner — task — due date (if mentioned)

  ## Open questions
  - ...

  ## Discussion notes
  - [14:05] topic — short note
  ```
- Prompt phải dặn: **chỉ ghi những gì có trong transcript**, không bịa. Chỗ phụ đề nghe sai hoặc không rõ thì đánh dấu `(unclear)`.
- Pet chạy `fetch` và mang về **tờ giấy** (BEHAVIORS.md mục 4). Click vào thì mở ghi chú tóm tắt trong panel.
- Action item có `is_mine = 1` (owner khớp với tên người dùng trong Teams, cấu hình trong Settings) → đẩy vào tab "Việc cần làm".

## Phase E — Hỏi lại về cuộc họp cũ

Thêm vào MCP server của main session (PLAN.md Phase 1.5) các tool đọc SQLite (mở kết nối **read-only**, trừ `save_meeting_summary`):

| Tool | Việc làm |
|---|---|
| `list_meetings(since?, limit?)` | id, tên, giờ, thời lượng, status, có tóm tắt chưa |
| `get_transcript(meeting_id, from?, to?)` | transcript dạng markdown, gộp các câu liền nhau của cùng một người, có timestamp |
| `search_meetings(query, since?)` | tìm bằng FTS5 trên `meeting_lines_fts` + tên cuộc họp + nội dung ghi chú tóm tắt; trả về cuộc họp + đoạn trích có timestamp (dùng `snippet()` của FTS5) |
| `get_meeting_actions(meeting_id? , mine_only?)` | action item |
| `save_meeting_summary(meeting_id, markdown, actions[])` | như Phase D |

Thêm vào `CLAUDE.md` của main session một đoạn ngắn giải thích các tool này và khi nào dùng.
- Ví dụ người dùng hỏi: *"Hôm qua họp sprint, Alex chốt deadline nào?"*, *"Tuần này có ai giao việc cho tôi trong các cuộc họp không?"*.
- (Tuỳ chọn) **Catch me up** trong lúc đang họp: nút trên pet, tóm tắt 10 phút gần nhất (dùng phần transcript đã chốt).

## Phase F — Shortcut trên giao diện chat

### F.1 Thanh cuộc họp (meeting bar)
Khi đang có cuộc họp (đang ghi hoặc vừa họp xong trong 2 giờ gần nhất), hiện một **thanh mỏng ngay trên ô nhập** của chat, cao khoảng 28pt, cùng phong cách kính trắng:
- Đang ghi: `● CC  Sprint Review · 12:34` (đồng hồ chạy) + nút **Catch me up**, **Pause**, **Stop**.
- Đang hỏi trước khi ghi: `Sprint Review đang diễn ra` + nút **Ghi phụ đề**, **Bỏ qua**.
- Vừa họp xong: `Sprint Review · 45 min` + nút **Summary** (mở ghi chú tóm tắt, hoặc chạy tóm tắt nếu chưa có), **Transcript**, **Action items**.

### F.2 Slash command trong ô nhập
Gõ `/` hiện menu gợi ý (lọc theo chữ gõ tiếp, chọn bằng ↑↓ và Enter):

| Lệnh | Việc làm |
|---|---|
| `/rec` | bắt đầu ghi phụ đề cuộc họp hiện tại |
| `/stop` | dừng ghi |
| `/catchup [phút]` | tóm tắt N phút gần nhất (mặc định 10) |
| `/summary [cuộc họp]` | tóm tắt cuộc họp vừa xong, hoặc cuộc họp được chọn |
| `/meetings` | danh sách cuộc họp gần đây, chọn để xem tóm tắt / transcript |
| `/actions` | action item của tôi từ các cuộc họp chưa xong |

Lệnh gõ sai hoặc thiếu tham số → hiện gợi ý ngay trong menu, không gửi cho main session.
Lệnh nào cần AI (`/catchup`, `/summary`) thì gửi cho main session một prompt dựng sẵn; lệnh chỉ thao tác app (`/rec`, `/stop`, `/meetings`, `/actions`) thì app tự làm, không gọi AI.

### F.3 Phím tắt
- `⌘⇧R`: bắt đầu / dừng ghi (hoạt động cả khi panel chat đang đóng: đăng ký global hotkey, ví dụ bằng `NSEvent.addGlobalMonitorForEvents` hoặc `RegisterEventHotKey`).
- `⌘⇧K`: catch me up.
- Có thể đổi phím tắt trong Settings, kiểm tra trùng với phím tắt của Teams trước khi lưu.

### F.4 Hiển thị trong chat
- Kết quả `/catchup` và `/summary` hiện như một câu trả lời bình thường của Bit (chữ thường, không bong bóng), có link **Open note** mở ghi chú tóm tắt.
- `/meetings` và `/actions` hiện thành một **card danh sách** (dạng card như bảng dispatch trong mockup), click từng dòng để mở.

## Settings (tab Meetings)

- Ghi phụ đề: Tắt / Hỏi mỗi lần (mặc định) / Tự động.
- Nguồn: Auto / AX / OCR.
- Ngôn ngữ tóm tắt: English / Tiếng Việt.
- Tên của tôi trong Teams (để lọc action item).
- Giữ transcript: 7 / 30 / 90 ngày / mãi mãi.
- Nút **Export** một cuộc họp ra file `.md` (tóm tắt + transcript) để gửi cho người khác, nút xoá tất cả cuộc họp.

## Tiêu chí xong toàn bộ

- [ ] Họp thật 30 phút bằng AX: transcript sạch, tóm tắt đúng nội dung, action item đúng người.
- [ ] Ép dùng OCR cho cùng loại cuộc họp: transcript vẫn dùng được.
- [ ] Dừng ghi giữa chừng bằng cách bấm vào pet: dừng ngay, phần đã ghi vẫn được giữ.
- [ ] Hỏi lại nội dung cuộc họp cũ trong chat: trả lời đúng, có kèm timestamp.
