import Foundation

// MARK: - Mô hình AX thuần (không phụ thuộc AppKit) — test được bằng JSON
//
// DECISIONS §4: không path theo index, không BFS toàn cây. Ta tìm theo predicate
// (`AXMatch`) với giới hạn (`AXLimits`), chụp phần cần thiết thành `AXNode` rồi
// parser chạy trên `AXNode`. Locator nằm trong json, đồng nghiệp có thể ghi đè
// bằng ~/.deskbuddy/locators/teams_locators.json mà không cần build lại.

/// Thuộc tính của một phần tử AX (lấy một lần bằng CopyMultipleAttributeValues).
struct AXAttrs: Codable, Equatable, Sendable {
    var role: String = ""
    var subrole: String = ""
    var identifier: String = ""
    var domId: String = ""
    var domClasses: [String] = []
    var title: String = ""
    var desc: String = ""
    var value: String = ""
    var childCount: Int = 0

    /// Chữ hiển thị: value > title > description.
    var text: String { !value.isEmpty ? value : (!title.isEmpty ? title : desc) }
}

/// Một nút trong ảnh chụp cây AX.
struct AXNode: Codable, Equatable, Sendable {
    var attrs: AXAttrs
    var children: [AXNode]
    /// true khi con không được chụp hết vì chạm giới hạn.
    var truncated: Bool?

    init(_ attrs: AXAttrs, children: [AXNode] = [], truncated: Bool? = nil) {
        var a = attrs
        if a.childCount == 0 { a.childCount = children.count }
        self.attrs = a
        self.children = children
        self.truncated = truncated
    }

    /// Tiện cho test: dựng nút nhanh.
    static func make(_ role: String, subrole: String = "", title: String = "", desc: String = "",
                     value: String = "", identifier: String = "", domId: String = "",
                     domClasses: [String] = [], children: [AXNode] = []) -> AXNode {
        AXNode(AXAttrs(role: role, subrole: subrole, identifier: identifier, domId: domId,
                       domClasses: domClasses, title: title, desc: desc, value: value,
                       childCount: children.count),
               children: children)
    }

    /// Duyệt pre-order. `visit` trả false → không đi vào con của nút đó.
    func walk(_ visit: (AXNode, [Int]) -> Bool) {
        func go(_ n: AXNode, _ path: [Int]) {
            guard visit(n, path) else { return }
            for (i, c) in n.children.enumerated() { go(c, path + [i]) }
        }
        go(self, [])
    }

    func node(at path: [Int]) -> AXNode? {
        var cur = self
        for i in path {
            guard cur.children.indices.contains(i) else { return nil }
            cur = cur.children[i]
        }
        return cur
    }

    var nodeCount: Int { 1 + children.reduce(0) { $0 + $1.nodeCount } }

    /// Bản chỉ còn cấu trúc: chữ thay bằng độ dài (cho gói chẩn đoán, không lộ nội dung).
    func redacted() -> AXNode {
        var a = attrs
        func mask(_ s: String) -> String { s.isEmpty ? "" : "<\(s.count) chars>" }
        a.title = mask(a.title); a.desc = mask(a.desc); a.value = mask(a.value)
        return AXNode(a, children: children.map { $0.redacted() }, truncated: truncated)
    }
}

/// So khớp chuỗi: equals / contains / regex (mọi điều kiện có mặt đều phải đúng).
/// Trong json có thể viết tắt `"AXButton"` = `{"equals": "AXButton"}`.
struct TextMatch: Codable, Equatable, Sendable {
    var equals: String?
    var contains: String?
    var regex: String?
    var ignoreCase: Bool?

    init(equals: String? = nil, contains: String? = nil, regex: String? = nil, ignoreCase: Bool? = nil) {
        self.equals = equals; self.contains = contains; self.regex = regex; self.ignoreCase = ignoreCase
    }

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            self.init(equals: s)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Đã có nhánh gọi self.init nên mọi nhánh đều phải đi qua self.init.
        self.init(equals: try c.decodeIfPresent(String.self, forKey: .equals),
                  contains: try c.decodeIfPresent(String.self, forKey: .contains),
                  regex: try c.decodeIfPresent(String.self, forKey: .regex),
                  ignoreCase: try c.decodeIfPresent(Bool.self, forKey: .ignoreCase))
    }

    func matches(_ s: String) -> Bool {
        let ci = ignoreCase ?? false
        if let e = equals {
            if ci ? (s.caseInsensitiveCompare(e) != .orderedSame) : (s != e) { return false }
        }
        if let c = contains {
            if !(ci ? s.localizedCaseInsensitiveContains(c) : s.contains(c)) { return false }
        }
        if let r = regex {
            let opts: String.CompareOptions = ci ? [.regularExpression, .caseInsensitive] : [.regularExpression]
            if s.range(of: r, options: opts) == nil { return false }
        }
        return true
    }
}

