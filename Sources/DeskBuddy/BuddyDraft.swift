/// User-editable requests. The model selects skills and tools after the user sends.
enum BuddyDraft: String, CaseIterable {
    case memory = "Xem lại bộ nhớ"
    case prep = "Chuẩn bị cuộc họp"
    case actions = "Việc sau cuộc họp"
    case today = "Tóm tắt hôm nay"
    case follow = "Việc chờ phản hồi"
    case wrap = "Nháp standup"

    var prompt: String {
        let task: String
        switch self {
        case .memory:
            return "Đọc memory.md và personality.md. Tóm tắt sở thích đã lưu, chỉ ra mục trùng hoặc mâu thuẫn và đề xuất cách sửa. Chưa thay đổi gì."
        case .prep:
            task = "Tra lịch đã lưu để tìm cuộc họp sắp tới, bỏ lịch hủy. Nêu giờ, mục tiêu và các điểm còn mở từ lần họp liên quan gần nhất. Tách đề xuất chuẩn bị khỏi thông tin đã xác nhận."
        case .actions:
            task = "Xem transcript cuộc họp vừa kết thúc. Liệt kê cam kết, người nhận, hạn và mốc thời gian làm bằng chứng. Tách riêng việc giao cho tôi, đối chiếu task đang mở để tránh trùng."
        case .today:
            task = "Tóm tắt trong một màn hình lịch hôm nay theo giờ địa phương, việc đang mở đến hạn hoặc quá hạn và ba ưu tiên. Bỏ lịch hủy và việc đã bỏ qua."
        case .follow:
            task = "Từ các task đang mở và ghi chú đã lưu, tìm việc tôi đang chờ phản hồi. Ghi lần cập nhật gần nhất và đề xuất lời nhắc. Phân biệt chưa có dữ liệu với chưa được trả lời."
        case .wrap:
            task = "Soạn standup ngắn từ task, phiên làm việc và commit hôm nay trong các repo đã chọn. Tách phần hoàn thành, còn dở và vướng mắc."
        }
        return task + " Chỉ đọc, không ghi hay gửi gì. Dẫn nguồn và ngày. Nếu thiếu dữ liệu hoặc chưa rõ cuộc họp thì nói rõ hoặc hỏi lại."
    }
}
