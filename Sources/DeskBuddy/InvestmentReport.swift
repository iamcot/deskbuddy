import Foundation
import PDFKit

enum InvestmentReport {
    enum Issue: LocalizedError {
        case unsupported, unreadable, tooLarge, privateData
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Chọn PDF có lớp chữ, TXT, CSV hoặc Markdown."
            case .unreadable: return "Không đọc được toàn bộ báo cáo. Hãy dán đoạn văn bản cần phân tích."
            case .tooLarge: return "Báo cáo vượt giới hạn. Hãy chọn ít trang hơn hoặc dán trích đoạn."
            case .privateData: return "Có dấu hiệu dữ liệu Teams hoặc cuộc họp. Chọn @local để xử lý trên máy."
            }
        }
    }

    static func extract(_ url: URL, limit: Int) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 20_000_000 else { throw Issue.tooLarge }
        var content = ""
        switch url.pathExtension.lowercased() {
        case "txt", "csv", "md":
            guard size <= limit else { throw Issue.tooLarge }
            content = try String(contentsOf: url, encoding: .utf8)
        case "pdf":
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else { throw Issue.unreadable }
            for page in 0..<pdf.pageCount {
                guard let text = pdf.page(at: page)?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw Issue.unreadable }
                content += "\n[Trang \(page + 1)]\n" + text
                guard content.utf8.count <= limit else { throw Issue.tooLarge }
            }
        default: throw Issue.unsupported
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.unreadable }
        return "[Nguồn: \(url.lastPathComponent)]\n" + content
    }

    static func prepare(question: String, paths: [String], cloud: Bool) throws -> String {
        let limit = cloud ? 160_000 : 5_500
        var input = question
        guard paths.count <= 5 else { throw Issue.tooLarge }
        for path in paths {
            let source = try extract(URL(fileURLWithPath: path), limit: limit - input.utf8.count)
            input += "\n\n" + source
        }
        guard input.utf8.count <= limit else { throw Issue.tooLarge }
        if cloud && ModelRouter.sensitive(input) { throw Issue.privateData }
        return input
    }
}
