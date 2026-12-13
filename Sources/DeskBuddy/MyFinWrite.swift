import Foundation
import CoreFoundation

/// MyFin mutations have different receipts. Never feed raw ledger responses back to the model.
enum MyFinWrite: String, CaseIterable {
    case transaction = "add_transaction"
    case budget = "set_budget"
    case account = "add_account"
    case statement = "import_statement"
    case recategorize = "recategorize_transaction"
    case deleteRule = "delete_category_rule"
    case purchase = "record_budget_purchase"
    case watchlist = "manage_watchlist"

    enum Failure: Error { case invalid, rejected, uncertain }

    static func operation(_ id: MCPToolID) -> Self? {
        id.server == "myfin" ? Self(rawValue: id.name) : nil
    }

    struct Proposal {
        let title: String
        let detail: String
        let payload: Data
        let previewOnly: Bool
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let exact = Int64(exactly: n.doubleValue), exact >= 0, exact <= 9_007_199_254_740_991 else { return nil }
        return exact
    }

    private static func flag(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func amount(_ value: Any?) -> Int64? {
        if let n = integer(value) { return n }
        guard let raw = value as? String else { return nil }
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = text.hasSuffix("k") ? String(text.dropLast()) : text
        guard let number = Int64(digits), number >= 0, number <= 9_007_199_254_740 else { return nil }
        return text.hasSuffix("k") ? number * 1000 : number
    }

    func prepare(_ args: [String:Any]) throws -> Proposal {
        var values = args.filter { !($0.value is NSNull) }
        let title: String
        let detail: String
        var previewOnly = false
        func required(_ key: String) throws -> String {
            guard let text = values[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.invalid }
            return text
        }
        func positive(_ key: String) throws -> Int64 {
            guard let n = Self.amount(values[key]), n > 0 else { throw Failure.invalid }
            return n
        }
        func formatted(_ n: Int64) -> String { n.formatted(.number.locale(Locale(identifier: "vi_VN"))) + " ₫" }
        func boolean(_ key: String, default fallback: Bool) throws -> Bool {
            guard let value = values[key] else { return fallback }
            guard let flag = Self.flag(value) else { throw Failure.invalid }
            return flag
        }
        switch self {
        case .transaction:
            let n = try positive("amount")
            values["amount"] = n
            let kind: String
            if values["kind"] != nil { kind = try required("kind") }
            else { kind = values["to_account"] == nil ? "expense" : "transfer" }
            guard values["to_account"] == nil || kind == "transfer" else { throw Failure.invalid }
            guard ["expense","income","transfer"].contains(kind) else { throw Failure.invalid }
            values["kind"] = kind
            if kind == "transfer" {
                _ = try required("account")
                _ = try required("to_account")
            }
            let label = kind == "transfer" ? "Chuyển nội bộ" : (kind == "income" ? "Thu" : "Chi")
            title = label + " · " + formatted(n)
            detail = "Chỉ ghi sổ, không chuyển tiền thật. Nếu thiếu thông tin, MyFin dùng tài khoản mặc định, ngày hôm nay và tự phân loại."
        case .budget:
            _ = try required("category")
            let n = try positive("amount")
            values["amount"] = n
            title = "Đặt ngân sách · " + formatted(n)
            detail = values["month"] == nil ? "Ghi đè ngân sách mặc định cho mọi tháng." : "Ghi đè ngân sách của tháng được chọn."
        case .account:
            _ = try required("name")
            guard let opening = Self.amount(values["opening_balance"] ?? 0) else { throw Failure.invalid }
            values["opening_balance"] = opening
            if values["type"] == nil { values["type"] = "bank" }
            title = "Tạo tài khoản MyFin"
            detail = "Số dư đầu kỳ " + formatted(opening) + ". Với thẻ tín dụng hoặc khoản vay, đây là số nợ."
        case .recategorize:
            guard (Self.integer(values["transaction_id"]) ?? 0) > 0 else { throw Failure.invalid }
            _ = try required("category")
            let remember = try boolean("remember", default: false)
            let similar = try boolean("apply_similar", default: false)
            values["remember"] = remember
            values["apply_similar"] = similar
            title = "Đổi danh mục giao dịch"
            detail = (remember ? "Lưu quy tắc mới. " : "Không lưu quy tắc. ") +
                (similar ? "Có thể sửa nhiều giao dịch tương tự." : "Chỉ sửa giao dịch đã chọn.")
        case .deleteRule:
            guard (Self.integer(values["rule_id"]) ?? 0) > 0 else { throw Failure.invalid }
            title = "Xóa quy tắc phân loại"
            detail = "Thao tác này xóa quy tắc khỏi MyFin."
        case .statement:
            _ = try required("path")
            previewOnly = try boolean("dry_run", default: true)
            values["dry_run"] = previewOnly
            title = previewOnly ? "Xem trước sao kê" : "Nhập sao kê vào MyFin"
            detail = previewOnly ? "Đọc tệp và đếm giao dịch, không nhập sổ." :
                "Có thể ghi nhiều giao dịch. MyFin có thể gửi mô tả giao dịch tới Claude để phân loại."
        case .purchase:
            _ = try required("symbol")
            guard ["longterm", "swing"].contains(try required("bucket")),
                  (Self.integer(values["qty"]) ?? 0) > 0 else { throw Failure.invalid }
            values["price"] = try positive("price")
            title = "Ghi nhận mua cổ phiếu"
            detail = "Chỉ xác nhận nếu đã mua. Giá tính bằng đồng mỗi cổ phiếu. MyFin ghi sổ ngân sách, không đặt lệnh."
        case .watchlist:
            let action = try required("action").trimmingCharacters(in: .whitespaces).lowercased()
            guard ["add", "remove"].contains(action) else { throw Failure.invalid }
            _ = try required("symbol")
            values["action"] = action
            title = action == "add" ? "Thêm mã vào danh sách theo dõi" : "Xóa mã khỏi danh sách theo dõi"
            detail = "Chỉ thay đổi danh sách theo dõi trong MyFin."
        }
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        return Proposal(title: title, detail: detail, payload: data, previewOnly: previewOnly)
    }

    func receipt(_ text: String, for proposal: Proposal) throws -> String {
        guard let result = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any],
              let ok = Self.flag(result["ok"]),
              let args = try JSONSerialization.jsonObject(with: proposal.payload) as? [String:Any] else { throw Failure.uncertain }
        guard ok else { throw Failure.rejected }
        func id(_ row: [String:Any], key: String = "id") throws -> Int64 {
            guard let value = Self.integer(row[key]), value > 0 else { throw Failure.uncertain }
            return value
        }
        func matches(_ key: String, in row: [String:Any]) -> Bool {
            guard let expected = args[key] else { return true }
            guard let expected = expected as? String, let actual = row[key] as? String else { return false }
            return expected.compare(actual, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        switch self {
        case .transaction, .recategorize:
            guard let row = result["transaction"] as? [String:Any] else { throw Failure.uncertain }
            let number = try id(row)
            guard matches("category", in: row) else { throw Failure.uncertain }
            if self == .transaction {
                guard matches("account", in: row), matches("to_account", in: row) else { throw Failure.uncertain }
                if let date = args["date"] as? String, date.count == 10, date.contains("-"),
                   row["date"] as? String != date { throw Failure.uncertain }
                guard Self.integer(row["amount"]) == Self.integer(args["amount"]),
                      row["kind"] as? String == args["kind"] as? String else { throw Failure.uncertain }
            } else if number != Self.integer(args["transaction_id"]) || row["category"] == nil { throw Failure.uncertain }
            return "MyFin đã xác nhận giao dịch #\(number)."
        case .budget:
            guard let row = result["budget"] as? [String:Any], matches("category", in: row),
                  Self.integer(row["amount"]) == Self.integer(args["amount"]),
                  row["month"] as? String == (args["month"] as? String ?? "*") else { throw Failure.uncertain }
            return "MyFin đã cập nhật ngân sách."
        case .account: return "MyFin đã tạo tài khoản #\(try id(result))."
        case .deleteRule:
            guard try id(result, key: "deleted") == Self.integer(args["rule_id"]) else { throw Failure.uncertain }
            return "MyFin đã xóa quy tắc."
        case .statement:
            guard Self.flag(result["dry_run"]) == proposal.previewOnly,
                  let count = Self.integer(result["new"]) else { throw Failure.uncertain }
            if proposal.previewOnly { return "MyFin tìm thấy \(count) giao dịch mới. Chưa nhập sổ." }
            return "MyFin đã nhập \(count) giao dịch · lần nhập #\(try id(result, key: "import_id"))."
        case .purchase:
            guard result["bucket"] as? String == args["bucket"] as? String else { throw Failure.uncertain }
            return "MyFin đã ghi khoản mua #\(try id(result))."
        case .watchlist:
            guard let action = args["action"] as? String, result["action"] as? String == action,
                  let symbol = args["symbol"] as? String, let rows = result["watchlist"] as? [[String:Any]],
                  rows.contains(where: { ($0["symbol"] as? String)?.uppercased() == symbol.uppercased() }) == (action == "add")
            else { throw Failure.uncertain }
            return "MyFin đã cập nhật danh sách theo dõi."
        }
    }
}
