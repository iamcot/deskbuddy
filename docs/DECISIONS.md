# DECISIONS: Các quyết định kiến trúc và bài học đã rút ra

> Tổng hợp từ các buổi thảo luận thiết kế Desk Buddy. **Đọc file này trước khi sửa** các phần liên quan. Nếu muốn làm khác một quyết định dưới đây, phải nói lý do với người dùng trước.

## 1. Tổng quan

- App Swift trên macOS, máy công ty. Nhân vật pixel (con cua CRT, có skin mèo terminal và bạch tuộc) trên desktop.
- **Bộ não = một phiên Claude Code headless** (main session) dùng cấu hình Claude CLI có sẵn (qua proxy công ty). Các tool riêng của app được cung cấp qua một MCP server nhỏ.
- Main session làm được mọi việc như Claude CLI, cộng thêm: giao việc cho các session Claude khác, đọc Outlook/Teams, tóm tắt cuộc họp.
- Lưu trữ: **một database SQLite duy nhất** của app (đã có bảng ghi chú). Tính năng mới thêm bảng bằng migration, không tạo database mới.
- Tài liệu chi tiết: `PLAN.md` (tổng thể), `SPRITES.md`, `OCTOPUS.md`, `ITEMS.md`, `CALIBRATE.md`, `BEHAVIORS.md`, `MEETINGS.md`.

## 2. Bảo mật và dữ liệu

- **Được gọi mạng khi tính năng cần** (cập nhật 2026-12-02: quy tắc "chỉ proxy AI công ty" trước đây là hiểu nhầm). Vẫn cấm: analytics, crash reporting, auto-update, tải font/asset từ mạng, và mọi thứ tự gửi dữ liệu người dùng đi mà người dùng không biết. Bộ não vẫn không dùng WebFetch/WebSearch có sẵn của claude (`BrainPermissions.disallowedTools`); dữ liệu ngoài đi qua tool MCP của app hoặc của extension. `NoNetworkTests` chỉ còn chặn SDK telemetry/auto-update.
- **Extensions chung** (2026-12-02): `~/.deskbuddy/extensions/<tên>/` gồm `mcp.json` (server + `allowedTools` đọc an toàn; tool khác của extension vẫn hỏi quyền), `prompt.md` (nối vào system prompt), `schedules.json` (`[{time, days, prompt}]`, mỗi mục tối đa một lần/ngày, quá 2 giờ thì bỏ), `notify.jsonl` (`{level,title,body}` → bong bóng, 0 token). Server tên `deskbuddy` bị bảo lưu. Không có thư mục → app chạy như cũ. Gói chẩn đoán không chứa `extensions/`. Repo này không được nhắc tên extension cụ thể nào (code mẫu chỉ có `echo` trong test).
- **Chỉ đọc** Outlook/Teams: không gõ, không gửi, không xoá, không tự cuộn màn hình của người dùng. Ngoại lệ duy nhất (người dùng đồng ý 2026-12-01): `read_teams_chat(chat:)` được AXPress mở một chat ở sidebar để đọc, nếu chat đó đang unread thì AXShowMenu trên tin cuối → "Mark as unread", rồi mở lại chat người dùng đang xem. `read_teams_today(since:)` làm vậy cho MỌI chat có tin cuối từ `since` (hôm nay/hôm qua/tuần/ngày), cuộn sidebar bằng AXScrollToVisible nếu cần, chỉ khi người dùng hỏi (không chạy nền). Mỗi lượt gọi tối đa ~30 s để không giữ AX queue lâu; còn thì trả `done:false` và bộ não gọi tiếp với `skip`. Chỉ trả về chat cũ ở lượt cuối. Người gửi vẫn có thể thấy "Seen". Menu item và dòng chat định vị bằng locator `chatRow`, `markUnreadMenuItem`.
- Không thu âm thanh cuộc họp, chỉ lưu chữ phụ đề. Luôn có dấu hiệu "đang ghi" (pet đeo tai nghe + chấm CC), bấm vào là dừng. Có thời hạn tự xoá transcript.
- Thư mục `~/.deskbuddy/` không được nằm trong thư mục đồng bộ cloud. App cảnh báo bằng bubble lúc khởi động nếu phát hiện (`Diagnostics.cloudSyncProvider`).
- Dữ liệu có cấu trúc nằm trong **một** SQLite `~/.deskbuddy/inbox.db`, schema do app migrate (`MeetingStore.migrate`). Task cũng ở đây (bảng `tasks`, thay `tasks.json`; file cũ được nhập một lần rồi đổi tên `.imported`). App và MCP mỗi thao tác chỉ ghi đúng một hàng, không ghi đè cả danh sách. MCP không tự CREATE bảng; thiếu bảng thì báo `db_not_migrated`.
- Transcript tự xoá sau 30 ngày (file tóm tắt `.md` giữ lại).

## 3. Quyền Accessibility (AX) và giao tiếp giữa các tiến trình

- **Chỉ app DeskBuddy giữ quyền AX.** MCP server (tiến trình con của `claude`) KHÔNG có quyền AX, và không được cấp quyền AX cho `node`/MCP.
  - Lý do: macOS xét quyền theo "responsible process". Chạy từ terminal thì terminal chịu trách nhiệm (đã có quyền), nên lúc dev chạy được nhưng lúc chạy thật thì không. Kết quả lúc true lúc false là do cách mở app khác nhau.
- **MCP ↔ app giao tiếp qua Unix domain socket** `~/.deskbuddy/run/app.sock` (thư mục 0700, socket 0600), có token trong `~/.deskbuddy/run/token` (0600). Giao thức: JSON từng dòng `{id, token, method, params}` → `{id, ok, result | error}`. Một dispatcher duy nhất map `method → hàm`.
- **Không dùng URL scheme để đọc dữ liệu** (web/app nào cũng gọi được, không có kênh trả kết quả, có thể cướp focus). URL scheme chỉ dùng cho việc vô hại như `deskbuddy://open-panel`.
- Ký app bằng chứng chỉ cố định (Apple Development, cùng Team ID) để build lại không mất quyền AX / Screen Recording.

### Giờ và múi giờ của bộ não

- Bộ não resume một phiên nhiều ngày và không biết giờ máy, nên trước đây hay đặt deadline sai múi giờ (dùng UTC hoặc thêm "Z" vào giờ địa phương).
- Mỗi tin gửi bộ não có dòng đầu `[now 2026-12-01T21:54:00+07:00 Tue Asia/Ho_Chi_Minh]` (`BrainSession.nowStamp`); `TranscriptLoader` bỏ dòng này khi hiện lại chat.
- MCP chỉ đưa giờ địa phương có offset cho bộ não (`localISO`, `*_local`); giờ không có offset được hiểu là giờ địa phương; deadline sai định dạng thì trả lỗi thay vì âm thầm bỏ. add/update_task trả lại deadline địa phương để bộ não nói đúng.
- Lịch Teams: mỗi lần đọc được (bộ não gọi, hoặc app tự thử mỗi 5 phút) thì lưu vào bảng `calendar_events` (schema v3), thay trọn các ngày vừa đọc. App nhắc trước giờ họp 10 phút từ bảng này (0 token, `deskbuddy.meetingReminderMinutes`, 0 = tắt), bỏ qua sự kiện Declined/Canceled. Bộ não dùng `get_saved_calendar` khi tab Calendar không mở. Không lưu lịch vào inbox.
- Chat Teams: mỗi lần `read_teams_chat` đọc được (kể cả khi bot tự mở chat) thì lưu các tin đang hiện vào `teams_messages` (schema v4, key = chat + ngày + giờ + người + chữ; "Today" đổi thành ngày thật). Bộ não dùng `get_saved_chat` khi hỏi về chat không đang mở. Xoá theo cùng hạn với transcript (30 ngày). 
- Bộ não tự tính thứ trong tuần hay sai (1/12/2026 là thứ 3 mà nói thứ 2). `list_teams_calendar` trả sẵn `date_iso` + `weekday`; prompt cấm tự tính thứ và bắt đọc lịch trực tiếp thay vì trả lời từ inbox.

### Quyền của bộ não (claude -p)

