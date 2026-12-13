import Foundation

enum BalanceLookup {
    static let skill = "myfin-lookup"
    static let unavailable = "Chưa xác minh được số dư. Kiểm tra cấu hình MyFin hoặc thử @myfin."

    // A routing hint, never permission to start an extension.
    static func matches(_ text: String) -> Bool {
        let normalized = text.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                      locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        let words = " " + normalized + " "
        func has(_ phrases: [String]) -> Bool {
            phrases.contains { words.contains(" " + $0 + " ") }
        }
        if has(["la gi", "nghia la", "giai thich", "cach xem", "huong dan", "vi du",
                "dung tra", "khong tra", "khong can", "nhac", "tao task", "chuyen tien",
                "dich", "what is a", "explain", "how to"]) { return false }
        if has(["so du", "my balance", "my account balance", "bank balance"]) { return true }
        let account = has(["tai khoan", "ngan hang", "bank", "myfin", "vi", "the atm"])
        let amount = has(["bao nhieu", "nhieu tien", "may dong", "bao tien", "bn tien", "du nhieu"])
        return amount && (account || (has(["con", "du"]) && has(["tien", "dong", "du"])))
    }
}
