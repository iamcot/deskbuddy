import Foundation
import os
import SwiftUI

/// Single-line proposals keep the entire change visible, including deletions.
struct MemoryEdit: Sendable {
    enum File: String, Sendable { case memory, personality }
    let file: File
    let before: String
    let after: String
    let old: String
    let new: String

    enum Failure: Error { case invalid, stale }

    static func read(_ url: URL) throws -> String {
        let parent = try url.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])
        guard parent.isSymbolicLink != true else { throw Failure.invalid }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= 100_000 else { throw Failure.invalid }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func propose(file: File, old: String, new: String, source: String) throws -> Self {
        guard old != new, !source.utf8.contains(13), [old, new].allSatisfy({ line in
            line.isEmpty || (line.hasPrefix("- ") && line.count <= 500 &&
                !line.trimmingCharacters(in: .whitespaces).dropFirst().isEmpty &&
                line.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil)
        }) else { throw Failure.invalid }
        var lines = source.components(separatedBy: "\n")
        guard new.isEmpty || !lines.contains(new) else { throw Failure.invalid }
        if old.isEmpty {
            if lines.last == "" { lines.removeLast() }
            lines.append(new)
            lines.append("")
        } else {
            let matches = lines.indices.filter { lines[$0].utf8.elementsEqual(old.utf8) }
            guard matches.count == 1, let index = matches.first else { throw Failure.stale }
            if new.isEmpty { lines.remove(at: index) } else { lines[index] = new }
        }
        let after = lines.joined(separator: "\n")
        guard after.count <= BrainStore.maxChars else { throw Failure.invalid }
        return Self(file: file, before: source, after: after, old: old, new: new)
    }

    var reversed: Self { Self(file: file, before: after, after: before, old: new, new: old) }
    var preview: String {
        [old.isEmpty ? nil : "− " + old, new.isEmpty ? nil : "+ " + new].compactMap { $0 }.joined(separator: "\n")
    }

    func apply(to url: URL) throws {
        let current = try Self.read(url)
        guard current.utf8.elementsEqual(before.utf8) else { throw Failure.stale }
        try after.write(to: url, atomically: true, encoding: .utf8)
    }
}

@MainActor
final class MemoryReview: ObservableObject {
    static let shared = MemoryReview()
    @Published private(set) var history: [MemoryEdit] = []
    @Published var notice = ""

    private var generation = UUID()

    func resetAfterImport() {
        generation = UUID()
        history.removeAll()
        notice = ""
    }

    private func url(_ file: MemoryEdit.File) -> URL {
        file == .memory ? BrainStore.memoryURL : BrainStore.personalityURL
    }

    private func review(_ edit: MemoryEdit, undo: Bool) async throws -> Bool {
        let original = generation
        let allowed = await ChatApproval.shared.ask(undo ? "Hoàn tác bộ nhớ?" : "Cập nhật bộ nhớ?",
            detail: edit.file.rawValue + ".md · Dấu − là dòng bỏ, dấu + là dòng thêm.",
            preview: edit.preview, action: undo ? "Hoàn tác" : "Lưu")
        guard allowed, original == generation, !Task.isCancelled else { return false }
        try edit.apply(to: url(edit.file))
        if undo { history.removeLast() } else {
            history.append(edit)
            if history.count > 10 { history.removeFirst() }
        }
        notice = ""
        return true
    }

    func undoLast() async {
        guard let last = history.last else { return }
        do { _ = try await review(last.reversed, undo: true) }
        catch { notice = "Không thể hoàn tác. Kiểm tra lại file bộ nhớ trước khi sửa." }
    }

    // Only the socket worker waits. The app's main actor remains available for inline approval.
    nonisolated static func handle(_ params: [String: Any]) -> [String: String] {
        guard let name = params["file"] as? String, let file = MemoryEdit.File(rawValue: name),
              let old = params["old"] as? String, let new = params["new"] as? String else {
            return ["status": "invalid_arguments"]
        }
        let status = OSAllocatedUnfairLock(initialState: "cancelled")
        let done = DispatchSemaphore(value: 0)
        let job = Task { @MainActor in
            defer { done.signal() }
            do {
                let source = try MemoryEdit.read(shared.url(file))
                let edit = try MemoryEdit.propose(file: file, old: old, new: new, source: source)
                if try await shared.review(edit, undo: false) { status.withLock { $0 = "saved" } }
            } catch { status.withLock { $0 = "invalid_or_changed" } }
        }
        if done.wait(timeout: .now() + 120) == .timedOut { job.cancel() }
        return ["status": status.withLock { $0 }]
    }
}

struct UndoMemoryButton: View {
    @ObservedObject var review: MemoryReview
    var body: some View {
        if !review.history.isEmpty {
            Button("Hoàn tác thay đổi bộ nhớ gần nhất") {
                Task { await review.undoLast() }
            }
        }
    }
}