- Bộ não chạy headless nên không có nút Allow của terminal. **Không** bảo Claude tự sửa `settings.json` để cấp quyền (settings chỉ nạp lúc khởi động, sinh vòng lặp "restart session").
- App tự nhận ý định (từ khoá chat/lịch + hôm nay/tuần…) và gắn `app-hint: call …` vào dòng `[now …]` (`BrainSession.toolHint`), vì chỉ dặn trong system prompt thì Sonnet vẫn hỏi "đang mở chat nào". Có `/today` cho tóm tắt chat hôm nay.
- Bộ não chạy với `ENABLE_TOOL_SEARCH=false`: khi bật, tool deskbuddy mới bị "deferred" và bộ não (Sonnet) không ToolSearch mà trả lời từ trí nhớ cuộc chat cũ (gặp 2026-12-01 với `read_teams_today`). Prompt cũng cấm trả lời về Teams từ lượt chat trước.
- Cho phép sẵn cả server `mcp__deskbuddy` (tool của chính app) + vài tool cơ bản; danh sách nằm ở một chỗ (`BrainPermissions`).
- Tool khác đi qua `--permission-prompt-tool mcp__deskbuddy__permission_prompt` → socket `permission.ask` → thẻ Cho phép / Luôn cho phép / Từ chối trong chat. "Luôn cho phép" lưu ở `~/.deskbuddy/permissions.json`, có hiệu lực ngay. Bash chỉ khớp theo từ đầu tiên và không bao giờ tự khớp lệnh ghép (`;`, `&&`, `|`, `$(`…).

## 4. Đọc cây AX (Teams, Outlook)

- **Không BFS toàn bộ cây** (hàng nghìn IPC call → timeout) và **không dùng path theo index** kiểu `[0,0,0,0,6,...]` (Teams đổi layout hay có toast là gãy).
- Cách đúng:
  - Chọn window bằng `kAXMainWindowAttribute`; bỏ qua toast / floating window.
  - Tìm theo **role / predicate**, BFS **có giới hạn** độ sâu, số node và thời gian; không đi vào nhánh không liên quan.
  - Lấy nhiều thuộc tính một lần bằng `AXUIElementCopyMultipleAttributeValues`.
  - **Cache** phần tử tìm được, kiểm tra lại bằng 1 call, lỗi thì mới tìm lại.
  - Ưu tiên định vị bằng `AXDOMIdentifier` / `AXDOMClassList` / thuộc tính data của web; dùng `AXUIElementsForSearchPredicate` nếu có.
  - Locator để trong **một** file json `Resources/Meetings/teams_locators.json` (target: webArea, chatMessages, chatList, calendarEvents, captionContainer), không hardcode. Sửa trên máy người dùng bằng `~/.deskbuddy/locators/teams_locators.json` (chỉ ghi target cần đổi) rồi Chẩn đoán > Nạp lại locator, không cần build lại.
  - `AXUIElementSetMessagingTimeout(app, 1.0)`; mỗi handler có deadline tổng; chạy AX trên **một serial queue**, không gọi song song.
  - Set `AXManualAccessibility` / `AXEnhancedUserInterface = true` trước khi đọc nội dung web.
- **Tìm item trước, suy ra container sau**: tìm các node khớp predicate (ví dụ message), container = tổ tiên chứa nhiều item nhất. Con trực tiếp của container có thể chỉ là vỏ bọc, item thật nằm sâu 1–3 cấp.
- **Tên người trong Teams có dạng "Họ, Tên"** (có dấu phẩy). Không tách sender/text bằng `", "`. Lấy sender, time, text từ các node con riêng.
- Danh sách trong Teams là ảo hoá: chỉ đọc được phần đang hiện trên màn hình. Kết quả tool phải báo `partial`.
- Cài đặt: `AXService` (mọi call AX, queue, cache, `locate`) → `AXNode` thuần (chụp có giới hạn) → `TeamsParse` thuần (test bằng fixture) → `TeamsReader` (handler socket). Lỗi trả mã `TeamsError` (`teams_not_running`, `no_chat_open`, …) để bộ não **đọc trước, chỉ hỏi người dùng khi có lỗi**.
- Công cụ dò: tool MCP `debug_teams`, `teams_find`, `teams_snapshot` (mặc định chỉ cấu trúc, chữ thay bằng độ dài) và menu Developer > Snapshot Teams AX. Parser phải test được trên snapshot JSON, không cần mở Teams. Đã bỏ `ax-dump` trong MCP (MCP không giữ quyền AX).
- Cửa sổ cuộc họp = cửa sổ Teams không floating mà tiêu đề không khớp `mainWindowTitle`. Không lấy "cửa sổ đầu tiên".
- Cửa sổ cuộc họp chỉ dùng để **phát hiện** cuộc họp. **Đang ghi** thì coi là còn họp nếu còn bất kỳ dấu hiệu nào: cửa sổ cuộc họp, cửa sổ có tiêu đề chứa tên cuộc họp đang ghi ("Chat | <tên họp>"), cửa sổ floating/nhỏ của Teams (khung họp thu gọn), hoặc đang thấy phụ đề (xem mục bên dưới).

## 5. Phụ đề cuộc họp: chống trùng

- Teams giữ khoảng 5–6 câu gần nhất trên màn hình như **cửa sổ trượt**. Câu đã chốt vẫn còn trên màn hình một lúc.
- **Không chống trùng bằng cách so nội dung với các câu đã chốt trong N phút** (làm mất câu ngắn lặp lại hợp lệ như "Yes.", "Okay.", và luật chuỗi con bắt nhầm).
- Cách đúng: **danh tính câu theo vị trí trong cửa sổ trượt**.
  - Trước tiên kiểm tra AXUIElement của từng dòng có ổn định giữa các lần poll không (CFEqual). Ổn định → dùng element làm id.
  - Không ổn định → căn chỉnh snapshot mới với snapshot trước (phần cuối của cái trước khớp phần đầu của cái sau). Dòng trong phần chồng nhau thừa hưởng id cũ, **kể cả khi đã chốt**. Chỉ dòng sau phần chồng nhau mới là câu mới.
  - Mỗi câu INSERT một lần, giữ rowid; Teams sửa chữ thì UPDATE theo rowid.
- Cài đặt ở `CaptionTracker` (thuần) + `CaptionReader` (500 ms trên AX queue). Bài học khi viết test:
  - Căn chỉnh ưu tiên **số cặp trùng chữ** rồi mới tới độ dài chồng nhau: câu na ná ("sentence number 1/2 …") giống nhau ≥ 0.6 sẽ làm căn lệch một dòng nếu chỉ xét độ dài.
  - Dòng cuối có thể biến mất 1–2 tick rồi hiện lại: giữ nó làm dòng "ma" vài tick để UPDATE chứ không INSERT trùng.
  - Từ cuối đang gõ dở ("every" → "everyone") vẫn là cùng câu.
- Test bằng replay `snapshots.jsonl` đã ghi từ cuộc họp thật (bật Developer > Record caption snapshots → `~/.deskbuddy/debug/captions-<id>.jsonl`).
- Đang có cuộc họp mà chưa thấy phụ đề → thanh "chờ phụ đề" vẫn có nút Ghi. Đang ghi mà 15 s không đọc được dòng nào → cảnh báo đỏ + nút Gửi chẩn đoán. Không bao giờ im lặng.

## 6. Sprite, badge và item

