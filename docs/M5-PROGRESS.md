# Tiến độ Cotlet local

[Kế hoạch và tiêu chí nghiệm thu](M5-PLAN.md) · Chỉ đánh dấu phần đã thực hiện.

## M1 · Ollama độc lập
- [ ] Client Swift, endpoint local và remote tùy chọn
- [ ] Test phản hồi, lỗi và bảo vệ endpoint
- [ ] Công cụ thử tiếng Việt dùng chung client
- [ ] Chạy swift test và thử model thật trên M5

## M2 · Engine
- [ ] EngineHost và ClaudeHost giữ tương thích phiên cũ
- [ ] OllamaHost streaming, hủy và hàng đợi
- [ ] Settings, chọn endpoint và xác nhận remote
- [ ] Kiểm thử hồi quy trên Mac

## M3 · Session
- [ ] Migration, backup, import transcript
- [ ] Dựng context, đổi engine, resume
- [ ] Kiểm tra restart, trùng tin và rollback

## M4 · Job
- [ ] Queue bền vững, ưu tiên chat, phục hồi
- [ ] Summary độc lập và đổi ngày an toàn
- [ ] Phân tích họp theo đoạn kèm dẫn chứng
- [ ] Thử timeout, restart và họp dài

## M5 · Skills và MCP
- [ ] Chọn skill, schema, thực thi tool đọc
- [ ] Kiểm quyền, xác thực hạn và chống ghi trùng
- [ ] Thử lỗi công cụ và dữ liệu gây nhiễu

## M6 · Đánh giá
- [ ] Chuẩn bị 25 tình huống và đáp án
- [ ] So 14B và 30B trên M5, ghi số đo
- [ ] Duyệt model mặc định và thử quay về Claude
