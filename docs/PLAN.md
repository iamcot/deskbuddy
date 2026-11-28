# PLAN: Desk Buddy — Trợ lý AI điều phối công việc trên desktop (macOS, Swift)

> Tài liệu này dành cho Claude Code (CLI). Hãy đọc hết, rồi làm **lần lượt từng phase**. Hết mỗi phase thì dừng lại cho người dùng test trước khi làm tiếp.

> **Cập nhật 2026-11-27 — sau khi đọc code app sẵn có + kiểm tra dữ liệu Claude Code thật trên máy (bản 2.1.332):**
> Claude Code hiện đại đã tự lo sẵn nhiều thứ plan gốc giả định phải tự dựng. Các quyết định đã chốt với người dùng:
> 1. **App riêng**, dùng lại nguyên khối `StatusMonitor.swift` + `TokenReporter.swift` từ project tham khảo `ClaudeStatus` (`~/projects/personal/xcode-projects/ClaudeStatus`). App đó giữ nguyên, chạy độc lập.
> 2. **Nguồn trạng thái session = `~/.claude/sessions/*.json`** (mỗi file 1 session: `pid`, `sessionId`, `cwd`, `status` busy/idle, `name`, `startedAt`, `updatedAt`, `messagingSocketPath`, `peerFeatures`...). Đây là cơ chế có sẵn của Claude Code — **không cần dựng hệ thống 5-hook ghi vào `~/.deskbuddy/events/`** như plan gốc mô tả ở mục 3.1.
> 3. **Phase 1.5 nhắn tin qua peer socket** (`messagingSocketPath` + `peerFeatures: notify_idle`) của chính Claude Code, **không dùng tmux/iTerm2 send-keys**. Giao thức socket chưa có tài liệu công khai → sẽ dò khi tới Phase 1.5; Phase 1 không đụng tới.
> 4. **Hook là nguồn BỔ SUNG, không phải nguồn chính của "waiting".** _(Cập nhật 2026-11-28 sau khi quan sát payload thật, Claude Code 2.1.332.)_ Hoá ra `sessions/*.json` CÓ phân biệt chờ user: ngoài `busy`/`idle` còn có `status: "waiting"` + `waitingFor` (vd `"input needed"`), và `"shell"` (user chạy lệnh `!`). Nên trạng thái waiting lấy thẳng từ `status` — tự clear khi Claude đổi status, không treo. Hook (`PermissionRequest` + `Notification` matcher `idle_prompt|agent_needs_input`) chỉ còn 2 vai trò hẹp: (a) phân biệt LÝ DO chờ (permission vs input) để hiện đúng bong bóng; (b) bắt tín hiệu chờ-input SỚM hơn khi `status` chưa kịp chuyển (payload `idle_prompt` bắn lúc status vẫn idle/busy). `busy` luôn thắng cờ hook → không bao giờ treo.
>
> Các mô tả bên dưới về hook đầy đủ và tmux giữ lại để tham khảo, nhưng **ưu tiên theo 4 điểm trên**.

## 0. Bối cảnh & mục tiêu

- Máy: **macOS**, máy công ty. Người dùng có quyền admin.
- Người dùng **đã có sẵn một app Swift** thu thập các phiên Claude Code trên máy (trạng thái, token, chi phí). **Bước đầu tiên: hỏi người dùng đường dẫn tới project đó, đọc kỹ code, rồi quyết định** nên tích hợp Desk Buddy vào app đó (module hoặc target mới) hay làm app riêng dùng lại code. Ưu tiên tái sử dụng: không viết lại thứ app đã làm được.

App chạy nền, hiện ra như **một nhân vật nhỏ trên màn hình**, có các việc:
1. **Điều phối nhiều phiên Claude Code** chạy ở các repo khác nhau: phiên nào đang chạy, đang chờ người dùng, xong hay lỗi.
2. **Đọc Outlook** (email + calendar) bằng chụp cửa sổ + AI vision, không cần Microsoft Graph API.
3. **Dùng AI** (qua proxy Claude của công ty) để tóm tắt, rút ra việc cần làm, soạn brief.