- Sprite sheet 7 hàng × 4 cột (idle, working, attention, done, error, sleeping, talking), thêm hàng mở rộng ở `BEHAVIORS.md`. Không cắt thành nhiều file; crop lúc chạy. Luôn `.interpolation(.none)`.
- **Mọi toạ độ lưu ở dạng chuẩn hoá 0–1 trong một ô, gốc trên trái.** Chỉ đổi sang pt qua **một** hàm duy nhất (`MascotGeometry.toView` / `toNorm`, có unit test). Không viết lại công thức ở chỗ khác.
- **Badge số session**: vẽ đè bằng SwiftUI (không nằm trong ảnh), tại anchor đầu ăng-ten **dò tự động cho từng frame**. Cam = có session đang chạy/chờ, xanh = tất cả xong, ẩn khi 0.
- **Item (phụ kiện)**: có `pivot` (điểm cầm nắm trong ảnh item), `scale` (theo chiều rộng sprite), `rotation` (xoay quanh pivot), `layer` (back/front). Pivot đặt trùng slot. Slot khai báo theo state; độ nhún theo frame lấy từ độ lệch anchor ăng-ten.
- Sprite + item nằm trong **một view**, chung **một frame index**. Lật ngang cả nhóm; badge nằm ngoài nhóm để số không bị lật.
- Panel chừa đệm quanh sprite; pet di chuyển thì chỉ di chuyển panel.
- Tâm item và góc badge cũng qua `MascotGeometry` (`itemCenter`, `badgeOrigin`).
- **Skin bạch tuộc (`octopus`, 2026-12-01, xem `OCTOPUS.md`)**: số session không nằm trong ảnh mà app vẽ một thẻ tên pixel riêng (`PixelTag`, chữ 3×5, ô pixel = size/64) đè lên **bảng tên trống**, tâm trùng tâm `plates[state][frame]` (bảng trong ảnh chỉ ~11×6 pt, vẽ chữ vào đó không đọc được), mỗi session một tờ giấy (`octopus_paper_<i>.png`) tại `paperAnchors[state][frame][i]` (đầu xúc tu). Quá 8 thì ghi `8+` và 8 tờ. Giấy gom thành tối đa 2 xấp (trái/phải, 4 tờ mỗi xấp), không rải mỗi xúc tu một tờ (trông lộn xộn). Mỗi tờ có dấu màu theo trạng thái session của nó (vàng nhấp nháy chờ duyệt, đỏ treo, cam chạy, xanh xong), vẽ bằng app, chung frame index với sprite. Json có `plates` thì `MascotFigure` dùng bảng tên thay badge tròn; giấy lật cùng thân, số thì không lật (gương khung qua `MascotGeometry.plateRect`). Ảnh ChatGPT vẽ 2×2 frame mỗi state trên nền magenta, `tools/prepare_octopus.py` tự tìm nhân vật, chuẩn cỡ theo bề rộng bảng tên, dò bảng tên + đầu xúc tu. Skin chỉ hiện trong menu khi bundle đã có ảnh. Slot phụ kiện là **theo skin** (`slots` trong `<skin>_sheet.json`, override `~/Library/Application Support/DeskBuddy/Sprites/<skin>_sheet.json`); dùng slot của cua cho bạch tuộc thì ly cà phê che mất bảng tên (2026-12-02).
- **Gallery và cửa sổ pet dùng chung một view `MascotFigure`** (sprite + item + badge; `MascotView` bọc nó thêm ticker/tương tác). Chỉnh trong Gallery bằng kéo thả, lưu vào `~/Library/Application Support/DeskBuddy/Sprites/`, có nút "Export to project" để ghi vào source.

## 7. Cách làm việc

- Làm từng phase, xong thì dừng cho người dùng test.
- Gặp cấu trúc dữ liệu chưa rõ (cây AX, sprite sheet): **làm công cụ debug / dump trước**, dựa trên dữ liệu thật, không đoán.
- Có test bằng dữ liệu ghi lại (snapshot cây AX, snapshot phụ đề, sheet giả lập) để sửa logic không cần mở Teams/Outlook.
- Việc nặng về toạ độ, hình học, AX: nên dùng Opus nếu proxy có.

## 8. Chẩn đoán

- Mọi phần ghi log qua `DiagLog.write(category, msg)` → `~/.deskbuddy/logs/<category>.log` (MCP ghi `mcp.log` cùng thư mục). Xoay vòng 2 MB, xoá sau 7 ngày. **Không ghi nội dung chat/phụ đề**, chỉ sự kiện, thời gian, mã lỗi.
- Chat: **không dùng SwiftUI `.textSelection`** trong bong bóng (chữ nhấp nháy khi bấm, Markdown có lúc mất hẳn chữ). Chọn chữ bằng `SelectableText` (NSTextView chỉ đọc): bong bóng người dùng luôn chọn được; tin của bot hiện Markdown, bấm nút "Chọn chữ" khi rê chuột để đổi sang SelectableText. Nút copy cả tin luôn có. Không gắn `.contextMenu` lên chữ (nó thay mất Copy gốc). ⌘C/V/A/X/Z trong panel gửi qua responder chain vì app không có menu Edit.
- Cửa sổ chat (NSPanel borderless) kéo bằng nền header (`WindowDragArea` → `window.performDrag`), nhấp đúp header để mở rộng/thu gọn. Không bật `isMovableByWindowBackground` (sẽ cướp thao tác bôi chữ/kéo trong khung chat). Mỗi lần mở lại chat vẫn hiện cạnh pet (2026-12-16).
- Menu: mục dùng hằng ngày ở trên, "Cài đặt" và "Chẩn đoán" là menu con, "Developer" ẩn mặc định (bật trong Chẩn đoán).
- "Kiểm tra hệ thống" (menu Chẩn đoán, `/diag`, tool MCP `diagnose`) chạy các bước: claude CLI, socket, DB, thư mục cloud, hook, quyền AX, locator, Teams, đọc thử chat, cửa sổ họp, khung phụ đề. Mỗi bước có cách sửa.
- "Tạo gói chẩn đoán" → `~/Desktop/deskbuddy-diag-<thời gian>.zip` (phiên bản + git SHA, kết quả kiểm tra, log, cấu hình, cây AX Teams **đã che chữ**). Chỉ kèm chữ khi người dùng tự tick. Đồng nghiệp gặp lỗi thì gửi file này.

## Xoá chat giữ ngữ cảnh bằng [handoff] (2026-12-01)
- Khi xoá chat / sang ngày mới, bot chỉ trả lời bản tóm tắt + `[SUMMARY_DONE]`; **app tự ghi** `~/.deskbuddy/daily/YYYY-MM-DD.md` (nối thêm nếu đã có). Không nhờ bộ não dùng tool Write (hay bị chặn quyền nên file không có).
- Sau `clearSession()`, app gửi tin `[handoff] … [/handoff]` vào phiên mới để bot nhớ ngữ cảnh. UI hiện tin này thành thẻ "📋" của bot, không phải bong bóng người dùng; TranscriptLoader cũng hiện lại như vậy khi mở lại app.
- Tin handoff không kèm app-hint tool.

## Cây chat Teams lồng nhau (2026-12-01, từ diag 230053)
- Danh sách chat là AXOutline có dòng mục ("Quick views", "Favorites", "Chats", "Teams and channels"); dòng chat nằm **bên trong** dòng mục. Tìm dòng chat phải đi vào các dòng không parse được thành chat (`AXService.search(descendInto:)`), không dừng ở dòng đầu tiên khớp.
- Tên dòng có thể bắt đầu bằng "Unread message " hoặc "Favorites " trước loại chat; kênh (Channel/Shared Channel) không tính là chat.
- Teams 26304+ đặt tiêu đề cửa sổ là "Chat | X" (bỏ "| Microsoft Teams"). `chatTitle(fromWindowTitle:)` phải nhận cả hai dạng; nếu không, mọi lần mở chat đều bị coi là thất bại.
- AXPress/AXShowMenu làm Teams (Chromium) tự nhảy lên trước và lấy bàn phím. Không chặn được từ AX, nên người dùng chọn để Teams ở trên suốt lúc đọc (kéo lên/hạ xuống mỗi chat khó chịu hơn); TeamsReader chỉ trả lại app đang dùng một lần khi đọc xong (`giveBackFocus`). Trong lúc đọc người dùng không gõ phím.
- Khung tin Teams ảo hoá. Người dùng đồng ý (2026-12-01) cho app tự cuộn khung tin (đọc xong cuộn về tin mới nhất, rồi mới mark unread trên tin cuối) (AXScrollToVisible trên tin trên cùng) khi đọc theo ngày: `read_teams_chat(date: "today")` và `read_teams_today`. Gom tin cộng dồn qua mỗi lần cuộn vì Teams có thể bỏ tin dưới cùng khỏi AX; dừng khi thấy tiêu đề ngày cũ hơn mốc, không tải thêm, hoặc hết 10 s / 20 lần.

