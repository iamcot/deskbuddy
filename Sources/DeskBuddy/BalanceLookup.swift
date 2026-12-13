import Foundation

enum BalanceLookup {
    static let skill = "myfin-lookup"
    static let unavailable = "Chưa xác minh được số dư. Kiểm tra cấu hình MyFin hoặc thử @myfin."
}

extension BalanceLookup {
    static func matches(_ name: String, account: String) -> Bool {
        func normalized(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
                .filter { $0.isLetter || $0.isNumber }
        }
        let target = normalized(account)
        return target.count >= 2 && normalized(name).contains(target)
    }
}
