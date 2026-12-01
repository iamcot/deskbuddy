import SwiftUI

struct SlashCommand: Identifiable {
    let id: String
    let label: String
    let description: String
    let usesAI: Bool
}

let allSlashCommands: [SlashCommand] = [
    SlashCommand(id: "rec",      label: "/rec",             description: "Bắt đầu ghi phụ đề cuộc họp",        usesAI: false),
    SlashCommand(id: "stop",     label: "/stop",            description: "Dừng ghi",                            usesAI: false),
    SlashCommand(id: "catchup",  label: "/catchup [phút]",  description: "Tóm tắt N phút gần nhất (mặc định 10)", usesAI: true),
    SlashCommand(id: "summary",  label: "/summary",         description: "Tóm tắt cuộc họp vừa xong",          usesAI: true),
    SlashCommand(id: "meetings", label: "/meetings",        description: "Danh sách cuộc họp gần đây",          usesAI: false),
    SlashCommand(id: "actions",  label: "/actions",         description: "Action items chưa xong từ meetings",  usesAI: false),
    SlashCommand(id: "today",    label: "/today",           description: "Tóm tắt chat Teams hôm nay cần quan tâm", usesAI: true),
    SlashCommand(id: "diag",     label: "/diag",            description: "Kiểm tra hệ thống, tạo gói chẩn đoán", usesAI: false),
    SlashCommand(id: "restart",  label: "/restart",         description: "Khởi động lại bộ não (giữ lịch sử chat)", usesAI: false),
]

struct SlashMenuView: View {
    let query: String
    @Binding var selectedIndex: Int
    var onSelect: (SlashCommand) -> Void

    var filtered: [SlashCommand] { Self.filter(query) }

    /// Dùng chung cho menu, ↑↓ và Enter để chỉ số chọn luôn khớp với danh sách đang hiện.
    static func filter(_ query: String) -> [SlashCommand] {
        if query.isEmpty { return allSlashCommands }
        return allSlashCommands.filter {
            $0.id.hasPrefix(query.lowercased()) || $0.label.contains(query.lowercased())
        }
    }

    var body: some View {
        if filtered.isEmpty { EmptyView() }
        else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { i, cmd in
                    HStack(spacing: 8) {
                        Text(cmd.label)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(i == selectedIndex ? .white : .primary)
                        Text(cmd.description)
                            .font(.system(size: 11))
                            .foregroundColor(i == selectedIndex ? .white.opacity(0.8) : .secondary)
                            .lineLimit(1)
                        Spacer()
                        if cmd.usesAI {
                            Text("AI")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(i == selectedIndex ? .white.opacity(0.7) : .accentColor)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background((i == selectedIndex ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.1)))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(i == selectedIndex ? Color.accentColor : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(cmd) }
                }
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
            .shadow(color: .black.opacity(0.1), radius: 6, y: -2)
            .onChange(of: query) { _, _ in
                selectedIndex = 0
            }
        }
    }
}
