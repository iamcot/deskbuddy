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

    // MARK: - Code block / diff
    /// Nền khối code (hơi tối hơn nền, kiểu giấy kẻ).
    static let codeBackground = Color(red: 0.945, green: 0.933, blue: 0.903)
    /// Dòng diff thêm (+): nền xanh nhạt, CHỮ xanh lá tươi (kiểu iTerm).
    static let diffAddBg = Color(red: 0.42, green: 0.82, blue: 0.35).opacity(0.13)
    static let diffAddFg = Color(red: 0.18, green: 0.62, blue: 0.24)
    /// Dòng diff bớt (-): nền đỏ nhạt, CHỮ đỏ tươi.
    static let diffDelBg = Color(red: 0.95, green: 0.35, blue: 0.33).opacity(0.11)
    static let diffDelFg = Color(red: 0.84, green: 0.25, blue: 0.22)
    /// Dòng hunk header (@@) / meta: xám.
    static let diffMeta = Color(red: 0.45, green: 0.42, blue: 0.38)
}
