import Foundation

// MARK: - CaptionTracker: danh tính câu theo vị trí trong cửa sổ trượt (DECISIONS §5)
//
// Teams giữ ~5–6 câu gần nhất trên màn hình; câu cũ trôi lên rồi biến mất.
// KHÔNG chống trùng bằng so nội dung với các câu đã chốt (làm mất "Yes." lặp lại).
// Thay vào đó: căn snapshot mới với snapshot trước. Dòng nằm trong phần chồng nhau
// thừa hưởng id cũ (kể cả khi đã chốt); chỉ dòng ngoài phần chồng nhau là câu mới.
// Mỗi câu INSERT một lần, sau đó chỉ UPDATE theo id.
//
// `token`: id của AXUIElement (gán bằng CFEqual phía live). Nếu Teams giữ nguyên
// element thì token khớp → dấu hiệu mạnh; nếu Teams tạo lại element thì vẫn căn
// được nhờ text.

struct CaptionObservation: Codable, Equatable, Sendable {
    var token: Int?
    var speaker: String?
    var text: String
}

enum CaptionEvent: Equatable, Sendable {
    case insert(id: Int, speaker: String?, text: String)
    case update(id: Int, text: String)
}

final class CaptionTracker {
    struct Entry: Equatable {
        var id: Int
        var token: Int?
        var speaker: String?
        var text: String
        /// > 0: dòng cuối tạm biến mất khỏi snapshot (Teams vẽ lại). Giữ vài tick để
        /// khi hiện lại thì UPDATE chứ không INSERT trùng.
        var ghost: Int = 0
    }

    static let maxGhostTicks = 6

    /// Các dòng của snapshot gần nhất, đã gán id.
    private(set) var window: [Entry] = []
    private var nextId = 1

    func ingest(_ rows: [CaptionObservation]) -> [CaptionEvent] {
        let rows = rows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !rows.isEmpty else { return [] }   // khung trống tạm thời: giữ cửa sổ cũ
        let prev = window
        let (offset, overlap) = Self.align(prev: prev, rows: rows)

        var events: [CaptionEvent] = []
        var next: [Entry] = []
        for (i, r) in rows.enumerated() {
            if i < overlap {
                var e = prev[offset + i]
                e.ghost = 0
                if e.text != r.text {
                    e.text = r.text
                    events.append(.update(id: e.id, text: r.text))
                }
                if e.speaker == nil { e.speaker = r.speaker }
                e.token = r.token ?? e.token
                next.append(e)
            } else {
                let e = Entry(id: nextId, token: r.token, speaker: r.speaker, text: r.text)
                nextId += 1
                events.append(.insert(id: e.id, speaker: e.speaker, text: e.text))
                next.append(e)
            }
        }
        // Mọi dòng mới đều khớp nhưng prev còn dòng phía sau → các dòng cuối tạm mất.
        if overlap == rows.count, offset + overlap < prev.count {
            for var g in prev[(offset + overlap)...] {
                g.ghost += 1
                if g.ghost <= Self.maxGhostTicks { next.append(g) }
            }
        }
        window = next
        return events
    }

    /// Tìm vị trí `offset` trong prev mà rows[0] khớp, mọi cặp chồng nhau đều khớp
    /// (dòng "ma" không khớp thì cắt đoạn chồng tại đó). Chọn theo: nhiều cặp trùng
    /// chữ nhất → đoạn chồng dài nhất → offset lớn hơn. Ưu tiên cặp trùng chữ để câu
    /// na ná nhau ("sentence number 1/2 …") không bị căn lệch một dòng.
    /// Trả (offset, overlap); overlap = 0 nghĩa là toàn bộ là câu mới.
    static func align(prev: [Entry], rows: [CaptionObservation]) -> (Int, Int) {
        var best = (offset: 0, overlap: 0, strong: -1)
        guard !prev.isEmpty else { return (0, 0) }
        for offset in 0..<prev.count {
            let len = min(prev.count - offset, rows.count)
            var n = 0, strong = 0, ok = true
            for i in 0..<len {
                let e = prev[offset + i]
                if rowsMatch(e, rows[i]) {
                    n += 1
                    if words(e.text) == words(rows[i].text) || (e.token != nil && e.token == rows[i].token) { strong += 1 }
                } else if e.ghost > 0 {
                    break
                } else {
                    ok = false; break
                }
            }
            guard ok, n > 0 else { continue }
            if strong > best.strong || (strong == best.strong && n >= best.overlap) {
                best = (offset, n, strong)
            }
        }
        return (best.offset, best.overlap)
    }

    static func rowsMatch(_ e: Entry, _ r: CaptionObservation) -> Bool {
        if let a = e.speaker, let b = r.speaker, a != b { return false }
        if let t = e.token, let u = r.token, t == u {
            // Cùng element: chấp nhận trừ khi chữ khác hẳn (Teams tái dùng element).
            return textCompatible(e.text, r.text) || similarity(e.text, r.text) >= 0.3
        }
        return textCompatible(e.text, r.text)
    }

    /// Cùng một câu: chữ mới nối tiếp chữ cũ (bỏ qua vài từ cuối hay bị sửa; từ cuối
    /// đang gõ dở như "every" → "everyone" vẫn tính), hoặc giống ≥ 0.6.
    static func textCompatible(_ old: String, _ new: String) -> Bool {
        if old == new { return true }
        let ow = words(old), nw = words(new)
        if ow.isEmpty || nw.isEmpty { return false }
        let tail = editableTail(ow.count)
        let stem = Array(ow.dropLast(tail))
        if !stem.isEmpty, nw.count >= stem.count {
            let head = Array(nw.prefix(stem.count))
            if head == stem { return true }
            if tail == 0, head.dropLast() == stem.dropLast(), let l = head.last, let s = stem.last, l.hasPrefix(s) {
                return true
            }
        }
        // Teams thu ngắn lại (sửa) → chữ mới là đầu của chữ cũ.
        let nstem = Array(nw.dropLast(editableTail(nw.count)))
        if nstem.count >= 2, ow.count >= nstem.count, Array(ow.prefix(nstem.count)) == nstem { return true }
        return similarity(old, new) >= 0.6
    }

    /// Số từ cuối có thể bị Teams sửa: câu ngắn thì bỏ qua ít hơn để không nhập nhầm
    /// hai câu khác nhau cùng mở đầu ("I think" / "I agree").
    static func editableTail(_ n: Int) -> Int {
        if n >= 6 { return 3 }
        if n >= 4 { return 2 }
        if n == 3 { return 1 }
        return 0
    }

    static func words(_ s: String) -> [String] {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// 1 − (Levenshtein theo từ / độ dài lớn hơn).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = words(a), y = words(b)
        if x.isEmpty && y.isEmpty { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = Array(repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }
}
