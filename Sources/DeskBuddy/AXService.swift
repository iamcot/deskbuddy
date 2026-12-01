import AppKit
import ApplicationServices

// MARK: - AXService: chỗ DUY NHẤT gọi Accessibility API
//
// DECISIONS §3–4: chỉ app giữ quyền AX; mọi lệnh AX chạy trên MỘT serial queue
// (`queue`) — socket, MeetingMonitor, CaptionReader đều dùng queue này.
// Đọc thuộc tính bằng AXUIElementCopyMultipleAttributeValues (1 IPC / phần tử),
// tìm có giới hạn độ sâu / số node / thời gian, cache phần tử đã tìm.

final class AXService: @unchecked Sendable {
    static let shared = AXService()

    let queue = DispatchQueue(label: "vn.deskbuddy.ax", qos: .userInitiated)

    /// pid đã bật AXManualAccessibility (chỉ bật + chờ một lần cho mỗi tiến trình).
    private var prepared: Set<pid_t> = []
    /// Cache phần tử theo tên mục tiêu (container chat, khung phụ đề…).
    private var cache: [String: AXUIElement] = [:]

    private(set) lazy var locators: LocatorFile = Self.loadLocators()
    private(set) var locatorSource = "bundled"

    // MARK: Locator

    static let overrideURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/locators/teams_locators.json")

    private static func loadLocators() -> LocatorFile {
        let fallback = LocatorFile(bundleId: "com.microsoft.teams2", mainWindowTitle: nil, targets: [:])
        var base = fallback
        if let url = Bundle.module.url(forResource: "teams_locators", withExtension: "json",
                                       subdirectory: "Meetings"),
           let data = try? Data(contentsOf: url) {
            do { base = try JSONDecoder().decode(LocatorFile.self, from: data) }
            catch { DiagLog.write("ax", "bundled locator decode FAILED: \(error)") }
        } else {
            DiagLog.write("ax", "bundled teams_locators.json not found")
        }
        if let data = try? Data(contentsOf: overrideURL) {
            do {
                let o = try JSONDecoder().decode(LocatorFile.self, from: data)
                DiagLog.write("ax", "locator override loaded: \(o.targets.keys.sorted())")
                return base.merged(with: o)
            } catch {
                DiagLog.write("ax", "locator override decode FAILED: \(error)")
            }
        }
        return base
    }

    /// Đọc lại locator (sau khi sửa file override). Gọi trên `queue`.
    func reloadLocators() {
        locators = Self.loadLocators()
        locatorSource = FileManager.default.fileExists(atPath: Self.overrideURL.path) ? "bundled+override" : "bundled"
        cache.removeAll()
    }

    func target(_ name: String) -> TargetLocator? { locators.targets[name] }

    // MARK: App / window

    var isTrusted: Bool { AXIsProcessTrusted() }

