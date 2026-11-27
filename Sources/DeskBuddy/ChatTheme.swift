import SwiftUI

/// Bảng màu khung chat — tông vàng kem ấm lấy từ iTerm của người dùng
/// (Background Dark ~ #FAF8F3). Tập trung một chỗ để đổi dễ.
enum ChatTheme {
    /// Nền chính của khung chat (vàng kem).
    static let background = Color(red: 0.980, green: 0.973, blue: 0.953)
    /// Nền header (đậm hơn nền một chút).
    static let headerBackground = Color(red: 0.965, green: 0.953, blue: 0.925)
    /// Chữ chính (nâu-đen ấm).
    static let foreground = Color(red: 0.18, green: 0.17, blue: 0.16)
    /// Chữ phụ.
    static let secondary = Color(red: 0.45, green: 0.42, blue: 0.38)
    /// Bong bóng tin người dùng (hơi đậm hơn nền).
    static let userBubble = Color(red: 0.92, green: 0.90, blue: 0.86)
    /// Nền khối tool-calls.
    static let toolBlock = Color(red: 0.0, green: 0.0, blue: 0.0).opacity(0.05)
    /// Đường kẻ ngăn.
    static let divider = Color(red: 0.0, green: 0.0, blue: 0.0).opacity(0.08)
}
