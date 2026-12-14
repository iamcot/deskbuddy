# Buddy trên Claude CLI

14/12/2026 · Checklist triển khai. Các mục đã đánh dấu vẫn cần xác nhận trên Mac.
M5-PLAN và M5-PROGRESS là tài liệu lịch sử cho Ollama.

## Auto
- [x] Haiku xử lý trực tiếp hoặc yêu cầu chuyển Opus trước tool. Bỏ dò từ khóa và thời gian giữ Opus. Giữ thẻ chọn tay.
- [x] Tiếp tục cùng phiên, cùng bong bóng, tối đa một lần. Bỏ chỉ thị nội bộ khi nạp transcript.
- [x] Haiku chọn đúng 6/6 câu giả lập trên Mac với `python3 scripts/eval-cloud-auto.py --live`. Bài này chỉ đo quyết định đầu, chưa đo đổi model.
- [ ] Trên Mac kiểm tra trace model thực tế, thời gian có chữ đầu và tổng thời gian. Thử chat → đầu tư → hỏi tiếp → đổi chủ đề, ảnh, @haiku và @opus, CLI từ chối set_model, khởi động lại.
- [ ] Kiểm tra một lần ghi giả lập chỉ có một lượt duyệt và một lần chạy. Đo chi phí từng model và thêm phản hồi chọn sai.

## Bộ nhớ và trợ lý
- [x] Hướng dẫn model chỉ lưu thay đổi khi được yêu cầu, đối chiếu bản hiện tại, thay thông tin cũ và hỗ trợ quên. Đây là hướng dẫn prompt.
- [x] Menu bản nháp để xem bộ nhớ, chuẩn bị họp, tổng hợp cam kết, lịch ngày, việc chờ phản hồi và standup.
- [x] Chuyển ngữ cảnh Hỏi mình? sang chèn thủ công trong 15 phút.
- [x] MCP propose_memory_change hiển thị dòng thay đổi và chờ duyệt trong chat tối đa 120 giây. Menu bản nháp cho hoàn tác 10 thay đổi gần nhất trong RAM, xóa lịch sử khi nhập não hoặc thoát app.
- [ ] Trên Mac thử thêm, sửa, hủy và hoàn tác sở thích giả. Kiểm tra xung đột khi sửa tay trong lúc chờ. Quy tắc Edit/Write không cô lập Bash. Lệnh quên chỉ sửa file, không xóa transcript hay bản sao lưu.
- [ ] Dùng lịch và transcript giả để kiểm tra ngày, nguồn, cuộc họp hủy, trách nhiệm và việc trùng.
- [x] Cài đặt → Trợ lý chủ động · Claude. Chỉ bật trong phạm vi dữ liệu được phép. Các lượt tự động dùng Claude CLI và tránh DND.
- [x] Chuẩn bị họp tùy chọn từ lịch đã lưu trong 15 phút tới. Gộp lịch trùng giờ, lưu dấu từng sự kiện. Nhắc lịch thường vẫn độc lập.
- [x] Sau họp giữ mặc định tổng hợp và lưu inbox. Thẻ trong chat cho chọn thêm task hoặc bỏ qua. Hạn dạng chữ lưu ở ghi chú, không tự hẹn giờ. Hàng đợi chờ xử lý và thẻ chỉ nằm trong RAM. Dùng Summary để tải lại đề xuất đang mở.
- [x] Brief mặc định khi mở chat lần đầu hoặc từ 08:30 đến trước 12:00 ngày làm việc nếu có lịch hoặc task. Follow-up tùy chọn từ 15:00 đến trước 17:30 ngày làm việc dựa vào task và action từ 7 ngày trước tới hôm nay. Chỉ soạn nháp.
- [x] SQLite giả lập xác nhận lọc đúng cuộc họp, việc của mình và chống lặp sau khi liên kết task.
- [ ] Xác nhận trên Mac với Claude CLI thật, kiểm tra DND, thẻ duyệt, chuyển ngày và chi phí.
- [ ] Thử push-to-talk và phản ứng của pet sau khi hoàn thành việc.