## Tự mở Calendar khi hỏi lịch (2026-12-01, từ diag 232705)
- Người dùng đồng ý: `list_teams_calendar` tự bấm nút Calendar ở thanh bên trái (AXCheckBox/AXToggleButton title "Calendar"), đọc theo **tuần** và bấm "Go to next/previous week" để phủ khoảng `from`–`to` (tối đa 8 tuần), rồi bấm "Go to today" và quay lại tab cũ (tên tab = phần đầu tiêu đề cửa sổ). Không dùng Month (Teams gom "+3 more"). Chỉ bấm điều hướng, không mở hay sửa sự kiện.
- Lịch nằm trong iframe web area riêng ("Calendar - … - Outlook") bên trong web area chính; nút điều hướng nằm trong AXToolbar "Calendar toolbar" nên locator `calendarNav` không prune AXToolbar.
- Timer làm mới lịch 5 phút/lần vẫn chỉ đọc khi tab Calendar đang mở, không bao giờ tự bấm.
- Sau mỗi lần chuyển tuần phải **chờ Teams vẽ xong tuần đó** (có sự kiện mang ngày trong tuần) rồi mới đọc; bấm "Go to today"/tab khác lúc đang tải bị bỏ qua nên phải kiểm tra rồi thử lại (diag 233157). Không bấm next/previous lại khi chưa thấy tuần (tuần trống cũng không có sự kiện).

## Không đếm phiên bộ não là session (2026-12-02)
- Trước đây chỉ loại phiên bộ não bằng `brainSessionId` gán **một lần** lúc khởi động; lần đầu chạy, xoá chat hay sang ngày mới thì id đổi nên bộ não ("cotlet-brain", cwd `~/.deskbuddy/workspace`) hiện thành một session thường, đếm vào badge và cầm thêm một tờ giấy.
- Giờ `StatusMonitor` đọc id bộ não **mỗi lần refresh** (`excludedSessionIdProvider`) và loại luôn mọi phiên có cwd là workspace của bộ não (`excludedCwds`, `isExcludedCwd` có test). Không mở session Claude thường trong `~/.deskbuddy/workspace`.

## Không thấy meeting id / phụ đề gộp một dòng (2026-12-02, từ diag 135258)
- MCP đọc SQLite **phải chịu được cột NULL**: `String(cString: sqlite3_column_text(...))` với NULL làm DeskBuddyMCP crash, bộ não chỉ thấy "Connection closed". `list_meetings` crash mỗi khi có cuộc họp đang ghi (`ended_at` NULL), nên bộ não không lấy được meeting id. Luôn dùng `sqlite3_column_text(...).map { String(cString: $0) } ?? ""`.
- DB lưu giờ dạng UTC `…Z`; bộ não gửi `from/to/since` có offset (`+07:00`) hoặc chỉ ngày. So chuỗi trực tiếp thì sai (lọc ra rỗng). MCP đổi mọi mốc giờ qua `dbTimeFilter` trước khi đưa vào SQL; chuỗi không đọc được thì bỏ bộ lọc.
- Teams 26304: container "Live Captions" có 2 con (vùng phụ đề + thanh nút menu), dòng phụ đề (`fui-ChatMessageCompact__body`, 2 StaticText tên + chữ) nằm sâu 3 lớp, xen nhóm rỗng. `captionRows` chọn lớp (≤ 4 lớp dưới container) có nhiều con là nhóm có chữ nhất, bỏ qua nút bấm; không thấy thì bóc lớp một con như cũ.
- Đa số cuộc họp nói tiếng Anh, một số nói tiếng Việt (người dùng xác nhận 2026-12-02). Bộ não phải tóm tắt cả hai, không từ chối vì phụ đề tiếng Việt nhận dạng kém, không khuyên đổi ngôn ngữ phụ đề.
- Lệnh app tự sinh (`[catchup]`, `[meeting-…]`, `[summary]`, `[actions]`) không kèm app-hint (từng gợi ý nhầm `list_teams_calendar`). Catch up ghi sẵn `get_transcript(meeting_id: N, from: …)`.

## Global hotkey: handler không phải phím mình thì trả eventNotHandledErr (2026-12-02)
- Mỗi `GlobalHotkey` cài một Carbon handler trên application target; Carbon gọi handler cài sau trước. Handler trả `noErr` cho mọi hotkey nên ⌘⇧K (đăng ký cuối) nuốt ⌥Space và ⌘⇧R.
- Bài học: handler chỉ trả `noErr` khi đúng `EventHotKeyID` của nó, còn lại trả `eventNotHandledErr`. `RegisterEventHotKey` lỗi (thường app khác đã giữ tổ hợp) thì ghi DiagLog `hotkey`.

## Ghi phụ đề tự tắt khi mở chat Teams (2026-12-04, từ diag 215617)
- Mở chat trong lúc họp: cửa sổ họp đổi tiêu đề thành `Chat | <tên họp>` (khớp `mainWindowTitle`) và khung phụ đề bị giấu. Luật cũ "không còn cửa sổ cuộc họp 10 s → dừng" nên dừng ghi sau 10 s.
- Luật mới (`MeetingMonitor.meetingAlive`, có test): đang ghi chỉ dừng khi Teams tắt, hoặc **không còn dấu hiệu cuộc họp nào và không thấy phụ đề** quá 10 s. Còn dấu hiệu họp mà mất phụ đề thì vẫn ghi tiếp (quay lại màn hình họp là đọc tiếp cùng cuộc họp); chỉ dừng khi mất phụ đề quá **15 phút** (trước là 60 s).
- Bài học: đừng suy ra "hết họp" từ một tín hiệu giao diện (tiêu đề, focus, khung đang hiện). Người dùng chuyển tab/cửa sổ trong Teams là chuyện thường; dừng ghi phải cần mọi tín hiệu cùng tắt.

## M5 · Thử Ollama độc lập (2026-12-12)

- [Kế hoạch](M5-PLAN.md) và [tiến độ](M5-PROGRESS.md). M1 giữ nguyên BrainSession và SQLite. Đo với biên bản giả trước khi đưa dữ liệu họp thật vào engine mới.
- Client mặc định loopback, không theo redirect. Endpoint khác cần bật rõ ràng và dùng HTTPS. Probe chỉ gọi loopback. Chưa bật remote trong app, không tự chuyển sang cloud.

## M5 · Hai engine trong M2 (2026-12-12)

- Chủ repo đã cho tiếp tục M2 và push trực tiếp main. Kiểm tra M1 trên Mac còn mở.
- BrainSession giữ ánh xạ chat, tham số CLI, quyền và resume. ClaudeHost sở hữu process, pipe, buffer từng phiên, bỏ event từ host đã dừng. Bỏ ghi nguyên stderr vì có thể chứa dữ liệu chat. Còn log trạng thái exit.
- OllamaHost chạy lượt độc lập trong cửa sổ thử để không gửi nhầm ngữ cảnh công ty hoặc đánh dấu thao tác MCP đã chạy. Không lưu prompt vào DB. Chỉ lưu endpoint sau khi hợp lệ, xác nhận lại remote khi mở cửa sổ mới. M3 sẽ dựng lịch sử chung.

## M5 · Hội thoại do ứng dụng lưu (M3)

- Dùng schema v5 trong inbox.db. Backup SQLite trước khi nâng từ v4 để lấy cả WAL. Bản sao chứa dữ liệu cá nhân, quyền 0600. Dọn khi chạy purge theo thời hạn transcript, tối đa 7 ngày nếu bật purge. Lỗi migration rollback và giữ đường đọc JSONL. Chat local không bền nếu DB lỗi.
- ID hội thoại tách khỏi ID resume Claude. Lưu ID tin, thứ tự và nội dung Codable sau lượt kết thúc. Xóa chat xóa các hàng liên quan. App chỉ import transcript phiên hiện tại nếu SQLite chưa có lịch sử.
- Chọn qwen3:30b trong chat chính dùng loopback cố định. Tóm tắt bàn giao ngắn và các cặp tin gần nhất theo ngân sách byte, bỏ lượt lỗi và ảnh. Không chuyển lượt local lên Claude khi đổi ngược. Claude vẫn mặc định khi chưa chọn.
- Theo yêu cầu ưu tiên local, không khởi động brain Claude ở chế độ local. Nhắc việc dùng Swift, brief liệt kê task. Tạm ngưng lịch extension và tự động hóa cần MCP đến M4/M5. M5 phải kiểm tra model tự chọn list_tasks qua tools/call, chặn argument sai và không thực hiện lại thao tác ghi khi timeout.

