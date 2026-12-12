# Cotlet trên M5 Pro 48 GB

[Checklist triển khai](M5-PROGRESS.md) · 12/12/2026

Giữ một cửa sổ chat và một danh tính Cotlet. MacBook giữ SQLite, quyền AX, MCP, lịch và dữ liệu họp. Claude vẫn là mặc định cho tới khi đo được chất lượng local. Ưu tiên một luồng chạy thử độc lập để đo trên M5 trước khi thay BrainSession. iMac, đồng bộ DB, Codex và fine-tuning nằm ngoài đợt này.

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
