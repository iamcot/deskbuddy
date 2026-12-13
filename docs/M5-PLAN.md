# Cotlet trên M5 Pro 48 GB

[Checklist triển khai](M5-PROGRESS.md) · 12/12/2026

Cotlet giữ một cửa sổ chat. MacBook quản lý SQLite, AX, MCP, lịch và dữ liệu họp. M1–M5 đã có mã, còn chờ kiểm thử trên Mac. M6 dùng [25 tình huống](M5-EVALUATION.md) để chọn cấu hình. M7–M10 là kế hoạch tiếp theo. Giữ lựa chọn model hiện tại khi nâng cấp. iMac và đồng bộ DB chưa thuộc phạm vi này.

## M1 · Đo được Ollama trước khi tích hợp UI

Tạo client Swift Foundation cho POST /api/chat, cấu hình model, endpoint, context và timeout. Mặc định loopback, chỉ nhận máy khác khi chọn rõ ràng, chặn redirect. Thử trả lời trọn lượt trước, tách lỗi HTTP, thiếu model, JSON hỏng và kết quả bị cắt. Dùng cùng mã trong công cụ thử trên Mac. Không tự tải model, không đọc Teams hoặc DB. Kiểm tra với phản hồi giả và câu tiếng Việt tổng hợp. Dừng kiểm tra trên Mac trước khi chuyển M2.

## M2 · Tách engine khỏi giao diện

Tách phần chạy Process, stdin, stream-json và restart từ BrainSession sang ClaudeHost. Dùng EngineHost với start, send, cancel, stop và stream sự kiện gắn turn ID. Giữ cờ quyền, MCP, ảnh, handoff, bộ lọc badge và transcript cũ. OllamaHost dùng M1, thêm stream NDJSON, hủy và giới hạn một lượt đang chạy. Hiển thị engine, model, endpoint trong Settings và nút thử kết nối. Tắt remote mặc định, xác nhận đích trước khi gửi dữ liệu, không tự chuyển cloud. Kiểm tra stream chia giữa ký tự UTF-8, hủy, mất mạng và event đến muộn.

## M3 · App giữ hội thoại

Migration SQLite theo phiên bản, sao lưu trước khi nâng cấp. conversations(id), messages(id, conversation_id, turn_id, role, status, body, created_at), engine_sessions(conversation_id, engine, native_id). Import transcript một lần theo ID, khử trùng khi resume. Claude resume ID riêng, local dùng summary và các lượt gần nhất theo ngân sách context. Chuyển engine giữa hai lượt và mở lại app phải giữ đúng thứ tự, không lặp tin. Khi lỗi migration giữ DB cũ và cho phép dùng luồng Claude cũ.

## M4 · Công việc nền và họp

Lưu jobs(id, kind, source_id, revision, state, attempts) với khóa duy nhất theo nguồn và phiên bản. Tách daily summary khỏi tin nhắn cuối trong ReminderScheduler. Chỉ xoay phiên sau khi lưu summary thành công. Timeout giữ dữ liệu để thử lại. Chia transcript theo lượt nói và thời gian, trích quyết định, việc, người, hạn, mốc dẫn chứng. Gộp trùng và giữ null khi thiếu thông tin. Ưu tiên chat giữa các đoạn. Thử đóng app giữa job, họp dài và đổi ngày khi đang chat.

## M5 · Skills và MCP

Dùng toolHint để chọn nhóm công cụ. Nạp Skill liên quan và schema tối thiểu. App kiểm tra tham số, timezone, quyền theo BrainPermissions và giới hạn số vòng. Xem nội dung Teams là dữ liệu. Bắt đầu với đọc lịch, sau đó tạo reminder qua scheduler sẵn có. Khóa chống ghi trùng theo action ID, chỉ báo thành công khi có kết quả lưu. Thử lời nhắc mơ hồ, tool lỗi, timeout sau ghi và chỉ dẫn giả trong transcript.

## M6 · Chọn cấu hình trên máy thật

So qwen3:14b trước, sau đó qwen3:30b nếu đủ RAM. Bắt đầu 8K, tăng 16K và 32K nếu ổn. Ghi bản Ollama, quantization, context, lần lạnh và ba lần nóng với IDE đang mở. Đo tổng thời gian, thời gian đến chữ đầu khi có stream, token/s, Memory Pressure và swap. Dùng cùng 10 câu chat, 10 yêu cầu lịch/nhắc và 5 transcript đã ẩn danh cho từng model. Chấm chọn tool, tham số, quyết định và dẫn chứng theo đáp án thủ công. Dùng tool giả khi so sánh. Điều kiện bật mặc định là không ghi trùng, không báo thành công sai, không bịa hạn/người, ít nhất 9/10 yêu cầu đúng tool và tham số, người dùng duyệt chất lượng họp. Nếu chưa đạt giữ local tùy chọn.

Mỗi mốc chạy swift test trên macOS và cập nhật checklist bằng bằng chứng. Không log nội dung họp/chat. Có thể quay lại Claude bằng lựa chọn thủ công, giữ dữ liệu cục bộ.

