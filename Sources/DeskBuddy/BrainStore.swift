import Foundation

/// Não cá nhân mang đi được: tính cách và trí nhớ cá nhân của pet, lưu ở `~/.deskbuddy/brain`.
/// Chỉ gồm file Markdown, không có dữ liệu công việc (Teams, họp, inbox ở chỗ khác).
/// Qua máy mới: Xuất não ra file .zip rồi Nhập não từ file đó, hoặc chép nguyên thư mục.
enum BrainStore {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/brain")
    }
    static var personalityURL: URL { root.appendingPathComponent("personality.md") }
    static var memoryURL: URL { root.appendingPathComponent("memory.md") }
    /// Giới hạn mỗi file khi đưa vào system prompt, để prompt không phình.
    static let maxChars = 12_000

    static let defaultPersonality = """
    # Tính cách

    - Xưng hô: gọi người dùng là "anh", tự xưng "em".
    - Giọng: thân thiện, thoải mái, có chút hài hước, trả lời ngắn gọn.

    Sửa file này để đổi tính cách. Bộ não đọc lại khi khởi động.
    """

    static let defaultMemory = """
    # Trí nhớ cá nhân

    Những điều anh dặn nhớ lâu dài: sở thích, thói quen, cách anh muốn được giúp.
    """

    static func ensure() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: personalityURL.path) {
            try? defaultPersonality.write(to: personalityURL, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: memoryURL.path) {
            try? defaultMemory.write(to: memoryURL, atomically: true, encoding: .utf8)
        }
    }

    private static func read(_ url: URL) -> String {
        let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > maxChars ? String(text.prefix(maxChars)) + "\n…" : text
    }

    /// Đoạn nối vào system prompt của bộ não.
    static func prompt() -> String {
        ensure()
        return """
        PERSONAL BRAIN (portable):
        - Your personality and the user's long-term personal memory live in \(root.path).
          This folder moves with the user to a new machine, so it is the only place for things
          you must remember long-term. Do not rely on chat history for that.
        - When the user asks you to remember something personal, or asks to save a behavior change,
          update \(memoryURL.path) (facts, preferences) or \(personalityURL.path) (how you talk
          and behave) with Edit. Keep each line short and add the date. Writing there is the one
          exception to the workspace rule.
        - For a correction, apply it in this chat first. Save it only if explicitly requested.
          Read the current file before editing. Replace superseded preferences, avoid duplicates,
          preserve unrelated lines and confirm the change only after checking the edited file.
          For a memory review, list preferences and conflicts without editing. For a request
          to forget, remove only matching entries from these files and explain the scope.
        - Never store work data there: no Teams messages, meeting content, company or customer
          information, passwords, codes or account numbers.

        --- personality.md ---
        \(read(personalityURL))

        --- memory.md ---
        \(read(memoryURL))
        """
    }

    enum ImportError: LocalizedError {
        case unzip, empty
        var errorDescription: String? {
            switch self {
            case .unzip: return "Không giải nén được file."
            case .empty: return "File không có personality.md hay memory.md."
            }
        }
    }

    private static func ditto(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ImportError.unzip }
    }

    /// Nén thư mục não thành file .zip.
    static func export(to zip: URL) throws {
        ensure()
        try? FileManager.default.removeItem(at: zip)
        try ditto(["-c", "-k", "--keepParent", root.path, zip.path])
    }

    /// Nhập não từ file .zip. Não hiện tại được giữ lại trong thư mục `brain-backup-<thời gian>`.
    /// Trả về đường dẫn bản sao lưu nếu có.
    @discardableResult
    static func importArchive(_ zip: URL) throws -> URL? {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("deskbuddy-brain-" + UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try ditto(["-x", "-k", zip.path, tmp.path])
        let nested = tmp.appendingPathComponent("brain")
        let source = fm.fileExists(atPath: nested.path) ? nested : tmp
        let names = ["personality.md", "memory.md"]
        guard names.contains(where: { fm.fileExists(atPath: source.appendingPathComponent($0).path) }) else {
            throw ImportError.empty
        }
        var backup: URL?
        if fm.fileExists(atPath: root.path) {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let target = root.deletingLastPathComponent().appendingPathComponent("brain-backup-" + f.string(from: Date()))
            try fm.moveItem(at: root, to: target)
            backup = target
        }
        try fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: root)
        ensure()
        return backup
    }
}