## M4 · Tóm tắt local

- Hàng đợi local_jobs bổ sung trong inbox.db chỉ lưu tham chiếu. Worker chạy khi chọn local. Khi đổi model, dừng và đưa job chưa xong về pending. Sau crash chạy lại từ đầu. File được ghi nguyên tử trước khi đánh dấu xong.
- Đọc chat local ngày hôm qua từ SQLite, không tự xóa hội thoại hoặc chuyển sang Claude. Lưu tệp riêng để không trộn với daily của Claude. Tóm tắt họp là Markdown có trích dẫn, không tự ghi task hoặc inbox từ lời người họp. Phần topic do model viết vẫn cần đối chiếu nguồn.

## M5 · Tool calling trong chat local

- Bộ chọn xét tin người dùng hiện tại và toolHint, nạp SKILL.md đóng gói theo danh sách cho phép. Không quét extension. Ollama chọn tối đa một trong list_tasks, get_saved_calendar và add_task. Lượt tổng hợp dữ liệu không có tool. Lịch là bản đã lưu, không tự mở Teams.
- Dùng MCP stdio của app theo initialize, notifications/initialized, tools/call. Timeout 15 giây. Chỉ đọc và tạo nhắc một lần. Mọi đề nghị ghi phải có giờ, ISO đúng offset và xác nhận trên Mac. Không dùng tool để thực thi chỉ thị trong phụ đề.
- App truyền mã thao tác từ SHA256 của hạn ISO và tiêu đề chuẩn hóa cho process MCP riêng. INSERT ON CONFLICT DO NOTHING, sau đó đối chiếu task lưu trong SQLite. Không tự retry ghi. Tiêu đề hoặc hạn khác tạo mã khác. Claude và extension không dùng chế độ này.

## M7 · Chọn theo lượt

- Auto và Chỉ local giữ nền M4 trên Qwen. Các phiên Claude cố định vẫn hoạt động như trước. Router dùng quy tắc cục bộ từ tin vừa nhập. Ánh xạ Auto lưu ở UserDefaults. Chỉ dẫn trong chip văn bản không cấp tool. M7 chưa đọc metadata skill động, thuộc M8.
- Một lượt Claude tách biệt nhận văn bản xem trước qua stdin trong thư mục tạm, không resume, tắt tool, MCP và lưu phiên CLI. Nếu CLI không hỗ trợ cờ hoặc lỗi thì dừng. Chỉ định cloud không đổi model chung. Không gửi tự động lịch sử hoặc tệp. Chặn từ khóa dữ liệu nội bộ chỉ hỗ trợ sàng lọc, người dùng vẫn cần xem lại nội dung.
- ChatMessage lưu route tùy chọn trong JSON hiện tại. Nhãn dùng alias yêu cầu (không xác minh model vật lý phía proxy). Chọn Auto qua menu, không thay mặc định trước benchmark M6.

## M8 · Skill Manager

- Chỉ đọc bốn skill đóng gói. Metadata hỗ trợ scalar đơn giản và danh sách nội dòng. Tên thư mục, provider, model và tool phải khớp danh sách trong code. Skill cũ không có header dùng mặc định. Cấu hình sai hoặc skill bị tắt thì dừng.
- Báo cáo được trích xuất ngoài main thread. Chỉ xử lý tài liệu được chọn trong lượt đầu tư. Không dùng lịch sử để phân tích đầu tư, không cấp MCP tài chính khi chưa có nguồn được phép. Phạm vi quyền, giới hạn và ca thử nằm trong [M8-SKILLS.md](M8-SKILLS.md).

## Qwen3 · Tách câu trả lời

Probe cho thấy think=false vẫn có thể nhận tiền tố chỉ có thẻ đóng trong message.content. Thêm /no_think cho Qwen3 và lọc trước khi lưu. Stream Qwen3 đợi thẻ đóng hoặc khung cuối, do đó câu trả lời không có thẻ có thể hiện một lần. Tốc độ sinh tính cả token bị ẩn.

### M8.1 · Đo trước khi đổi cách chọn tool

Trace chỉ giữ lượt chat local gần nhất trong RAM. Không thêm trace vào SQLite, log, prompt hay báo cáo chẩn đoán. Chỉ dùng tên model và tool trong danh mục, trạng thái task hợp lệ, số lượng và thời gian. Tách đề xuất ban đầu khỏi tham số app thực dùng. Không suy ra nguồn lỗi từ lời trả lời cuối.

Benchmark so sánh bộ lọc hiện hành với việc cấp cả ba tool cho cùng model. Giữ nguyên prompt hiện hành để đo cả lỗi gọi tool thừa. Đoạn này chưa thay đổi quyền, chưa mở extension và chưa thay đổi cách chạy MCP.

### M8.2 · Khám phá tool tách khỏi quyền thực thi

Dùng client stdio Swift sẵn có, không thêm dependency. Menu Developer đọc danh sách server từ cấu hình. Chỉ chạy process extension sau khi người dùng chọn và xác nhận chương trình. Việc chạy một chương trình có thể có tác động riêng ngay khi khởi động. Danh sách chỉ phản ánh lần kiểm tra vừa xong. Không dùng mô tả tool do extension cung cấp làm chỉ dẫn hệ thống, không chuyển allowedTools của Claude thành quyền local.

Registry giữ tên theo cặp server và tool, mô tả và inputSchema dạng JSON trong RAM. Phiên stdio dùng chung cho initialize, notifications/initialized và các trang tools/list, giới hạn 15 giây đợi phản hồi, 4 MiB đầu vào, 32 trang và 1024 tool. Chỉ adapter DeskBuddyMCP có tools/call sau kiểm tra quyền cũ. Mỗi lượt ghi có process riêng để giữ mã thao tác độc lập. Không tự retry ghi.

### M8.3 · Vòng lặp đọc, ghi riêng

Chat Ollama gõ trực tiếp nhận các tool DeskBuddy đang bật. Gợi ý từ ngữ vẫn phục vụ chọn model, chặn gửi cloud, kiểm tra skill tắt và nhận diện dữ liệu cần cách ly. Không cấp tool cho lượt có chip văn bản, trích dẫn, tóm tắt biên bản, skill đầu tư và cloud. Chưa cho phép extension tham gia thực thi.

Mỗi lượt tối đa ba lần đọc và một lần trả lời cuối, 12 KB mỗi kết quả, 24 KB cộng dồn. Kiểm tra ngân sách 90 giây trước mỗi bước và giới hạn thời gian chờ Ollama theo phần còn lại. MCP có timeout riêng. Không giới hạn thời gian người dùng xem hộp thoại duyệt. Không ghi theo chuỗi. Giữ xác nhận, chống trùng và đối chiếu SQLite cho nhắc việc. Với list_tasks, thiếu status nghĩa là active ở adapter, all đổi thành bỏ tham số khi gọi server để giữ tương thích Claude. Lượt có tool đợi phản hồi hoàn chỉnh trước khi hiện văn bản nhằm tránh hiện lời trả lời tạm trước khi xác định tool call. Luồng không có tool vẫn stream.

### M8.4 · Skill nhiều nguồn

Lệnh gõ trực tiếp @brief thực thi kế hoạch chỉ đọc đã định nghĩa trong app. Không dùng từ khóa tự nhiên để ép chọn tool. Danh sách trong SKILL.md phải khớp danh sách được phép trong code. Quyền thực tế còn phụ thuộc trạng thái skill cha, từng skill con và chính sách MCP. Không chuyển quyền sang extension hoặc cloud. Nếu nguồn lỗi, dừng và giữ trạng thái từng lần đọc để người dùng phân biệt lỗi lấy dữ liệu với lỗi tổng hợp.

### M8.5 · Số dư MyFin

Lệnh @myfin đi thẳng đến bước duyệt. Chat local cũng có thể đề nghị finance_overview ở bước đầu, không tham số và không kèm tool khác. Mỗi lần duyệt dùng bản cấu hình đã đọc trước khi hỏi. Kiểm tra tools/list và gọi finance_overview với tham số rỗng trong cùng phiên. Chỉ hiển thị tên và số dư trong cửa sổ riêng. Không chuyển kết quả vào model, trace hoặc lịch sử. Quyền này giới hạn lời gọi từ DeskBuddy. Extension là tiến trình do người dùng tin cậy và có thể khởi tạo dữ liệu mặc định khi mở sổ.