    func runningTeams() -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications
        return apps.first(where: { $0.bundleIdentifier == locators.bundleId })
            ?? apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
    }

    /// App element của Teams. Ném lỗi có mã nếu Teams chưa chạy / chưa có quyền AX.
    func teamsApp() throws -> (AXUIElement, pid_t) {
        guard isTrusted else { throw TeamsError.noPermission() }
        guard let app = runningTeams() else { throw TeamsError.notRunning() }
        let pid = app.processIdentifier
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 1.0)
        if !prepared.contains(pid) {
            AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
            AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
            prepared.insert(pid)
            cache.removeAll()
            // Teams cần chút thời gian để dựng cây web sau khi bật — chỉ chờ lần đầu.
            Thread.sleep(forTimeInterval: 1.0)
            DiagLog.write("ax", "prepared Teams pid=\(pid)")
        }
        return (el, pid)
    }

    func windows(_ app: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { return [] }
        return wins
    }

    /// Cửa sổ chính: kAXMainWindowAttribute, rồi focused, rồi cửa sổ lớn nhất không phải floating.
    func mainWindow(_ app: AXUIElement) -> AXUIElement? {
        for attr in [kAXMainWindowAttribute as String, kAXFocusedWindowAttribute as String] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attr as CFString, &ref) == .success,
               let v = ref, CFGetTypeID(v) == AXUIElementGetTypeID() {
                let win = v as! AXUIElement
                if string(win, kAXRoleAttribute as String) == "AXWindow", !isFloating(win) { return win }
            }
        }
        return windows(app).filter { !isFloating($0) }.max { area($0) < area($1) }
    }

    func isFloating(_ win: AXUIElement) -> Bool {
        let sub = string(win, kAXSubroleAttribute as String) ?? ""
        if ["AXSystemDialog", "AXFloatingWindow", "AXSystemFloatingWindow"].contains(sub) { return true }
        return area(win) < 200 * 150
    }

    func area(_ win: AXUIElement) -> CGFloat {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &ref) == .success,
              let v = ref, CFGetTypeID(v) == AXValueGetTypeID() else { return 0 }
        var size = CGSize.zero
        AXValueGetValue(v as! AXValue, .cgSize, &size)
        return size.width * size.height
    }

    func title(_ win: AXUIElement) -> String { string(win, kAXTitleAttribute as String) ?? "" }

    /// Cửa sổ cuộc họp: các cửa sổ không floating có tiêu đề KHÔNG khớp `mainWindowTitle`.
    func meetingWindows(_ app: AXUIElement) -> [AXUIElement] {
        let main = locators.mainWindowTitle
        return windows(app).filter { w in
            guard !isFloating(w) else { return false }
            let t = title(w)
            if t.isEmpty { return false }
            if let m = main, m.matches(t) { return false }
            return true
        }
    }

    // MARK: Attributes

    private static let attrNames: [String] = [
        kAXRoleAttribute as String, kAXSubroleAttribute as String, "AXIdentifier", "AXDOMIdentifier",
        "AXDOMClassList", kAXTitleAttribute as String, kAXDescriptionAttribute as String,
        kAXValueAttribute as String, kAXChildrenAttribute as String,
    ]

    /// Một IPC: lấy mọi thuộc tính cần + con.
    func fetch(_ el: AXUIElement) -> (AXAttrs, [AXUIElement])? {
        var values: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(
            el, Self.attrNames as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        guard err == .success, let arr = values as? [AnyObject], arr.count == Self.attrNames.count else {
            return nil
        }
        func str(_ i: Int) -> String {
            let v = arr[i]
            guard CFGetTypeID(v) == CFStringGetTypeID() else { return "" }
            return (v as? String) ?? ""
        }
        let children = (arr[8] as? [AXUIElement]) ?? []
        let classes = (arr[4] as? [String]) ?? []
        let a = AXAttrs(role: str(0), subrole: str(1), identifier: str(2), domId: str(3),
                        domClasses: classes, title: str(5), desc: str(6), value: str(7),
                        childCount: children.count)
        return (a, children)
    }

    func string(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let v = ref, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
        return v as? String
    }

    /// Phần tử còn sống không (1 call).
    // MARK: Hành động (chỉ dùng cho mở chat + Mark as unread; người dùng đồng ý 2026-12-01)

    @discardableResult
    func perform(_ el: AXUIElement, _ action: String) -> Bool {
        AXUIElementPerformAction(el, action as CFString) == .success
    }

    @discardableResult
    func setSelected(_ el: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func children(_ el: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else { return [] }
        return arr
    }

    func isAlive(_ el: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &ref) == .success
    }

    // MARK: Search (có giới hạn)

    struct Hit {
        let element: AXUIElement
        let attrs: AXAttrs
        /// id các tổ tiên từ gốc tìm kiếm xuống cha.
        let ancestors: [Int]
    }

    struct SearchResult {
        var hits: [Hit] = []
        var visited = 0
        var hitLimit = false
        /// id → phần tử (để lấy lại container suy ra từ tổ tiên).
        var elements: [Int: AXUIElement] = [:]
    }

    func search(from root: AXUIElement, match: AXMatch, limits: AXLimits,
                prune: Set<String> = ["AXMenuBar", "AXToolbar"], stopAfter: Int? = nil,
                descendInto: ((AXAttrs) -> Bool)? = nil) -> SearchResult {
        var r = SearchResult()
        let deadline = Date().addingTimeInterval(limits.maxSeconds)
        struct Item { let el: AXUIElement; let depth: Int; let ancestors: [Int]; let id: Int }
        var q: [Item] = [Item(el: root, depth: 0, ancestors: [], id: 0)]
        var nextId = 1
        var i = 0
        while i < q.count {
            if r.visited >= limits.maxNodes || Date() > deadline { r.hitLimit = true; break }
            let it = q[i]; i += 1
            r.visited += 1
            guard let f = fetch(it.el) else { continue }
            let (attrs, children) = f
            r.elements[it.id] = it.el
            if match.matches(attrs) {
                r.hits.append(Hit(element: it.el, attrs: attrs, ancestors: it.ancestors))
                if let n = stopAfter, r.hits.count >= n { break }
                // Mặc định không đi vào bên trong item; descendInto cho phép item lồng nhau (dòng mục của cây chat).
                if !(descendInto?(attrs) ?? false) { continue }
            }
            guard it.depth < limits.maxDepth, !prune.contains(attrs.role) else { continue }
            for c in children {
                q.append(Item(el: c, depth: it.depth + 1, ancestors: it.ancestors + [it.id], id: nextId))
                nextId += 1
            }
        }
        return r
    }

    // MARK: Snapshot (có giới hạn)

    /// Chụp cây con thành AXNode. `elementsUpTo`: giữ phần tử của các nút có độ sâu ≤ N
    /// (theo path) để dùng làm id (CFEqual) — dùng cho phụ đề.
    func snapshot(_ root: AXUIElement, limits: AXLimits = .snapshot,
                  elementsUpTo: Int = -1) -> (AXNode, [[Int]: AXUIElement]) {
        var budget = limits.maxNodes
        let deadline = Date().addingTimeInterval(limits.maxSeconds)
        var elements: [[Int]: AXUIElement] = [:]
        func go(_ el: AXUIElement, _ depth: Int, _ path: [Int]) -> AXNode? {
            guard budget > 0, Date() < deadline, let f = fetch(el) else { return nil }
            let (attrs, children) = f
            budget -= 1
            if path.count <= elementsUpTo { elements[path] = el }
            if depth >= limits.maxDepth {
                return AXNode(attrs, children: [], truncated: children.isEmpty ? nil : true)
            }
            var kids: [AXNode] = []
            var cut = false
            for (i, c) in children.enumerated() {
                if let n = go(c, depth + 1, path + [i]) { kids.append(n) } else { cut = true; break }
            }
            return AXNode(attrs, children: kids, truncated: cut ? true : nil)
        }
        let node = go(root, 0, []) ?? AXNode(AXAttrs(), truncated: true)
        return (node, elements)
    }

    // MARK: Locate target (cache + kiểm tra lại bằng 1 call)

    /// Tìm container cho mục tiêu `name` dưới `root`. Dùng cache nếu còn sống.
    /// `validate`: kiểm tra thêm (vd snapshot parse được dòng phụ đề).
    func locate(_ name: String, under root: AXUIElement,
                validate: ((AXUIElement) -> Bool)? = nil) -> AXUIElement? {
        if let c = cache[name], isAlive(c), validate?(c) ?? true { return c }
        cache[name] = nil
        guard let t = target(name) else {
            DiagLog.write("ax", "no locator for target \(name)")
            return nil
        }
        let limits = t.search ?? .search
        let prune = Set(t.prune ?? ["AXMenuBar", "AXToolbar"])
        let started = Date()

        if let cm = t.container {
            let r = search(from: root, match: cm, limits: limits, prune: prune, stopAfter: 5)
            for h in r.hits where validate?(h.element) ?? true {
                cache[name] = h.element
                DiagLog.write("ax", "\(name): container found visited=\(r.visited) \(ms(started))ms")
                return h.element
            }
            if t.item == nil {
                DiagLog.write("ax", "\(name): container not found visited=\(r.visited) hits=\(r.hits.count) limit=\(r.hitLimit) \(ms(started))ms")
                return nil
            }
        }
        if let im = t.item {
            let r = search(from: root, match: im, limits: limits, prune: prune)
            guard r.hits.count >= (t.minItems ?? 1),
                  let cid = AXAlgo.bestContainer(itemAncestors: r.hits.map { $0.ancestors }),
                  let el = r.elements[cid] else {
                DiagLog.write("ax", "\(name): items=\(r.hits.count) visited=\(r.visited) limit=\(r.hitLimit) → not found \(ms(started))ms")
                return nil
            }
            if let v = validate, !v(el) {
                DiagLog.write("ax", "\(name): inferred container failed validation")
                return nil
            }
            cache[name] = el
            DiagLog.write("ax", "\(name): items=\(r.hits.count) visited=\(r.visited) → container \(ms(started))ms")
            return el
        }
        return nil
    }

    func forget(_ name: String) { cache[name] = nil }

    /// WebArea của một cửa sổ (tìm theo locator `webArea`, có cache theo cửa sổ).
    func webArea(of win: AXUIElement) -> AXUIElement? {
        let key = "webArea:\(CFHash(win))"
        if let c = cache[key], isAlive(c) { return c }
        let m = target("webArea")?.item ?? AXMatch(role: TextMatch(equals: "AXWebArea"))
        let limits = target("webArea")?.search ?? AXLimits(maxDepth: 12, maxNodes: 300, maxSeconds: 2)
        let r = search(from: win, match: m, limits: limits, stopAfter: 1)
        guard let wa = r.hits.first?.element else { return nil }
        cache[key] = wa
        return wa
    }

    private func ms(_ d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }
}
