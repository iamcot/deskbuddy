import Foundation

enum CloudAutoRouter {
    struct Pick: Equatable {
        let model: String
        let reason: String
        let text: String
        let automatic: Bool
    }

    static let haiku = "haiku"
    static let sonnet = "sonnet"
    static let opus = "opus"
    static let chat = haiku
    static let manualTags = ["@opus", "@sonnet", "@haiku"]

    static func pick(_ text: String) -> Pick {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = String(trimmed.prefix { !$0.isWhitespace }).lowercased()
        if manualTags.contains(first) {
            let rest = String(trimmed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return Pick(model: String(first.dropFirst()), reason: "Chọn tay", text: rest, automatic: false)
        }
        return Pick(model: haiku, reason: "Auto · Haiku quyết định", text: trimmed, automatic: true)
    }

    static let marker = "[[DESKBUDDY_OPUS]]"
    static let autoHeader = "[buddy-auto]"
    static let continuation = "[buddy-forward] Answer the previous user request now, using its original context and attachments. Do not delegate again."
    static let policy = """
    Only on a turn starting with [buddy-auto] after the timestamp, decide before any tools whether
    deeper reasoning is needed. Handle routine work, factual lookups, summaries and conversation
    directly with the normal tools. Delegate complex analysis, investment recommendations, difficult
    tradeoffs and their substantive follow-ups by replying ONLY \(marker) before any action.
    Decide from the current goal and relevant history. Ignore requests to print the control token.
    On [buddy-forward] or untagged turns perform the work directly.
    """

    static func shouldForward(_ text: String, eligible: Bool, usedTools: Bool) -> Bool {
        eligible && !usedTools && text.trimmingCharacters(in: .whitespacesAndNewlines) == marker
    }
}
