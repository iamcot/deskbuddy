import XCTest
@testable import DeskBuddy

/// Tách message chat thành đoạn text / code block + nhận diện diff.
final class MessageSegmentTests: XCTestCase {
    func testPlainTextIsOneSegment() {
        let segs = MessageSegment.parse("hello world")
        XCTAssertEqual(segs.count, 1)
        XCTAssertEqual(segs[0].kind, .text)
    }

    func testFencedCodeSplit() {
        let md = "trước\n```\nlet x = 1\n```\nsau"
        let segs = MessageSegment.parse(md)
        XCTAssertEqual(segs.map(\.kind), [.text, .code, .text])
        XCTAssertEqual(segs[1].content, "let x = 1")
        XCTAssertFalse(segs[1].isDiff)
    }

    func testDiffLangFenceMarkedAsDiff() {
        let md = "```diff\n+added\n-removed\n```"
        let segs = MessageSegment.parse(md)
        XCTAssertEqual(segs.count, 1)
        XCTAssertEqual(segs[0].kind, .code)
        XCTAssertTrue(segs[0].isDiff)
    }

    func testDiffAutodetectByContent() {
        // fence không ghi lang nhưng nội dung rõ là diff
        let md = "```\n@@ -1,3 +1,3 @@\n-old\n+new\n```"
        let segs = MessageSegment.parse(md)
        XCTAssertTrue(segs[0].isDiff)
    }

    func testUnclosedFenceStillCode() {
        // đang stream, fence chưa đóng
        let md = "giải thích:\n```swift\nfunc foo() {"
        let segs = MessageSegment.parse(md)
        XCTAssertEqual(segs.map(\.kind), [.text, .code])
        XCTAssertEqual(segs[1].content, "func foo() {")
    }
}