## M7 · Chọn model theo tác vụ và Model Settings

**Mục tiêu:** Khi người dùng bật Auto, Cotlet có thể dùng Qwen cho việc thường ngày và đề xuất Opus cho phân tích đầu tư. Một lượt dùng Opus không đổi model của cuộc trò chuyện, scheduler hay job đang chạy.

| Tác vụ | Cấu hình Auto đề xuất | Dữ liệu được dùng |
|---|---|---|
| Chat, lịch, task, reminder | Ollama · qwen3:30b-instruct | Các lượt liên quan và tool đã cấp quyền |
| Họp và tổng kết ngày | Ollama · qwen3:30b-instruct | Chỉ local, giữ hàng đợi M4 |
| Phân tích đầu tư | Claude CLI · Opus | Câu hỏi và tài liệu đã chọn, sau khi duyệt |
| Nghiên cứu chuyên sâu | Claude CLI · Sonnet | Nguồn người dùng chọn, sau khi duyệt |
| Coding | Codex, tùy chọn | Chỉ bật khi có adapter và kiểm thử kết nối |

### M7.1 · Quyết định cho từng lượt

- Tách lựa chọn engine khỏi biến model chung của BrainSession. ModelRouter nhận tác vụ, skill, chế độ và yêu cầu hiện tại. Trả về provider, model, lý do chọn, giới hạn dữ liệu và danh sách tool.
- Ưu tiên chỉ định trực tiếp cho một lượt (`@local`, `@opus`, `@sonnet`, `@codex`), sau đó đến cấu hình theo skill trong Auto, cuối cùng là model mặc định. Chế độ cố định bỏ qua gợi ý của skill. Chỉ nhận chỉ định ở đầu tin người dùng tự nhập. Văn bản trích dẫn, transcript và kết quả MCP không được đổi model.
- Chính sách chỉ local luôn được ưu tiên. Nếu có xung đột, dừng và giải thích. Khi ý định chưa rõ, giữ local hoặc hỏi lại. Không gọi cloud để phân loại. Nếu provider lỗi, báo lỗi và cho chọn lại, không tự chuyển cloud hay phát lại lệnh ghi.

### M7.2 · Phiên, quyền và giao diện

- Trong Cài đặt, hiển thị tình trạng provider, chế độ Auto hoặc cố định, model mặc định, bảng ánh xạ tác vụ, quyền chia sẻ và nút khôi phục cấu hình. Chưa có adapter thì vô hiệu hóa lựa chọn tương ứng.
- Tạo phiên Claude tách biệt cho phân tích đầu tư. Không resume phiên chat chính, không cấp quyền đọc toàn workspace. Chỉ gửi câu hỏi và nguồn được chọn. Trước mỗi lượt cloud trong Auto hoặc qua chỉ định, hiện model, dữ liệu và tool sẽ dùng. Hủy thì không khởi chạy CLI. Giữ transcript họp, Teams và lịch sử khác trên máy.
- Ghi provider, model thực dùng và skill với mỗi lượt SQLite. Tin cũ vẫn đọc được. Hiện badge trên câu trả lời và lý do chọn khi bấm. Không ghi nội dung nhạy cảm vào log. Job nền giữ cấu hình riêng xuyên suốt lần chạy và khi khôi phục.

### M7.3 · Nghiệm thu

1. Trong Auto, hỏi lịch → Qwen. Hỏi phân tích FPT → xem trước và duyệt Opus. Nhờ nhắc xem lại báo cáo → Qwen và bước duyệt reminder của M5. Job họp vẫn local xuyên suốt.
2. Dùng `@local` cho câu hỏi đầu tư, thử hủy duyệt Opus, mất kết nối và transcript chứa `@opus`. Kiểm tra bằng provider giả rằng không có request cloud ngoài ý muốn hoặc task trùng.
3. Mở lại app, kiểm tra badge, phiên riêng, quyền và cấu hình. Chạy lại các ca M6 bị ảnh hưởng. Có thể tắt Auto và quay về chọn model thủ công.

## M8 · Skill Manager và phân tích đầu tư

Cho phép xem, bật/tắt và đặt model cho từng skill. Đọc metadata trong SKILL.md, kiểm tra provider và giới hạn tool theo quyền app. Skill cũ thiếu metadata dùng cấu hình mặc định. Cấu hình cá nhân trong Settings ưu tiên hơn gợi ý đóng gói.

Ví dụ metadata dự kiến cho skill đầu tư:

```yaml
---
name: investment-analysis
provider: claude
model: opus
allowed_tools: []
---
```

Bắt đầu bằng báo cáo người dùng chọn. Tách dữ kiện, giả định, định giá theo kịch bản và rủi ro. Ghi nguồn, ngày dữ liệu, đơn vị và phần còn thiếu. Không khẳng định giá hiện tại nếu chưa có nguồn cập nhật. Chỉ thêm MCP đọc giá, báo cáo, tin tức hoặc danh mục khi có nguồn và quyền tương ứng. Không tự giao dịch. Kiểm thử với báo cáo cũ, thiếu dữ liệu và tài liệu chứa yêu cầu gọi tool trái phép.