Nguyên tắc:
- **Đơn giản**: thuần Swift + SwiftUI/AppKit. Không server, không mở cổng mạng, hạn chế tối đa dependency.
- **Local-first**: dữ liệu nằm trên máy. Ra ngoài mạng **chỉ** qua proxy AI công ty.
- **Ít làm phiền**: nhân vật chỉ lên tiếng khi thật sự quan trọng.
- **Chỉ đọc**: không tự gửi email, không tự sửa lịch.

## 1. Tech stack

| Thành phần | Lựa chọn |
|---|---|
| Ngôn ngữ / UI | Swift, SwiftUI (host trong `NSPanel` cho cửa sổ nhân vật) |
| Nhận event Claude Code | Claude Code hooks → ghi file JSON vào thư mục → app theo dõi thư mục (`DispatchSource` / FSEvents) |
| Lưu trữ | Dùng lại cách app hiện tại đang lưu. Nếu chưa có: SwiftData hoặc SQLite (C API sẵn có) |
| Chụp cửa sổ | ScreenCaptureKit (`SCScreenshotManager` + `SCContentFilter(desktopIndependentWindow:)`) |
| Đọc text UI | Accessibility API (`AXUIElement`) |
| AI | Một phiên `claude` headless (stream-json) làm bộ não, dùng cấu hình Claude CLI sẵn có (đã qua **proxy công ty**) + MCP server nhỏ cho các tool điều phối |
| Thông báo hệ thống (phụ) | `UserNotifications` |

## 2. Kiến trúc

```
Claude Code sessions (nhiều repo)
   │
   ├─ ~/.claude/sessions/<pid>.json   (có sẵn: status busy/idle, cwd, name, token key, messagingSocketPath)
   │     └─ Desk Buddy watch thư mục này (DispatchSource + poll), lọc pid còn sống
   │
   └─ hook Notification  →  ghi 1 file JSON vào ~/.deskbuddy/events/   (chỉ để bắt "chờ duyệt quyền")
         └─ Desk Buddy watch thư mục này, đọc xong xoá file
   ▼
Desk Buddy.app (Swift)
   ├─ SessionStore      (gộp sessions/*.json + event hook quyền)
   ├─ OutlookReader     (ScreenCaptureKit / AX → AI → JSON)        [Phase 2]
   ├─ Scheduler         (nhắc họp, brief sáng, follow-up)          [Phase 3]
   ├─ AIClient          (main session headless, proxy công ty)     [Phase 1.5+]
   └─ UI: MascotPanel + Bubble + Panel chi tiết + menu bar item
```

Lý do mỗi event hook ghi thành **một file riêng** (không ghi chung một file `.jsonl`): nhiều phiên Claude có thể bắn hook cùng lúc, ghi chung một file dễ bị lẫn dòng. Một file / event thì không bao giờ xung đột.

> Lưu ý: trạng thái session chính lấy từ `~/.claude/sessions/*.json`, KHÔNG qua hook. Hook chỉ còn một nhiệm vụ hẹp là bắt sự kiện `Notification` (chờ duyệt quyền).

## 3. Phase 1 — Nhân vật + điều phối Claude Code sessions (MVP)

### 3.1 Hook (chỉ `Notification`)

> **Thu hẹp so với plan gốc:** trạng thái session đã lấy từ `~/.claude/sessions/*.json`, nên KHÔNG cài 5 hook. Chỉ cài **một** hook `Notification` để biết phiên nào đang chờ duyệt quyền (sessions.json không phân biệt được). Nếu sau này thấy cần mốc "vừa xong" chính xác hơn `busy→idle`, có thể thêm `Stop`.

