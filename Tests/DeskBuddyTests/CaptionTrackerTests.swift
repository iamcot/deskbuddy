import XCTest
@testable import DeskBuddy

/// Danh tính câu theo vị trí trong cửa sổ trượt (DECISIONS §5, MEETINGS B.3/B.4).
/// Mục tiêu: không trùng câu, không mất câu — kể cả câu ngắn lặp lại như "Yes.".
final class CaptionTrackerTests: XCTestCase {
    private func o(_ s: String?, _ t: String, _ tok: Int? = nil) -> CaptionObservation {
        CaptionObservation(token: tok, speaker: s, text: t)
    }

    /// Chạy tracker qua các snapshot, trả transcript cuối (id → text theo thứ tự insert).
    private func replay(_ snaps: [[CaptionObservation]]) -> [(String?, String)] {
        let t = CaptionTracker()
        var order: [Int] = []
        var text: [Int: (String?, String)] = [:]
        for s in snaps {
            for e in t.ingest(s) {
                switch e {
                case .insert(let id, let sp, let tx): order.append(id); text[id] = (sp, tx)
                case .update(let id, let tx): text[id]!.1 = tx
                }
            }
        }
        return order.map { text[$0]! }
    }

    func testTextGrowsIsOneLine() {
        let r = replay([[o("A", "Hello")], [o("A", "Hello every")], [o("A", "Hello everyone, welcome")]])
        XCTAssertEqual(r.map { $0.1 }, ["Hello everyone, welcome"])
    }

    func testRepeatedShortLinesAreKept() {
        let r = replay([
            [o("A", "Yes.")],
            [o("A", "Yes."), o("B", "Okay.")],
            [o("A", "Yes."), o("B", "Okay."), o("A", "Yes.")],
            [o("B", "Okay."), o("A", "Yes."), o("A", "Yes.")],   // dòng đầu trôi đi, thêm "Yes." mới
        ])
        XCTAssertEqual(r.map { $0.1 }, ["Yes.", "Okay.", "Yes.", "Yes."])
    }

    func testSlidingWindowNoDuplicates() {
        let r = replay([
            [o("A", "one"), o("A", "two"), o("B", "three")],
            [o("A", "two"), o("B", "three"), o("B", "four")],
            [o("B", "three"), o("B", "four"), o("A", "five")],
        ])
        XCTAssertEqual(r.map { $0.1 }, ["one", "two", "three", "four", "five"])
    }

    func testTeamsEditsLastWords() {
        let r = replay([
            [o("A", "we should ship the fix today")],
            [o("A", "we should ship the fixes to day")],
            [o("A", "we should ship the fixes today, okay")],
        ])
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].1, "we should ship the fixes today, okay")
    }

    func testRowDisappearsAtBottomNoReinsert() {
        let r = replay([
            [o("A", "alpha beta gamma"), o("B", "delta epsilon")],
            [o("A", "alpha beta gamma")],          // dòng cuối tạm biến mất
            [o("A", "alpha beta gamma"), o("B", "delta epsilon zeta")],
        ])
        XCTAssertEqual(r.map { $0.1 }, ["alpha beta gamma", "delta epsilon zeta"])
    }

    func testPartialWordGrowth() {
        let r = replay([[o("A", "Hello")], [o("A", "Hello every")], [o("A", "Hello everyone")]])
        XCTAssertEqual(r.map { $0.1 }, ["Hello everyone"])
    }

    func testSimilarSentencesPreferExactAlignment() {
        // Câu giống nhau 4/5 từ: không được căn lệch một dòng.
        let r = replay([
            [o("A", "sentence number 1 goes here"), o("A", "sentence number 2 goes here")],
            [o("A", "sentence number 2 goes here"), o("A", "sentence number 3 goes here")],
        ])
        XCTAssertEqual(r.count, 3)
    }

    func testDifferentSentencesSameStartAreSeparate() {
        let r = replay([[o("A", "I think")], [o("A", "I think"), o("A", "I agree")]])
        XCTAssertEqual(r.map { $0.1 }, ["I think", "I agree"])
    }

    func testStableTokenSameRowEvenIfTextChangesALot() {
        let r = replay([[o("A", "thanks every", 1)], [o("A", "thanks everybody for joining", 1)]])
        XCTAssertEqual(r.count, 1)
    }

    func testLongMonologueSlidesAndGrows() {
        var snaps: [[CaptionObservation]] = []
        var lines: [String] = []
        for i in 0..<20 {
            lines.append("sentence number \(i) goes here")
            snaps.append(lines.suffix(5).map { o("A", $0) })
        }
        let r = replay(snaps)
        XCTAssertEqual(r.count, 20)
        XCTAssertEqual(r.last?.1, "sentence number 19 goes here")
    }

    /// Replay định dạng snapshots.jsonl mà CaptionReader ghi ở chế độ debug.
    func testReplayJSONL() throws {
        let jsonl = """
        {"ts":1,"rows":[{"speaker":"La, Vy","text":"Good"}]}
        {"ts":2,"rows":[{"speaker":"La, Vy","text":"Good morning team"}]}
        {"ts":3,"rows":[{"speaker":"La, Vy","text":"Good morning team"},{"speaker":"Tran, Binh","text":"Morning"}]}
        {"ts":4,"rows":[{"speaker":"La, Vy","text":"Good morning team"},{"speaker":"Tran, Binh","text":"Morning!"},{"speaker":"La, Vy","text":"Yes."}]}
        """
        struct Line: Decodable { let rows: [CaptionObservation] }
        let snaps = try jsonl.split(separator: "\n").map {
            try JSONDecoder().decode(Line.self, from: Data($0.utf8)).rows
        }
        let r = replay(snaps)
        XCTAssertEqual(r.map { $0.1 }, ["Good morning team", "Morning!", "Yes."])
        XCTAssertEqual(r.map { $0.0 }, ["La, Vy", "Tran, Binh", "La, Vy"])
    }
}