/// Predicate cho một phần tử. Mọi trường có mặt đều phải khớp (AND); `any` = ít nhất một (OR).
struct AXMatch: Codable, Equatable, Sendable {
    var role: TextMatch?
    var subrole: TextMatch?
    var identifier: TextMatch?
    var domId: TextMatch?
    /// Khớp nếu một class bất kỳ trong AXDOMClassList khớp.
    var domClass: TextMatch?
    var title: TextMatch?
    var description: TextMatch?
    var value: TextMatch?
    /// Khớp với `attrs.text` (value > title > description).
    var text: TextMatch?
    var minChildren: Int?
    var any: [AXMatch]?

    func matches(_ a: AXAttrs) -> Bool {
        if let m = role, !m.matches(a.role) { return false }
        if let m = subrole, !m.matches(a.subrole) { return false }
        if let m = identifier, !m.matches(a.identifier) { return false }
        if let m = domId, !m.matches(a.domId) { return false }
        if let m = domClass, !a.domClasses.contains(where: { m.matches($0) }) { return false }
        if let m = title, !m.matches(a.title) { return false }
        if let m = description, !m.matches(a.desc) { return false }
        if let m = value, !m.matches(a.value) { return false }
        if let m = text, !m.matches(a.text) { return false }
        if let n = minChildren, a.childCount < n { return false }
        if let alts = any, !alts.contains(where: { $0.matches(a) }) { return false }
        return true
    }
}

struct AXLimits: Codable, Equatable, Sendable {
    var maxDepth: Int
    var maxNodes: Int
    var maxSeconds: Double

    static let search = AXLimits(maxDepth: 40, maxNodes: 4000, maxSeconds: 3)
    static let snapshot = AXLimits(maxDepth: 10, maxNodes: 3000, maxSeconds: 2)
}

/// Cách tìm một mục tiêu (danh sách chat, khung phụ đề…).
struct TargetLocator: Codable, Equatable, Sendable {
    /// Khớp thẳng container (vd khung phụ đề có description "Live Captions").
    var container: AXMatch?
    /// Hoặc tìm item trước, container = tổ tiên chứa nhiều item nhất (DECISIONS §4).
    var item: AXMatch?
    var minItems: Int?
    var search: AXLimits?
    var snapshot: AXLimits?
    /// Role không đi vào khi tìm (vd AXMenuBar, AXToolbar).
    var prune: [String]?
}

struct LocatorFile: Codable, Equatable, Sendable {
    var bundleId: String
    /// Tiêu đề cửa sổ chính của Teams (không phải cửa sổ cuộc họp).
    var mainWindowTitle: TextMatch?
    var targets: [String: TargetLocator]

    /// Ghi đè: target trong `override` thay target cùng tên.
    func merged(with override: LocatorFile) -> LocatorFile {
        var out = self
        if let t = override.mainWindowTitle { out.mainWindowTitle = t }
        for (k, v) in override.targets { out.targets[k] = v }
        return out
    }
}

enum AXAlgo {
    /// Cho danh sách tổ tiên (id từ gốc xuống cha) của từng item, chọn tổ tiên chứa
    /// nhiều item nhất; hoà thì lấy cái sâu nhất. nil nếu không có item.
    static func bestContainer(itemAncestors: [[Int]]) -> Int? {
        var count: [Int: Int] = [:]
        var depth: [Int: Int] = [:]
        for chain in itemAncestors {
            for (d, id) in chain.enumerated() {
                count[id, default: 0] += 1
                depth[id] = d
            }
        }
        guard let maxCount = count.values.max() else { return nil }
        return count.filter { $0.value == maxCount }
            .max { (depth[$0.key] ?? 0) < (depth[$1.key] ?? 0) }?.key
    }
}

/// Lỗi có mã rõ ràng để bộ não biết khi nào mới hỏi user (bug 3).
struct TeamsError: LocalizedError, Sendable {
    enum Code: String, Sendable {
        case teamsNotRunning = "teams_not_running"
        case axPermissionMissing = "ax_permission_missing"
        case windowNotFound = "window_not_found"
        case noChatOpen = "no_chat_open"
        case wrongTab = "wrong_tab"
        case nothingVisible = "nothing_visible"
        case axTimeout = "ax_timeout"
    }
    let code: Code
    let hint: String
    var detail: String = ""

    var errorDescription: String? {
        "\(code.rawValue): \(hint)" + (detail.isEmpty ? "" : " [\(detail)]")
    }

    static func notRunning() -> TeamsError {
        TeamsError(code: .teamsNotRunning, hint: "Microsoft Teams chưa mở. Nhờ người dùng mở Teams rồi thử lại.")
    }
    static func noPermission() -> TeamsError {
        TeamsError(code: .axPermissionMissing,
                   hint: "DeskBuddy chưa có quyền Accessibility. Vào System Settings > Privacy & Security > Accessibility, bật DeskBuddy, rồi mở lại app.")
    }
}
