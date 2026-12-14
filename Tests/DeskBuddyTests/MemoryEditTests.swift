import XCTest
@testable import DeskBuddy

final class MemoryEditTests: XCTestCase {
    func testAppendReplaceForgetAndUndo() throws {
        let original = "# Preferences\n"
        let append = try MemoryEdit.propose(file: .memory, old: "", new: "- A", source: original)
        XCTAssertEqual(append.after, original + "- A\n")
        let change = try MemoryEdit.propose(file: .memory, old: "- A", new: "- B", source: append.after)
        XCTAssertEqual(change.after, original + "- B\n")
        XCTAssertEqual(change.reversed.after, append.after)
        let forget = try MemoryEdit.propose(file: .memory, old: "- B", new: "", source: change.after)
        XCTAssertEqual(forget.after, original)
    }

    func testInvalidOrAmbiguous() {
        for (old, new) in [("", "- A"), ("- A", ""), ("- missing", "- C"), ("", "- A\n- B"), ("", "")] {
            XCTAssertThrowsError(try MemoryEdit.propose(file: .memory, old: old, new: new, source: "- A\n- A\n"))
        }
    }

    func testConflictAndSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("memory.md")
        let link = dir.appendingPathComponent("link.md")
        try "- A".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let edit = try MemoryEdit.propose(file: .memory, old: "- A", new: "- B", source: "- A")
        XCTAssertThrowsError(try edit.apply(to: link))
        try edit.apply(to: file)
        XCTAssertThrowsError(try edit.apply(to: file))
        try edit.reversed.apply(to: file)
        XCTAssertEqual(try MemoryEdit.read(file), "- A")
    }
}