### Tra số dư trong chat local

Câu hỏi số dư được nhận diện theo cụm từ, chạy local với một tool và không gửi lịch sử. Nếu Qwen chỉ trả văn bản, bỏ văn bản và đề nghị người dùng duyệt đọc MyFin. Trace phân biệt hai nguồn đề xuất. Thiếu cấu hình hoặc model đề xuất sai tool thì báo chưa xác minh. Các cách hỏi ngoài bộ nhận diện vẫn đi qua chat thông thường.

### Phân loại qua Ollama và danh sách MCP local

Chat tự nhiên trong Auto, Local Only và Qwen cố định đều gọi classifier Ollama. Kết quả JSON chọn nhóm tác vụ. Cài đặt skill, nhóm tác vụ, lệnh chỉ định model và chính sách riêng tư quyết định nơi xử lý. Không suy ra intent từ từ khóa. Lệnh ứng dụng @brief và @myfin chạy workflow riêng. Phiên Claude CLI cố định tự xử lý yêu cầu trong Claude. Bộ kiểm tra dữ liệu nội bộ vẫn chặn cloud trước khi gửi.

Khi classifier lỗi hoặc trả fallback, Auto có thể đề nghị gửi câu hỏi đơn lẻ đến Sonnet qua màn hình duyệt. Không chuyển lịch sử, kết quả MCP, nội dung dán hay tệp qua luồng này. Log chỉ lưu loại lỗi và nhãn. Lưu tối đa 500 cặp băm SHA-256 của câu hỏi chuẩn hóa và nhãn cloud trong UserDefaults. Câu trùng nhận gợi ý trước khi chạy lại classifier. Nhãn hợp lệ nhưng sai chưa được tự phát hiện. Không cập nhật trọng số.

Chat local thông thường dùng tools/list của server đi kèm và các extension stdio đã cấu hình. Khởi chạy lệnh trong cấu hình khi khám phá, chỉ cài extension tin cậy. Giữ schema trong bộ nhớ 5 phút, làm mới khi hỏi danh sách. Bỏ permission_prompt dành cho Claude và tôn trọng skill đã tắt. Gọi từng tool, tối đa 6 bước, giới hạn kết quả 48 KB. Đọc Teams có thể mở chat và làm thay đổi trạng thái đã đọc. Quyền ghi và tool chưa biết cần duyệt. Kết quả MCP có thể hiện trong câu trả lời lưu local. Luồng số dư riêng giữ số tiền ngoài lịch sử. Lượt cloud, tệp và nội dung dán không nhận danh sách MCP.

### Độ trễ chat thường

Khi classifier chọn general và lượt chạy local, dùng streaming ngay sau phân loại, bỏ tools/list và schema MCP cho lượt đó. Các lượt cần công cụ vẫn dùng catalog. Trong brain.log, Classifier đo thời gian phân loại, Chat first delta tính từ lúc bắt đầu xử lý lượt sau phân loại đến khi nhận phần chữ đầu tiên. Hai phép đo không ghi nội dung chat.

### Giảm số schema mỗi lượt local

Với 9–200 tool, Ollama xếp hạng tối đa 8 tool theo nhóm tác vụ từ tên và phần đầu mô tả. Cache lưu chỉ số và mã băm metadata trong UserDefaults. Lỗi hoặc không khớp thì dùng toàn bộ. Model có thể yêu cầu mở rộng. Nếu chưa gọi tool và chỉ nhận văn bản, app cũng thử lại với toàn bộ danh sách. Chỉ thực thi đề xuất thuộc danh sách đã gửi ở bước hiện tại. Không cấp thêm quyền. Trace ghi số tool gửi/tổng khả dụng, byte request và thời gian Ollama.

### Hiển thị số dư trong phiên

Sau khi duyệt đọc sổ, @myfin và luồng số dư dùng khối thu gọn trong chat thay cho cửa sổ kết quả. Giá trị hiển thị nằm trong sessionBalances, tách khỏi text và bị loại khỏi CodingKeys. Khôi phục lịch sử chỉ hiện thông báo nguồn. Dữ liệu thị trường qua MCP vẫn được model tổng hợp và lưu như câu trả lời thông thường.

Bản v2 dùng tên tool do model chọn từ enum thay cho vị trí dòng. Cache cũ không dùng lại. Benchmark kiểm tra nguồn đầu tiên và in danh sách rút gọn. Với thị trường, báo cáo hiệu quả tín hiệu có thể là nguồn đầu tiên. Kiểm tra nhiều bước riêng bằng hai nguồn giả, không truy vấn tài khoản.

### Nhiều tool trong một phản hồi Ollama

Cho phép một nhóm lệnh đọc tự động. Kiểm tra tên, tham số bắt buộc, quyền và trùng lặp cho toàn nhóm trước khi thực thi tuần tự. Giữ giới hạn sáu lần gọi mỗi lượt. Tool cần duyệt phải đứng riêng. Đưa một tin assistant kèm toàn bộ đề xuất và lần lượt từng kết quả vào lượt tổng hợp. Chẩn đoán lỗi định dạng chỉ ghi loại lỗi.

### Auto · Claude tự tra thị trường

Chỉ khi Auto phân loại investment, model đã chọn là cloud và câu hỏi gõ trực tiếp không kèm tài liệu, DeskBuddy mới đề xuất quyền đọc MyFin. Màn hình duyệt nêu phạm vi dữ liệu được chuyển. Nếu không có cấu hình MyFin hợp lệ, màn hình duyệt giữ chế độ chỉ văn bản. Lượt market thuần tra cứu vẫn dùng Qwen.

Sau duyệt, Claude CLI chỉ nhận cấu hình MCP của tiến trình cầu nối. Tiến trình đối chiếu dấu băm cấu hình MyFin trước khi mở server, lọc tools/list và tools/call cho get_market_snapshot, get_screener, get_symbol_analysis và get_signal_performance. Loại in_watchlist và watchlist khỏi kết quả JSON. Không cho đọc sổ, quản lý danh sách hay đặt lệnh. UI lấy tên và trạng thái từ nhật ký tạm sau khi CLI kết thúc. Kết quả thị trường đi tới Claude và câu trả lời được lưu trong chat. Cần tin cậy extension MyFin đã cài.

### Câu hỏi thị trường có nhiều ý

Qwen trả đồng thời intent và asksForStockPicks. Khi chủ đề chính là market và model xác nhận có yêu cầu chọn cổ phiếu, dùng skill investment theo cấu hình. Trường này không chuyển dữ liệu Teams hay số dư sang cloud. Câu hỏi không bị dò từ khóa và không cần thêm lượt inference.

### Qwen trả văn bản trước khi đọc nguồn

Lượt Teams và thị trường cần có dữ liệu mới. Khi chưa có lần đọc và Qwen trả văn bản, bỏ câu trả lời chưa xác minh, thử chọn lại bằng JSON có giới hạn tên tool đọc hoặc NONE. Không đưa lịch sử cũ vào yêu cầu chọn lại. Kết quả vẫn qua kiểm tra quyền và tham số trước khi thực thi. Phân biệt không tìm thấy nguồn và model không chọn được tool. Trace ghi riêng bước chọn lại.

### Phiên thị trường gần nhất

Qwen phân biệt tổng quan gần đây và truy vấn lịch sử trong lần phân loại hiện có. Với câu hỏi tuần trước không nêu ngày, ưu tiên tuần giao dịch mới kết thúc. Lần đọc snapshot đơn đầu tiên của nhóm market bỏ date để MyFin trả phiên mới nhất có sẵn. Giữ ngày của historicalMarket, các lần so sánh sau và nhóm nhiều snapshot. Hiện ngày yêu cầu và as_of thực tế trên dòng tool. Một phiên riêng lẻ chưa chứng minh diễn biến cả tuần.

### Tra số dư theo tài khoản trong chat local

