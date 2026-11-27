import Foundation

/// Tên hiển thị của app trên UI (menu bar, bubble, popover...).
/// Đổi đúng một chỗ này là đổi tên hiện ra cho người dùng — không ảnh hưởng
/// tên kỹ thuật (module Swift, bundle id, thư mục dữ liệu ~/.deskbuddy/).
///
/// Sau này có thể cho người dùng tự đặt: đọc UserDefaults, fallback về mặc định.
enum Branding {
    static let defaultDisplayName = "Cotlet"

    private static let key = "deskbuddy.displayName"

    /// Tên hiển thị hiện tại (user có thể đã đổi), fallback mặc định.
    static var displayName: String {
        let custom = UserDefaults.standard.string(forKey: key)
        if let custom, !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return custom
        }
        return defaultDisplayName
    }

    static func setDisplayName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }
}
