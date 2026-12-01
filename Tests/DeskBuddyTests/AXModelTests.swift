import XCTest
@testable import DeskBuddy

/// Locator / predicate thuần (DECISIONS §4): không path index, match theo thuộc tính.
final class AXModelTests: XCTestCase {
    func testTextMatchShorthandAndObject() throws {
        let m = try JSONDecoder().decode(AXMatch.self, from: Data(#"""
        {"role": "AXHeading", "title": {"contains": " by "}}
        """#.utf8))
        XCTAssertTrue(m.matches(AXAttrs(role: "AXHeading", title: "hi by Nguyen, An")))
        XCTAssertFalse(m.matches(AXAttrs(role: "AXGroup", title: "hi by Nguyen, An")))
        XCTAssertFalse(m.matches(AXAttrs(role: "AXHeading", title: "Today")))
    }

    func testAnyDomClassMinChildrenIgnoreCase() {
        let m = AXMatch(role: TextMatch(regex: "^AX(Group|List)$"), minChildren: 1,
                        any: [AXMatch(description: TextMatch(regex: "caption", ignoreCase: true)),
                              AXMatch(domClass: TextMatch(contains: "caption"))])
        XCTAssertTrue(m.matches(AXAttrs(role: "AXGroup", desc: "Live Captions", childCount: 3)))
        XCTAssertTrue(m.matches(AXAttrs(role: "AXList", domClasses: ["x", "closed-caption-list"], childCount: 1)))
        XCTAssertFalse(m.matches(AXAttrs(role: "AXGroup", desc: "Live Captions", childCount: 0)))
        XCTAssertFalse(m.matches(AXAttrs(role: "AXButton", desc: "Turn on live captions", childCount: 1)))
    }

    func testBestContainerPicksDeepestAncestorWithMostItems() {
        // gốc 0 → 1 → 2 (container) → items; một item lạc ở 0 → 5
        let chains = [[0, 1, 2], [0, 1, 2, 3], [0, 1, 2], [0, 5]]
        XCTAssertEqual(AXAlgo.bestContainer(itemAncestors: chains), 0)  // 0 chứa cả 4 item
        XCTAssertEqual(AXAlgo.bestContainer(itemAncestors: [[0, 1, 2], [0, 1, 2]]), 2)
        XCTAssertNil(AXAlgo.bestContainer(itemAncestors: []))
    }

    func testBundledLocatorFileDecodesAndHasTargets() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Sources/DeskBuddy/Resources/Meetings/teams_locators.json")
        let file = try JSONDecoder().decode(LocatorFile.self, from: Data(contentsOf: url))
        for name in ["webArea", "chatMessages", "chatList", "calendarEvents", "captionContainer"] {
            XCTAssertNotNil(file.targets[name], "thiếu target \(name)")
        }
        XCTAssertTrue(file.mainWindowTitle?.matches("Chat | La, Vy | Microsoft Teams") ?? false)
        XCTAssertFalse(file.mainWindowTitle?.matches("Sprint review | Microsoft Teams") ?? true)
        // Không còn path theo index trong locator
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("childIndex"))
    }

    func testOverrideMerge() {
        let base = LocatorFile(bundleId: "a", mainWindowTitle: nil,
                               targets: ["x": TargetLocator(item: AXMatch(role: TextMatch(equals: "A")))])
        let o = LocatorFile(bundleId: "a", mainWindowTitle: TextMatch(equals: "M"),
                            targets: ["x": TargetLocator(item: AXMatch(role: TextMatch(equals: "B")))])
        let m = base.merged(with: o)
        XCTAssertEqual(m.targets["x"]?.item?.role?.equals, "B")
        XCTAssertEqual(m.mainWindowTitle?.equals, "M")
    }

    func testRedactedHidesText() {
        let n = AXNode.make("AXGroup", title: "secret", children: [.make("AXStaticText", value: "hello")])
        let r = n.redacted()
        XCTAssertEqual(r.attrs.title, "<6 chars>")
        XCTAssertEqual(r.children[0].attrs.value, "<5 chars>")
        XCTAssertEqual(r.children[0].attrs.role, "AXStaticText")
    }

    func testNodeCodableRoundTrip() throws {
        let n = AXNode.make("AXGroup", children: [.make("AXStaticText", value: "a")])
        let back = try JSONDecoder().decode(AXNode.self, from: JSONEncoder().encode(n))
        XCTAssertEqual(back, n)
    }
}