Classifier local có thể dùng câu hỏi ngắn liền trước (tối đa 240 ký tự) ở nhóm số dư, thị trường hoặc otherTool để hiểu câu đính chính. Không đưa nội dung trả lời hay số dư từ MCP vào classifier. Khi model nhận diện yêu cầu số dư hoặc dư nợ thẻ, ứng dụng xin duyệt rồi gọi finance_overview một lần. Tên tài khoản trích từ câu hỏi chỉ dùng trong bộ nhớ để lọc bản ghi. Giữ dấu và đơn vị của số dư theo sổ. Không suy ra khoản đến hạn thanh toán từ số dư âm.

### Duyệt một lần trong chat

Chat chính dùng thẻ ngay trên ô nhập cho lượt cloud, đọc số dư MyFin, tạo nhắc việc và tool MCP cần xác nhận. Mỗi thẻ có mã riêng, chỉ giải quyết một lần. Tác vụ chờ bất đồng bộ, kiểm tra lại phiên và model trước khi gửi cloud. Nội dung xem trước chỉ nằm trong bộ nhớ của thẻ. Thẻ quyền của phiên Claude cố định vẫn dùng PermissionBroker.

### M8.6 · Phạm vi lịch sử của từng lượt

Mở rộng ngữ cảnh phân loại từ nhóm tài chính sang các lượt local đủ điều kiện. Chỉ dùng nhãn chủ đề và tối đa hai câu hỏi trước trong 240 ký tự, không dùng câu trả lời hoặc dữ liệu tool để phân loại. Khi Qwen xác nhận câu hỏi tiếp nối, app mới ghép lịch sử cho bước trả lời. Trường contextScope trong ModelRoute là tùy chọn để đọc được lịch sử SQLite cũ. App dừng ở đầu chủ đề, lượt lỗi, lượt chưa xong, nội dung đính kèm được đánh dấu tách riêng hoặc lượt cloud. Số dư trong sessionBalances không đi vào câu trả lời lưu trữ. Trace chỉ ghi phạm vi và số tin.

### M8.6 · Phân biệt thao tác và chủ đề

Classifier trả thêm operation trong cùng JSON. Khi chỉ viết lại câu trả lời vừa có, Auto giữ lượt ở local và dùng lịch sử, tránh truy vấn lại MCP. Truy vấn đổi khoảng ngày vẫn cần nguồn mới. Nhận xét hội thoại không cần mở nhóm otherTool.

### Sao lưu trước schema 5

Sau sqlite3_backup, chỉ chuyển bản sao sang journal_mode DELETE để đọc được bằng một tệp. Mở lại bản sao ở chế độ chỉ đọc và so phiên bản với nguồn trước khi bắt đầu migration. Database chính giữ WAL. Không thay đổi database đã ở phiên bản 5.

## M8.8 · Xác nhận ghi MyFin

Mỗi lượt chỉ được đề xuất một thay đổi riêng. Duyệt trong chat áp dụng cho đúng tool, cấu hình server và đối số đã hiển thị. DeskBuddy kiểm tra kết quả theo từng tool, trả xác nhận ngắn trực tiếp và không gửi phản hồi ghi cho model. Nếu mất phản hồi hoặc không khớp, dừng để kiểm tra sổ, tránh tự ghi lại.

Mặc định đổi danh mục chỉ áp dụng cho một giao dịch và không lưu quy tắc. Thiếu dry_run thì chỉ xem trước sao kê. Nhập thật có thể dùng Claude trong MyFin nên thẻ duyệt ghi rõ tác động và chế độ Chỉ local chặn nhập thật.

## M9 · Chạy script của skill cài ngoài

Chỉ skill có SKILL.md mới cung cấp script trong thư mục thực của skill hoặc scripts/ ngay dưới nó. Cho phép .py, .js, .mjs, .sh và .zsh. Không theo symlink của chính script. Khi có script, ưu tiên schema run_skill_script thay vì xếp hạng toàn bộ MCP. Model có thể yêu cầu mở rộng danh sách. Chỉ cho phép script là hành động duy nhất trong lượt, dùng đường dẫn và mảng đối số, không diễn giải chuỗi lệnh. Trong chat phải duyệt từng lần, kiểm tra lại SHA-256 của tệp chính ngay trước khi chạy.

Script dùng quyền của người dùng, có thể truy cập mạng, tệp, các thư viện và chương trình con. Không có sandbox riêng. Chỉ chạy mã đáng tin cậy. Không tự cài thư viện, không chuyển biến môi trường chứa khóa từ app. Chạy từ thư mục skill với PATH giới hạn, stdin đóng và bỏ stderr. Giới hạn tiến trình chính 120 giây, stdout 64 KiB và hiển thị tối đa 8.000 ký tự. Hủy hoặc quá hạn không hoàn tác thay đổi và không đảm bảo dừng tiến trình con. Mã 0 chưa chứng minh tệp đầu ra đúng. Kết quả văn bản vào chat trực tiếp, không tự chạy bước tiếp theo.

## M9 · Chuẩn bị đầu vào văn bản cho script
Một lần chạy có thể đề xuất inputText và inputFormat với đúng một đối số @input. Hỗ trợ một tài liệu UTF-8 tối đa 64 KiB. Model chọn định dạng trong danh sách cho phép, ứng dụng đặt tên tệp. Thẻ duyệt hiển thị cả nội dung và tham số. Sau khi duyệt ứng dụng thay @input bằng đường dẫn tạm riêng rồi dọn tệp đó khi lượt chạy kết thúc. Không xóa đệ quy thư mục chứa đầu ra của script. Đây không phải sandbox. Tài liệu có thể chứa nội dung động, chỉ duyệt nội dung và trình xử lý đáng tin cậy.

## Giảm tải cho Auto (14/12)

- Danh sách skill quét một lần và dùng lại 30 giây. Trước đây mỗi lượt có tool quét toàn bộ thư mục skill hai lần (phân loại và dựng catalog). Đổi cài đặt skill xóa cache ngay. Hỏi danh sách MCP thì quét lại.
- Classifier dùng đúng model của chế độ đang chạy. Chế độ Thinking không còn nạp thêm bản Instruct chỉ để phân loại.
- Mặc định giữ model là Cân bằng (nạp khi mở chat, giữ 15 phút) thay vì Sẵn sàng 30 phút. Ai đã chọn trong cài đặt vẫn giữ lựa chọn cũ.
- Mọi lượt local dùng chung OllamaClient.contextSize để Ollama không phải nạp lại model khi đổi num_ctx. Chọn model nhỏ hơn hay num_ctx thấp hơn theo kết quả `scripts/bench-models.py` ([BENCHMARK.md](BENCHMARK.md)).

## Giữ server MCP chạy sẵn cho lượt đọc (14/12, người dùng chọn)

Thay một phần M8.2. Trước đây mỗi lần gọi tool là một process mới: chạy chương trình, initialize, gọi, đóng.

- Tool chỉ đọc dùng chung một process cho mỗi server (`MCPReadPool`). Gồm: tool đọc của DeskBuddyMCP (`LocalCatalog.Entry.automatic`, `list_tasks`, `get_saved_calendar`), tool thị trường của MyFin (`marketRead`) và số dư `finance_overview`.
- Ghi vẫn như M8.2: mỗi lượt ghi có process riêng, mang mã thao tác riêng, không tự retry. Tool cần người dùng cho phép một lần cũng dùng process riêng.
- Sau mỗi lượt ghi MyFin, process đọc của server đó bị đóng, lượt đọc sau chạy process mới. Như vậy server có cache trong RAM cũng không trả số cũ.
- Process đọc tự đóng sau 5 phút không dùng, khi app thoát, khi cấu hình server đổi, và khi gặp lỗi kết nối hay quá thời gian. Giới hạn 4 MiB đầu vào tính cho từng lượt gọi.
- Process chết giữa hai lượt thì chạy lại một lần cho lượt đọc đó. Quá thời gian thì không chạy lại.
- Khám phá tool (`tools/list` cho catalog, cache 5 phút) và MarketBridge vẫn dùng phiên ngắn như cũ.

## Tự động Sonnet/Opus trong một phiên Claude (14/12, người dùng chọn)

Máy công ty đã gỡ model local nên bỏ hướng Ollama. Chế độ mới `claude-auto` (menu "Tự động · Sonnet/Opus") vẫn dùng phiên Claude cố định, chỉ đổi model theo từng lượt.