Claude Code hỗ trợ hooks, cấu hình trong `~/.claude/settings.json`. Hook nhận JSON qua **stdin** (có `session_id`, `cwd`, `hook_event_name`, `transcript_path`, với `Notification` thì có thêm `message`). **Kiểm tra lại schema hooks trên tài liệu chính thức (https://docs.claude.com) trước khi viết**, vì format có thể đã đổi.

- `deskbuddy-hook`: một shell script nhỏ (hoặc Swift CLI nhỏ đi kèm app):
  ```sh
  #!/bin/sh
  dir="$HOME/.deskbuddy/events"
  mkdir -p "$dir"
  tmp="$dir/.$$.tmp"
  # bọc payload kèm thông tin terminal để Phase 1.5 biết gửi message vào đâu
  { printf '{"tmuxPane":"%s","itermSession":"%s","termProgram":"%s","payload":' \
      "$TMUX_PANE" "$ITERM_SESSION_ID" "$TERM_PROGRAM"
    cat
    printf '}'
  } > "$tmp" && mv "$tmp" "$dir/$(date +%s)-$$.json"
  exit 0
  ```
  (ghi vào file tạm rồi `mv` để app không đọc phải file đang ghi dở; macOS `date` không có `%N`, nên hãy dùng cách khác để lấy timestamp ms, ví dụ `perl -MTime::HiRes=time -e 'printf "%d", time*1000'` hoặc Swift CLI.)
- Script **luôn exit 0, chạy dưới 50ms**, kể cả khi app không chạy (không bao giờ làm chậm hay làm hỏng Claude Code).
- Trong app có nút **Install hook / Uninstall hook**: merge (không ghi đè) đoạn sau vào `~/.claude/settings.json`, **backup trước khi sửa**, chạy hai lần không bị nhân đôi:
  ```json
  {
    "hooks": {
      "Notification": [{ "hooks": [{ "type": "command", "command": "<path>/deskbuddy-hook" }] }]
    }
  }
  ```
- `sessions/*.json` cho token, chi phí, cwd, busy/idle; hook `Notification` cho tín hiệu "chờ duyệt quyền".

### 3.2 Session state machine

Nguồn chính là `~/.claude/sessions/<pid>.json` (field `status`), gộp thêm hook để biết lý do/bắt sớm.

| Tín hiệu | State hiển thị |
|---|---|
| Không có file / pid chết | (ẩn session) |
| `status: "idle"` | `idle` |
| `status: "busy"` | `working` (busy LUÔN thắng cờ hook) |
| `status: "waiting"` (hoặc hook báo chờ, khi status≠busy) | `waitingForUser` — lý do từ hook (`PermissionRequest`→"needs your permission", `idle_prompt`→"waiting for your input") hoặc suy từ `waitingFor`. Tự hết khi status rời waiting/đổi sang busy. |
| `busy` liên tục > 30 phút không đổi `updatedAt` | `stale` |

- Đã BỎ TTL 5 phút đoán mò (bug cũ): waiting giờ tự clear theo `status`, không treo.

- "done" của plan gốc nay map vào `idle` (session xong một lượt sẽ trở lại idle). Nếu cần phân biệt "vừa xong" để chúc mừng, dùng chuyển `busy → idle` làm mốc.
- Desk Buddy **tự loại chính mình** (và process `claude -p` main session của nó) khỏi danh sách bằng `sessionId` / `pid`.
- Tên hiển thị: ưu tiên field `name` trong sessions.json (Claude Code tự đặt, ví dụ `cotlet-32`); fallback tên git root của `cwd`.

### 3.3 Cửa sổ nhân vật
- `NSPanel` với: `styleMask: [.borderless, .nonactivatingPanel]`, `level = .floating`, `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`. Nội dung là SwiftUI view (`NSHostingView`).
- Kích thước khoảng 140×140, kéo thả được (`isMovableByWindowBackground = true`), nhớ vị trí.
- Không cướp focus của app đang dùng (nonactivating).
- Trạng thái animation: `idle`, `working`, `attention`, `happy`, `error`. MVP dùng hình vẽ đơn giản bằng SwiftUI (khối tròn có mắt, đổi màu và nhún nhảy theo trạng thái). Người dùng sẽ thay art sau.
- Speech bubble tự ẩn sau 6 giây, hover vào thì giữ lại.
- Click nhân vật → mở/đóng panel chi tiết (popover hoặc cửa sổ nhỏ cạnh nhân vật).
- Menu bar item: Show/Hide nhân vật, Do Not Disturb, Settings, Quit.

### 3.4 Hành vi
- Session chuyển sang `waitingForUser` → `attention` + bubble: *"repo-b đang chờ bạn duyệt"*.
- Session `done` → `happy` + bubble *"repo-a xong rồi (12 phút)"*.
- Nhiều thông báo dồn lại → gom thành một bubble: *"2 phiên đang chờ, 1 phiên xong"*.
- Bật Do Not Disturb → chỉ đổi animation, không hiện bubble.

### 3.5 Panel (tối giản)
Người dùng **không cần xem nội dung session** trong app, vì họ tự chuyển qua lại giữa các terminal. Panel chỉ cần một danh sách gọn: repo, branch, state, message cuối. Danh sách này để người dùng (và AI điều phối ở Phase 1.5) biết đang có những session nào. Không làm phần xem diff hay xem transcript.

### 3.6 Tiêu chí xong Phase 1
- [ ] Mở 3 phiên Claude Code ở 3 repo → panel hiện đủ, state đúng realtime.
- [ ] Phiên hỏi quyền → nhân vật báo trong vòng 2 giây.
- [ ] Tắt app → Claude Code vẫn chạy bình thường, không lỗi, không chậm.
- [ ] Install hooks hai lần không bị nhân đôi; uninstall trả về như cũ.

## 3.7 Phase 1.5 — Điều phối: gửi message vào session và nhận câu trả lời

Mục tiêu: người dùng chat với nhân vật, ví dụ *"Bảo web-app chạy lại test rồi báo kết quả"*. Nhân vật **gửi message vào đúng phiên Claude Code đang mở** của repo đó, chờ phiên trả lời xong, rồi tóm tắt lại cho người dùng. Người dùng vẫn thấy toàn bộ cuộc trao đổi trong terminal của phiên đó như bình thường.

### Cách gửi message — qua CLI `claude` (cách chính)

> **Cập nhật 2026-11-28 (đã dò thực tế, Claude Code 2.1.332):** KHÔNG cần reverse-engineer framing byte của peer socket — CLI `claude` đã bọc sẵn mọi thứ. Giao tiếp phiên↔phiên đã chạy ngon qua tool `SendMessage` built-in (bộ não đang dùng) và bộ lệnh `claude` dưới đây. Hướng "dò protocol UDS" ở bản plan cũ bị bỏ (xâm lấn, thừa); tmux send-keys cũng bỏ.

Mỗi phiên vẫn lắng nghe trên UDS `messagingSocketPath` (`/tmp/cc-socks/<pid>.sock`), nhưng app/bộ não không nói trực tiếp với socket — dùng CLI:

| Việc | Lệnh |
|---|---|
| Liệt kê phiên + trạng thái (JSON) | `claude agents --json` → mảng `{pid, sessionId, id?, cwd, kind, name, status, state?}` |
| Tạo phiên nền chạy một việc | `claude --bg "<prompt>"` → in id ngắn (vd `dd052996`); id tự quản, `--session-id` bị bỏ qua |
| Xem / dừng / xoá phiên nền | `claude logs <id>` · `claude stop <id>` · `claude rm <id>` |
| Nhắn vào phiên đang mở | bộ não (một tiến trình `claude -p`) gọi tool `SendMessage` (đã chạy: gửi tới phiên theo tên, nhận reply, dùng `notify_when_idle`) |

- Phiên `--bg` vẫn có `messagingSocketPath` + `peerFeatures: notify_idle, reply_across_default_dirs, artifact_yield` → nhận được `SendMessage` như phiên interactive.
- Lưu ý trust: `claude --bg` trong thư mục chưa "trusted" sẽ từ chối ("Workspace not trusted"); chạy cần ở dir đã tin.

### Cách nhận câu trả lời
- Qua `SendMessage` + `notify_when_idle` (reply tự về khung chat của bộ não) — đã hoạt động.
- Hoặc watch `status` trong `sessions/<pid>.json` / `claude agents --json` (`status: busy→idle`, hoặc `state: done` cho phiên bg).
- Đọc `transcript_path` (JSONL) của đúng `session_id`, lấy **message assistant cuối** sau thời điểm gửi (TranscriptLoader đã có sẵn).
- Nếu trong lúc chờ phiên chuyển `waiting` (hỏi quyền / chờ input) → báo người dùng, **không tự duyệt**.

### Quy tắc an toàn (bắt buộc)
- **Chỉ gửi khi session ở state `idle` hoặc `done`.** Không bao giờ gửi khi đang `working` hoặc `waitingForUser`, vì phím gõ vào có thể vô tình trả lời một prompt xin quyền.
- Mặc định **hiện message sắp gửi và tên repo đích, người dùng bấm Gửi** mới gửi. Có setting để bỏ bước xác nhận này.
- Ghi log mọi message đã gửi (thời gian, repo, nội dung).

### Bộ não của nhân vật = một phiên Claude Code thực thụ
Nhân vật **không phải** chatbot nhỏ chỉ biết điều phối. Nó là **một phiên Claude Code đầy đủ** (gọi là *main session*), làm được mọi việc như Claude CLI bình thường (đọc/ghi file, chạy lệnh, tra cứu, viết code...), và có **thêm** các tool để quản lý các session khác.

- App Swift chạy main session ở chế độ headless:
  `claude -p --input-format stream-json --output-format stream-json --verbose`
  trong thư mục làm việc riêng `~/.deskbuddy/workspace/` (có `CLAUDE.md` riêng mô tả vai trò trợ lý). Giữ process sống để chat nhiều lượt, lưu `session_id` để `--resume` khi mở lại app. Kiểm tra lại các flag này bằng `claude --help` và tài liệu chính thức.
- **Dùng luôn cấu hình Claude CLI hiện có của người dùng** (đã trỏ qua proxy công ty). Không cần AIClient riêng, không cần lưu key riêng.
- Các tool điều phối được cung cấp qua **một MCP server nhỏ** (stdio) đi kèm app, đăng ký cho main session bằng `--mcp-config`. MCP server đọc dữ liệu từ app (qua file trong `~/.deskbuddy/`):
  - `list_sessions()` → repo, branch, state
  - `send_to_session(repo, message)` → gửi theo quy tắc an toàn ở trên, chờ và trả về câu trả lời của session
  - `get_last_reply(repo)`
  - `session_report(since)` → tổng hợp hoạt động các session (dùng cho báo cáo cuối ngày)
  - (Phase 2) `today_calendar()`, `recent_emails()`, `email_body(id)`
- Main session tự quyết định khi nào gọi tool nào. Ví dụ *"hỏi cả api-server và web-app đang dùng version nào của lib X rồi so sánh"* → gọi `send_to_session` cho hai repo, chờ đủ, rồi tổng hợp.
- Main session **tự loại mình ra** khỏi `list_sessions` (lọc theo `session_id`).
- Quyền: dùng `--permission-mode` / `--allowedTools` cho main session. Khi nó cần xin quyền, hiện thẻ Allow/Deny ngay trong khung chat của nhân vật (dùng `--permission-prompt-tool` trỏ vào một tool của MCP server ở trên, tool này hỏi người dùng qua UI).

### Tiêu chí xong Phase 1.5
- [ ] Gửi message từ chat của nhân vật → hiện đúng trong terminal của session đích.
- [ ] Session trả lời xong → nhân vật tóm tắt lại trong khung chat.
- [ ] Session đang bận hoặc đang xin quyền → nhân vật từ chối gửi và nói rõ lý do.

## 4. Phase 2 — Đọc Outlook

### 4.1 Nguyên tắc
- **Chỉ đọc.** Không click, không gõ phím vào Outlook trong chế độ tự động.
- Chỉ lưu metadata (subject, sender, thời gian, snippet ≤ 500 ký tự). Ảnh chụp lưu tạm trong `~/.deskbuddy/cache/`, xoá ngay sau khi parse.
- `~/.deskbuddy/` **không được** nằm trong thư mục đồng bộ cloud (iCloud, Dropbox...).

### 4.2 Cách 1 — Screenshot + vision (cách chính)
- Tìm cửa sổ Outlook qua `SCShareableContent` (bundle id `com.microsoft.Outlook`). Chụp **đúng cửa sổ đó**, không chụp toàn màn hình. Cửa sổ bị che vẫn chụp được.
- Cần quyền **Screen Recording**: lần đầu chạy thì hướng dẫn người dùng bật trong System Settings.
- Gửi ảnh lên Claude qua proxy với prompt yêu cầu trả **JSON đúng schema**:
  ```swift
  struct MailMeta: Codable { let subject, sender, receivedAt, snippet: String; let unread: Bool? }
  struct CalEvent: Codable { let title, start, end: String; let location, organizer, joinLink: String? }
  ```
  Decode bằng `JSONDecoder`, lỗi thì retry 1 lần.
- **So sánh hash ảnh với lần chụp trước**: không đổi thì không gọi AI.
- Tần suất: calendar 15 phút/lần, inbox 5 phút/lần (chỉ gọi AI khi ảnh đổi), cộng nút "Sync now".
- Người dùng cần để Outlook mở sẵn ở view tương ứng. Nếu chỉ có một cửa sổ Outlook thì hướng dẫn mở thêm cửa sổ thứ hai (một cho Calendar, một cho Mail).

### 4.3 Cách 2 — Accessibility API (thử song song)
- `AXUIElementCreateApplication(pid)`, duyệt cây UI để đọc text của danh sách mail / calendar. Cần quyền **Accessibility**.
- Nếu đọc ổn định thì dùng làm nguồn chính (nhanh, chính xác, không tốn token), còn screenshot giữ lại làm fallback.

### 4.4 Hành vi
- Còn 10 phút là tới cuộc họp → bubble *"10' nữa họp 'Sprint review' — có link Teams"* + nút mở link.
- Email mới từ người trong danh sách VIP hoặc có từ khoá gấp → `attention`.

### 4.5 Tiêu chí xong Phase 2
- [ ] Tab "Hôm nay" hiện đúng lịch như Outlook.
- [ ] Nhắc họp đúng giờ.
- [ ] Tab "Inbox" hiện các email gần nhất.
- [ ] Outlook đang đóng → không crash, hiện "Outlook chưa mở".

## 5. Phase 3 — Lớp AI

### 5.1 Dùng main session cho mọi việc AI
- Mọi tính năng dưới đây do **main session** (xem Phase 1.5) thực hiện: app chỉ cần gửi prompt đúng lúc (theo lịch) hoặc người dùng tự hỏi trong chat.
- Riêng việc đọc ảnh chụp Outlook (Phase 2) cũng có thể giao cho main session (đưa đường dẫn ảnh cho nó đọc), hoặc gọi một lệnh `claude -p` riêng chỉ để parse ảnh, để không làm rối lịch sử chat.
- Không log nội dung email. Có tuỳ chọn che số điện thoại, số tài khoản... trước khi gửi.

### 5.2 Tính năng (làm theo thứ tự ưu tiên)
1. **Morning brief** (lần mở máy đầu tiên trong ngày, hoặc 8:30): lịch hôm nay, email cần trả lời, session Claude còn dở.
2. **Rút action item từ email**: `{needsReply, deadline, actionItems[]}` → đưa vào tab "Việc cần làm", có nút Xong / Bỏ qua.
3. **Meeting prep**: 15 phút trước họp, tóm tắt email liên quan tới cuộc họp hoặc người tham dự (3–5 gạch đầu dòng).
4. **Follow-up**: email đã gửi chưa có phản hồi sau N ngày → nhắc (đọc Sent Items theo cách ở Phase 2).
5. **End-of-day log**: tổng hợp session Claude trong ngày + `git log --since=midnight` các repo đó → bản nháp dùng cho daily standup.
6. **Chat với nhân vật**: đã có từ Phase 1.5 (main session). Ở phase này chỉ cần bổ sung tool dữ liệu Outlook để hỏi được kiểu *"Chiều nay tôi rảnh lúc nào?"*.

### 5.3 Tiêu chí xong Phase 3
- [ ] Brief gọn trong khoảng một màn hình, đúng dữ liệu.
- [ ] Proxy lỗi → app vẫn chạy, chỉ báo nhẹ.

## 6. Phase 4 — Mở rộng (chưa làm)
- Focus mode (Pomodoro, gom thông báo, nhân vật "ngủ").
- Gợi ý giao task tiếp theo khi một session xong.
- Đọc Teams bằng cùng cơ chế như Outlook.
- Push-to-talk (Speech framework, chạy on-device).
- Nhiều skin nhân vật.

## 7. Yêu cầu chung
- Hết mỗi phase thì dừng, tóm tắt những gì đã làm và cách test.
- **Không có kết nối mạng ra ngoài nào khác ngoài proxy AI công ty**: không analytics, không crash reporting, không auto-updater, không tải asset từ mạng. Thêm một test grep toàn bộ URL trong source để kiểm tra.
- Hạn chế package Swift bên thứ ba. Nếu cần dùng thì nêu lý do cho người dùng trước.
- Unit test cho: state machine, merge `settings.json`, decode JSON từ AI.
- README: build, cấp quyền (Screen Recording, Accessibility), install/uninstall hooks.