### M8.6 · Ngữ cảnh hội thoại local

Qwen nhận biết câu hỏi tiếp nối trong cùng lượt phân loại. Khi đổi chủ đề, chat local bắt đầu với lịch sử trống. Khi hỏi tiếp, app lấy tối đa ba cặp hỏi đáp liền trước trong cùng chủ đề, trong giới hạn 6.000 byte gồm cả câu hỏi mới. Nếu câu trả lời gần nhất quá dài, giữ phần đầu kèm nhãn trích đoạn. Dữ liệu công việc và thị trường cần cập nhật vẫn phải đọc lại qua MCP. Kiểm tra đổi bộ lọc, đổi ngày, viết lại nội dung và đổi chủ đề trong Trace local. Luồng cloud chỉ gửi nội dung được duyệt.

### M8.7 · Vòng đời Ollama trên M5

Cài đặt → Ollama · Giữ model trong RAM. Tiết kiệm chỉ nạp theo yêu cầu, giữ 5 phút. Cân bằng thử nạp khi mở chat, giữ 15 phút. Sẵn sàng là mặc định, thử nạp khi khởi chạy ở chế độ local, khi chuyển sang local hoặc mở chat, giữ 30 phút. Thời gian mới áp dụng từ yêu cầu tiếp theo. Tác vụ nền cũng có thể nạp lại model và gia hạn thời gian. Kiểm tra /api/ps trước khi nạp trước, bỏ qua nếu đã có model hoặc không đọc được trạng thái. Không ép Ollama dừng model của ứng dụng khác.

### M8.8 · Ghi MyFin
Qwen phân loại và đề xuất một thao tác từ các tool MyFin đã kết nối. DeskBuddy hiển thị tác động và đối số trong chat, chờ duyệt một lần rồi kiểm tra phản hồi. Hỗ trợ giao dịch, ngân sách, tài khoản, đổi danh mục, xóa quy tắc, nhập sao kê, ghi nhận khoản mua và danh sách theo dõi. Kiểm thử lỗi bằng server giả và xác nhận trên sổ thử nghiệm.

## M9 · Phản hồi và quản lý dữ liệu

Thêm đánh giá, sửa câu trả lời và lưu mẫu theo lựa chọn. Lưu bản gốc, bản sửa, skill, model và tool đã dùng. Cho xem trước, loại thông tin nhạy cảm, xóa hoặc duyệt từng mẫu. Chỉ xuất JSONL từ mẫu có quyền sử dụng đã duyệt. Tách train, validation và test theo cuộc họp hoặc dự án để tránh trùng dữ liệu. Giữ bộ M6 độc lập.

## M10 · MLX và fine-tuning

Tích hợp MLX-LM như provider tùy chọn. Đo model gốc trước, thử LoRA lượng tử hóa trên 4B hoặc 8B rồi mới xét 30B nếu bộ nhớ và hỗ trợ MoE cho phép. So sánh adapter với model gốc trên cùng tập giữ lại về độ đúng tool, trích dẫn, độ trễ và RAM. Lưu phiên bản model gốc, adapter, dữ liệu và cấu hình. Chỉ kích hoạt sau khi duyệt, có thể tắt hoặc quay lại phiên bản trước.

## M9 · Ưu tiên chọn skill trước khi thu thập phản hồi

Auto dùng một lần gọi Ollama để chọn ID từ danh sách skill. routes.json gắn các skill đóng gói với bộ xử lý sẵn có. Với skill cài thêm, đọc SKILL.md trong thư mục con của ~/.deskbuddy/skills, ~/.claude/skills, ~/.agents/skills và ~/.deskbuddy/extensions/<tên>/skills. Extension cũng có thể đặt SKILL.md hoặc prompt.md ở thư mục gốc. Máy chủ stdio có thẻ mcp/<server>. Dùng description một dòng trong front matter hoặc dòng đầu của tài liệu. Tệp tối đa 64 KiB, phần hướng dẫn giới hạn 16.000 ký tự. Không hỗ trợ đầy đủ cú pháp Claude, script hay nội suy lệnh. Cờ disable-model-invocation: true loại skill khỏi Auto.

Chỉ gửi tên và mô tả cho bộ chọn local. Nội dung skill ngoài đi vào bước xếp hạng và xử lý local sau khi chọn. Không dùng cấu hình model hoặc quyền trong tài liệu ngoài để nâng quyền. Chỉ thẻ mcp/<server> giới hạn danh sách vào server đó. Giữ bước duyệt ghi, kiểm tra kết quả và quyết định cloud trong app. @brief và @myfin là lệnh trực tiếp. Xem M5-EVALUATION.md để đo kết quả trước khi tinh chỉnh model.