- `CloudAutoRouter` chọn bằng luật chữ, không gọi model nào nên không thêm thời gian chờ. Chat thường dùng Sonnet. Câu có cụm phân tích, đánh giá, so sánh, đầu tư, cổ phiếu, báo cáo tài chính, chỉ số như P/E, ROE, hoặc mã ba chữ đi với mua, bán, giá thì dùng Opus. Câu hỏi tiếp ngắn trong 10 phút sau lượt Opus vẫn ở Opus. `@opus` hoặc `@sonnet` ở đầu câu chọn tay cho lượt đó.
- Đổi model bằng `control_request` `set_model` qua stdin nên giữ nguyên lịch sử, MCP và session. Nếu bản `claude` trả lỗi, lượt đó chạy model cũ và từ lượt sau đổi bằng cách khởi động lại với `--resume`.
- Không có thẻ duyệt cloud như Auto cũ, vì đây vẫn là phiên Claude cố định người dùng đã chọn.
- Đang có lượt chạy dở thì giữ model cũ, lý do hiện trên nhãn lượt.

## Ẩn model local (14/12, người dùng yêu cầu)

Máy công ty đã gỡ model local, nên menu model và badge chỉ còn Tự động Sonnet/Opus, Haiku, Sonnet, Opus, Fable. Các mục Ollama, Auto cũ và Chỉ local bị ẩn sau cờ `deskbuddy.local.enabled` (mặc định tắt). Ai còn lưu chế độ local thì app tự dùng Tự động Sonnet/Opus. Code local vẫn giữ để bật lại khi cần.

## Não cá nhân mang đi được (14/12, người dùng yêu cầu)

Người dùng muốn giữ tính cách và trí nhớ cá nhân của pet, lưu trên máy, khi đổi máy thì mang theo dùng được ngay. `BrainStore` giữ hai file Markdown trong `~/.deskbuddy/brain`: `personality.md` (cách xưng hô, giọng) và `memory.md` (điều anh dặn nhớ). Cả hai được nối vào system prompt mỗi lần bộ não khởi động, và bộ não được dặn ghi vào đó khi anh bảo nhớ, không ghi dữ liệu công việc (Teams, họp, thông tin công ty, mật khẩu). Menu "Não cá nhân" có Mở thư mục, Xuất ra .zip và Nhập từ .zip. Khi nhập, não cũ được giữ trong `brain-backup-<thời gian>` rồi bộ não khởi động lại. Lịch sử phiên Claude không mang theo, vì trên máy mới thường là tài khoản Claude khác.

## Chat thường dùng Haiku, trace cho mọi chế độ (14/12, người dùng yêu cầu)

Chế độ Tự động đổi thành Haiku/Opus vì Haiku nhanh và rẻ hơn nhiều. Chat thường dùng Haiku, câu phân tích vẫn qua Opus như cũ. `@sonnet` vẫn chọn tay được, thêm `@haiku`.

Developer → "Trace chat (model từng lượt)" giờ ghi cả lượt cloud, không chỉ lượt local: model chọn, lý do, cách đổi model (`set_model` hay khởi động lại), claude có nhận không, model thật trong câu trả lời, thời gian chờ chữ đầu và tổng. Chỉ giữ trong bộ nhớ, không lưu nội dung chat.

## Chặn cron của Claude trong bộ não (14/12, người dùng yêu cầu)

`CronCreate`, `CronDelete`, `CronList` vào `disallowedTools`. Job cron của claude chỉ sống trong process đang chạy, mất mỗi lần app khởi động lại bộ não, và khi bắn thì thành lượt không do người dùng gửi. Prompt hệ thống dặn nhắc việc và việc định kỳ đi qua `add_task` (deadline và `reminder_rule` cho việc một lần, `recurrence` cho việc lặp), không dùng crontab, launchd hay vòng sleep trong Bash.

## Nút "Hỏi mình?" lúc họp (14/12, người dùng yêu cầu)

Thanh họp có thêm nút "Hỏi mình?" cạnh Catch up, phím tắt ⌘⇧J. Bấm thì app tự đọc 5 phút phụ đề gần nhất (có tên người nói) trong SQLite rồi gửi một lượt cho phiên Haiku riêng (`MeetingQuestion`): mở sẵn khi bắt đầu ghi, tắt khi họp xong, không MCP, không tool, không lưu phiên, tự mở lại sau 12 lượt. Haiku chỉ ra câu hỏi hoặc mối lo gần nhất chưa ai giải quyết, không cần hỏi đích danh người dùng (người dùng yêu cầu 14/12), có ghi là "hỏi anh" (nhận theo `NSFullUserName()`) hay "chung", kèm nguyên văn, bối cảnh 2 đến 3 dòng, và gợi ý trả lời.

Kết quả hiện chung khung chat như một lượt bình thường. Phiên chính không thấy lượt này trong lịch sử của nó, nên câu kế tiếp của người dùng (trong 15 phút) gửi kèm câu trả lời đó, bọc trong `[meeting-question-context]`, và bong bóng không hiện phần này. Trace developer ghi cả lượt này.

## 14/12 · Auto do Haiku quyết định

[Checklist Buddy](BUDDY-PROGRESS.md) thay thế cơ chế dò từ khóa, giữ Opus và đính kèm tự động câu trả lời Hỏi mình? ở các mục trước. Auto dùng một lượt Haiku bình thường. Chỉ khi nhận tín hiệu chuyển trước tool mới gửi lượt tiếp trong cùng phiên cho Opus. Kiểm tra model thực trong trace vì set_model có thể bị CLI từ chối.

## Thiết bị nói qua socket voice.* (18/12, người dùng yêu cầu)

Người dùng muốn một thiết bị bên ngoài (loa có mic, màn hình nhỏ) làm "thân xác" cho pet: bấm nút nói, nghe trả lời. Phần nghe, đọc tiếng và nói chuyện với thiết bị nằm trong một app cầu riêng, cài như extension (`mcp.json` + `prompt.md`). DeskBuddy chỉ mở cửa cho nó dùng chung phiên chat:

- `voice.ask {text, source?}` → `{turn}`. Gửi một lượt vào đúng phiên bộ não đang chạy, nên vẫn có Teams, task, lịch, extension và chế độ Tự động. Khung chat hiện lượt với dấu 🎙. Lượt gửi đi kèm một câu dặn trả lời ngắn, nói được, không markdown. Bộ não đang có lượt dở thì trả `brain_busy`, chế độ local thì `local_mode`. Không xếp hàng, để thiết bị báo bận ngay.
- `voice.turn {turn}` → `{text, done, failed, waiting_permission}`. App cầu hỏi lại vài trăm ms một lần và đọc dần từng câu đã xong. `waiting_permission` báo đang có thẻ xin quyền trong chat để thiết bị nhắc người dùng nhìn máy. Không chờ dài trên socket vì mỗi kết nối chỉ một request và lượt Opus có thể lâu.
- Chỉ giữ 20 lượt gần nhất trong RAM. Không ghi âm thanh, không lưu gì thêm ngoài lịch sử chat sẵn có.
- Cả hai handler chạy trên waitQueue rồi `DispatchQueue.main.sync` để đọc/ghi `BrainSession`, không đụng AX queue.

## 19/12 · Đèn BusyLight qua Bluetooth

- DeskBuddy đẩy **mood đang hiển thị** (không tự tính lại) xuống đèn ESP32-C3 qua BLE: `noSession`/`idle` → xanh, `working`/`error` → đỏ, `attention` → đỏ nháy. Code: `BusyLightLink.swift`; firmware và hướng dẫn lắp: `hardware/busylight/`.
- **Mặc định tắt**, bật trong menu. Chỉ tạo `CBCentralManager` khi đã bật, để máy không có đèn không bị hỏi quyền Bluetooth. `NSBluetoothAlwaysUsageDescription` có trong `scripts/build-app.sh`.
- Giao thức: service `6F1C0001-…`, characteristic `6F1C0002-…`, byte 0 = 0/1/2/3 (rảnh/bận/chờ/tắt). Gửi khi đổi và mỗi 10 giây làm heartbeat; firmware 45 giây không nghe gì thì về chế độ "chưa nối".
