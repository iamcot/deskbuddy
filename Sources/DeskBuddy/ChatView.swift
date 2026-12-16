import SwiftUI

private struct BottomVisibilityKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
/// header (icon + tên + N repos · tok + nút slide) · danh sách message · ô nhập.
/// Danh sách phiên nằm trong tab trượt ra từ nút header.
struct ChatView: View {
    @ObservedObject var model: AppModel
    var onSend: (String, [String]) -> Void
    var onClose: () -> Void = {}
    var onToggleExpand: () -> Void = {}
    var onSelectModel: (String) -> Void = { _ in }
    var isExpanded: Bool = false
    var onStartRecording: (() -> Void)? = nil
    var onStopRecording: (() -> Void)? = nil

    @ObservedObject private var memoryReview = MemoryReview.shared
    @State private var input = ""
    // View-only until routing, file validation and any cloud approval succeed.
    @State private var pendingQuestion: ChatMessage?
    @State private var unsent: [ChatMessage] = []
    @State private var preparingReport = false
    @State private var showSessions = false
    @State private var inputFocused = false
    @State private var isNearBottom = true
    @State private var slashQuery: String? = nil
    @State private var slashSelectedIndex: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(ChatTheme.divider).frame(height: 1)

            if !showSessions, let banner = waitingBanner {
                waitingBar(banner)
            }

            if !showSessions, model.bubbleSticky, !model.bubbleActions.isEmpty,
               let bubbleText = model.bubble {
                reminderBar(text: bubbleText, actions: model.bubbleActions)
            }

            ZStack(alignment: .top) {
                messagesList
                if showSessions {
                    // Tab trượt: danh sách phiên đè lên trên chat.
                    SessionListView(model: model)
                        .background(ChatTheme.background)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(1)
                }
            }

            Rectangle().fill(ChatTheme.divider).frame(height: 1)
            ZStack(alignment: .bottom) {
                inputBar
                if let query = slashQuery {
                    SlashMenuView(query: query, selectedIndex: $slashSelectedIndex) { cmd in
                        executeSlashCommand(cmd)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            statusBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(ChatTheme.foreground)
        .environment(\.openURL, OpenURLAction { url in
            NSWorkspace.shared.open(url)
            return .handled
        })
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { inputFocused = true }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            if let img = MascotSprites.frame(.idle, 0) {
                Image(nsImage: img).interpolation(.none).resizable()
                    .scaledToFit().frame(width: 22, height: 22)
            }
            Text(Branding.displayName)
                .font(.system(size: 14, weight: .bold))
            Circle()
                .fill(moodColor)
                .frame(width: 7, height: 7)

            modelBadge

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showSessions.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("\(model.sessions.count) repos")
                    Image(systemName: showSessions ? "chevron.up" : "list.bullet")
                        .font(.system(size: 10))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(ChatTheme.secondary)
            }
            .buttonStyle(.plain)

            Button(action: onToggleExpand) {
                Image(systemName: isExpanded
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(ChatTheme.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse" : "Expand")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(ChatTheme.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // Panel borderless không có title bar: nền header là vùng kéo cửa sổ,
        // nhấp đúp để mở rộng/thu gọn. Nút trên header vẫn nhận click như cũ.
        .background(WindowDragArea(onDoubleClick: onToggleExpand))
        .background(ChatTheme.headerBackground)
    }

    /// Chế độ Tự động hiện model của lượt gần nhất, ví dụ "auto · opus".
    private var badgeTitle: String {
        guard model.brainModel == ModelRouter.claudeAuto else { return model.brainModel }
        let last = model.chat.last(where: { $0.role == .assistant && $0.route?.isCloud == true && $0.route?.skill != MeetingQuestion.skill })?.route?.model
        return "auto · " + (last ?? CloudAutoRouter.chat)
    }

    /// Badge model cạnh tên — bấm mở menu đổi model (Sonnet/Opus/Fable) ngay trên chat.
    private var modelBadge: some View {
        Menu {
            Button {
                onSelectModel(ModelRouter.claudeAuto)
            } label: {
                HStack {
                    Text("Tự động · Haiku/Opus")
                    if model.brainModel == ModelRouter.claudeAuto { Image(systemName: "checkmark") }
                }
            }
            if BrainSession.localEnabled {
                Button("Auto · theo tác vụ") { onSelectModel(ModelRouter.auto) }
                Button("Chỉ local · chặn cloud") { onSelectModel(ModelRouter.only) }
                Button("Ollama · Qwen3 30B Thinking") { onSelectModel(BrainSession.thinkingAlias) }
                Button("Ollama · Qwen3 30B Instruct") { onSelectModel(BrainSession.localAlias) }
            }
            if model.chat.last?.streaming == true, !["Chat", MeetingQuestion.skill].contains(model.chat.last?.route?.skill ?? "") {
                Button("Hủy lượt này") { model.cancelLocal?() }
            }
            ForEach([("Haiku", "haiku"), ("Sonnet", "sonnet"), ("Opus", "opus"), ("Fable", "fable")], id: \.1) { label, alias in
                Button {
                    onSelectModel(alias)
                } label: {
                    HStack {
                        Text(label)
                        if model.brainModel == alias { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Text(badgeTitle)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(ChatTheme.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).stroke(ChatTheme.divider, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - Waiting banner

    /// Phiên đang chờ duyệt quyền.
    private var waitingSessions: [SessionInfo] {
        model.sessions.filter { $0.state == .waitingForUser }
    }

    /// Nội dung banner (nil nếu không có phiên nào chờ). Dùng đúng lý do chờ
    /// (permission/input) từ waitingMessage, không ghi cứng "permission".
    private var waitingBanner: String? {
        let w = waitingSessions
        switch w.count {
        case 0: return nil
        case 1: return "\(w[0].name) \(w[0].waitingMessage ?? "is waiting for you")"
        default: return "\(w.count) sessions waiting for you"
        }
    }

    private func waitingBar(_ text: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { showSessions = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10))
            }
            .foregroundColor(Color(red: 0.55, green: 0.4, blue: 0.0))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Color(red: 1.0, green: 0.78, blue: 0.2).opacity(0.25))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func reminderBar(text: String, actions: [BubbleAction]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    model.dismissBubble()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, actions.isEmpty ? 8 : 4)

            if !actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(actions, id: \.label) { action in
                        Button(action.label) {
                            switch action.action {
                            case .done:
                                TaskStore.shared.completeOccurrence(id: action.taskId)
                                Ledger.shared.taskDone(id: action.taskId, title: action.label)
                                model.dismissBubble()
                            case .skip:
                                TaskStore.shared.skip(id: action.taskId)
                                Ledger.shared.taskSkipped(id: action.taskId, title: action.label)
                                model.dismissBubble()
                            case .custom(let fn):
                                fn()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(action.isDone ? .green : .secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Rectangle().fill(ChatTheme.divider).frame(height: 1)
        }
        .background(Color.accentColor.opacity(0.07))
        .transition(.move(edge: .top).combined(with: .opacity))
        .animation(.easeInOut(duration: 0.2), value: model.bubbleSticky)
    }

    private var moodColor: Color {
        switch model.mood {
        case .noSession: return .gray
        case .idle:      return Color(red: 0.42, green: 0.82, blue: 0.35)
        case .working:   return Color(red: 1.0, green: 0.5, blue: 0.15)
        case .attention: return Color(red: 1.0, green: 0.78, blue: 0.2)
        case .error:     return Color(red: 0.95, green: 0.35, blue: 0.33)
        }
    }

    // MARK: - Messages

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.chat.isEmpty && pendingQuestion == nil && unsent.isEmpty { emptyState }
                    ForEach(model.chat) { msg in
                        ChatMessageView(message: msg).id(msg.id)
                    }
                    ForEach(unsent) { draft in
                        ChatMessageView(message: draft)
                        HStack {
                            Text("Chưa gửi").foregroundStyle(.secondary)
                            Button("Khôi phục") {
                                input = draft.text
                                unsent.removeAll { $0.id == draft.id }
                            }.disabled(!input.isEmpty || hasAttachments)
                            Button("Bỏ") { unsent.removeAll { $0.id == draft.id } }
                        }.font(.caption)
                    }
                    if let pendingQuestion {
                        ChatMessageView(message: pendingQuestion)
                    }
                    Color.clear.frame(height: 1).id(bottomAnchor)
                }
                .padding(12)
            }
            .onChange(of: pendingQuestion?.id) { _, id in
                if id != nil {
                    isNearBottom = true
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
            .onChange(of: model.chat.count) { _, _ in
                // Tin mới → luôn scroll xuống, reset cờ.
                isNearBottom = true
                scrollToBottom(proxy)
            }
            .onChange(of: scrollSignature) { _, _ in
                // Streaming → chỉ scroll nếu đang ở gần đáy.
                if isNearBottom { scrollToBottom(proxy) }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
            // Detect scroll position bằng background geometry — ít invasive hơn GeometryReader trong content.
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: BottomVisibilityKey.self,
                        value: geo.frame(in: .global).maxY)
                }
            )
            .onPreferenceChange(BottomVisibilityKey.self) { _ in }
        }
    }

    private let bottomAnchor = "chat-bottom-anchor"

    /// Đổi mỗi khi có tin mới HOẶC tin cuối dài thêm (stream) HOẶC thêm tool call.
    private var scrollSignature: String {
        let last = model.chat.last
        return "\(model.chat.count)-\(last?.text.count ?? 0)-\(last?.toolCalls.count ?? 0)"
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomAnchor, anchor: .bottom) }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Hi! I coordinate your Claude sessions.")
                .font(.callout)
            Text("Try: \"what branch is api-server on?\" or \"tell web-app to run tests\".")
                .font(.caption).foregroundColor(ChatTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    // MARK: - Input

    private var inputBar: some View {
        VStack(spacing: 6) {
            // Hàng đính kèm: ảnh + text chip + file chip.
            if !model.pendingImages.isEmpty || !model.pendingTexts.isEmpty || !model.pendingFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.pendingImages, id: \.self) { path in
                            attachmentThumb(path)
                        }
                        ForEach(Array(model.pendingTexts.enumerated()), id: \.offset) { i, txt in
                            textChip(txt, index: i)
                        }
                        ForEach(model.pendingFiles, id: \.self) { path in
                            fileChip(path)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !memoryReview.notice.isEmpty {
                HStack {
                    Text(memoryReview.notice).font(.caption)
                    Button("Đóng") { memoryReview.notice = "" }
                }
            }
            if let row = model.meetingProposals.first, model.pendingPermissions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.note).font(.caption).foregroundStyle(.secondary)
                    ScrollView { Text(verbatim: row.title).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 65)
                    HStack {
                        Button("Bỏ qua") { model.resolve(row, accept: false) }
                        Spacer()
                        Text("\(model.meetingProposals.count) việc").font(.caption)
                        Button("Thêm task") { model.resolve(row, accept: true) }.buttonStyle(.borderedProminent)
                    }
                }.padding(10).background(ChatTheme.toolBlock).id(row.id)
            }
            ChatApprovalCard(approval: .shared)
            ForEach(model.pendingPermissions) { ask in
                PermissionCardView(ask: ask)
            }
            if let barState = model.meetingBar {
                MeetingBarView(state: barState, model: model,
                               onStart: onStartRecording, onStop: onStopRecording,
                               onSendPrompt: { onSend($0, []) })
            }
            if preparingReport {
                ProgressView("Đang đọc báo cáo…").controlSize(.small)
            }
            HStack(spacing: 8) {
                Button(action: pickFiles) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 18))
                        .foregroundColor(ChatTheme.secondary)
                }
                .buttonStyle(.plain)
                .help("Attach file or image")

                Menu {
                    if let answer = model.chat.last(where: {
                        $0.role == .assistant && $0.route?.skill == MeetingQuestion.skill &&
                        !$0.streaming && $0.failed != true && Date().timeIntervalSince($0.time) < 900
                    }) {
                        Button("Chèn câu trả lời Hỏi mình?") {
                            input = "Ngữ cảnh từ cuộc họp (trích dẫn)\n" + answer.text + "\n\n" + input
                        }
                    }
                    UndoMemoryButton(review: memoryReview)
                    ForEach(BuddyDraft.allCases, id: \.self) { draft in
                        Button(draft.rawValue) { input = draft.prompt }
                            .disabled(!input.isEmpty || hasAttachments)
                    }
                } label: {
                    Image(systemName: "text.badge.plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(pendingQuestion != nil || preparingReport)
                .help("Chèn bản nháp để xem và sửa trước khi gửi")

                ChatInputView(
                    text: $input,
                    placeholder: "Message \(Branding.displayName)…",
                    isFocused: inputFocused,
                    onSend: sendNow,
                    onLongPaste: { text in
                        model.pendingTexts.append(text)
                    },
                    onSlashQuery: { query in
                        if query != slashQuery { slashSelectedIndex = 0 }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            slashQuery = query
                        }
                    },
                    onSlashKey: { delta in
                        guard let q = slashQuery else { return false }
                        let visible = SlashMenuView.filter(q)
                        guard !visible.isEmpty else { return false }
                        if delta == 0 {
                            executeSlashCommand(visible[min(slashSelectedIndex, visible.count - 1)])
                        } else {
                            // Vòng quanh: ↑ ở dòng đầu → dòng cuối.
                            slashSelectedIndex = (min(slashSelectedIndex, visible.count - 1) + delta + visible.count) % visible.count
                        }
                        return true
                    },
                    history: InputHistory.load()
                )
                .fixedSize(horizontal: false, vertical: true)
                Button(action: sendNow) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(canSend ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(brainBusy ? "Queue message (brain is running)" : "Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var hasAttachments: Bool {
        !model.pendingImages.isEmpty || !model.pendingTexts.isEmpty || !model.pendingFiles.isEmpty
    }

    private var canSend: Bool {
        pendingQuestion == nil && !preparingReport && (!input.trimmingCharacters(in: .whitespaces).isEmpty || hasAttachments)
    }

    /// Thumbnail ảnh đính kèm + nút X bỏ.
    private func attachmentThumb(_ path: String) -> some View {
        ZStack(alignment: .topTrailing) {
            if let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            } else {
                RoundedRectangle(cornerRadius: 6).fill(ChatTheme.toolBlock)
                    .frame(width: 48, height: 48)
                    .overlay(Image(systemName: "photo").foregroundColor(ChatTheme.secondary))
            }
            Button {
                model.pendingImages.removeAll { $0 == path }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white, Color.black.opacity(0.55))
            }
            .buttonStyle(.plain)
        }
        .padding(6)   // chừa chỗ cho nút X khỏi bị cắt khi ở sát mép
    }

    private func textChip(_ text: String, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                Text(formatChipSize(text))
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundColor(ChatTheme.secondary)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(ChatTheme.toolBlock))

            Button {
                model.pendingTexts.remove(at: index)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white, Color.black.opacity(0.55))
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
        }
        .padding(6)
    }

    private func formatChipSize(_ text: String) -> String {
        let bytes = text.utf8.count
        if bytes < 1024 { return "\(bytes)B" }
        return String(format: "%.1fKB", Double(bytes) / 1024)
    }

    private func fileChip(_ path: String) -> some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 4) {
                Image(systemName: fileIcon(path))
                    .font(.system(size: 11))
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 120)
            }
            .foregroundColor(ChatTheme.secondary)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(ChatTheme.toolBlock))

            Button {
                model.pendingFiles.removeAll { $0 == path }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white, Color.black.opacity(0.55))
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
        }
        .padding(6)
    }

    private func fileIcon(_ path: String) -> String {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "pdf":                          return "doc.richtext"
        case "swift","py","js","ts","rb","go","rs","java","kt","c","cpp","h": return "chevron.left.forwardslash.chevron.right"
        case "md","txt","log":               return "doc.text"
        case "json","yaml","yml","toml":     return "doc.badge.gearshape"
        case "csv","xlsx","xls":             return "tablecells"
        case "zip","tar","gz":               return "archivebox"
        default:                             return "doc"
        }
    }

    private func pickFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            let imageExts: Set<String> = ["png","jpg","jpeg","gif","webp","heic","heif","bmp","tiff"]
            for url in panel.urls {
                if imageExts.contains(url.pathExtension.lowercased()) {
                    model.pendingImages.append(url.path)
                } else {
                    model.pendingFiles.append(url.path)
                }
            }
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            model.pendingImages.append(contentsOf: panel.urls.map { $0.path })
        }
    }

    private func sendNow() {
        guard !preparingReport, pendingQuestion == nil else { return }
        // Nếu đang có slash menu và user nhấn Enter → execute command thay vì send
        if slashQuery != nil {
            let visible = SlashMenuView.filter(slashQuery ?? "")
            if slashSelectedIndex < visible.count {
                executeSlashCommand(visible[slashSelectedIndex])
                return
            }
        }
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !model.pendingImages.isEmpty || !model.pendingTexts.isEmpty || !model.pendingFiles.isEmpty else { return }
        var parts = model.pendingTexts
        if !model.pendingFiles.isEmpty {
            let fileLine = model.pendingFiles.map { "File: \($0)" }.joined(separator: "\n")
            parts.append(fileLine)
        }
        if !t.isEmpty { parts.append(t) }
        let full = parts.joined(separator: "\n\n")
        let mode = model.brainModel
        if AutoClassifier.needed(t, mode: mode) {
            let original = input
            let previous = hasAttachments ? nil : LocalContext.reference(model.chat)
            let referenceID = model.chat.last?.id
            let files = model.pendingFiles
            let images = model.pendingImages
            let chips = model.pendingTexts
            let plain = !hasAttachments
            let display = (chips + [t] + files.map { URL(fileURLWithPath: $0).lastPathComponent }).joined(separator: "\n")
            pendingQuestion = ChatMessage(role: .user, text: plain ? t : display, imagePaths: images)
            if plain { input = "" }
            Task { @MainActor in
                @MainActor func unchanged() -> Bool {
                    mode == model.brainModel && (plain || (original == input && files == model.pendingFiles &&
                        images == model.pendingImages && chips == model.pendingTexts))
                }
                var accepted = false
                defer {
                    pendingQuestion = nil
                    if accepted {
                        if plain { InputHistory.append(t) }
                        else if unchanged() { clearSentInput(t) }
                    } else if plain {
                        if input.isEmpty && !hasAttachments { input = original }
                        else { unsent.append(ChatMessage(role: .user, text: original)) }
                    }
                }
                let started = ProcessInfo.processInfo.systemUptime
                let classification: AutoClassifier.Result
                do {
                    classification = try await AutoClassifier.classifyTurn(t, previous: previous?.question,
                                                                            afterBalance: previous?.balance == true, priorTopic: previous?.topic,
                                                                            mode: mode)
                }
                catch {
                    DiagLog.write("brain", "Auto classification failed · " + String(describing: type(of: error)))
                    classification = .init(intent: .fallback, asksForStockPicks: false)
                }
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                DiagLog.write("brain", "Classifier · " + String(ms) + " ms · " + classification.diagnostic)
                guard unchanged(), previous == nil || referenceID == model.chat.last?.id else {
                    model.showBubble("Nội dung hoặc model đã đổi. Hãy kiểm tra và gửi lại.")
                    return
                }
                let routingMode = classification.routingMode(mode, hasReference: previous != nil)
                let decision = ModelRouter.decide(typed: t, pasted: chips, mode: routingMode,
                                                  intent: classification.resolved, files: !files.isEmpty, selectedSkill: classification.selectedSkill)
                switch decision {
                case .block(let reason):
                    model.showBubble(reason)
                case .fixed:
                    onSend(full, images)
                    accepted = true
                case .turn(let selected, let prompt):
                    var route = selected
                    if !route.isCloud {
                        route.contextScope = !plain || route.isInvestment ? .isolated :
                            (previous != nil && classification.followUp == true ? .followUp : .fresh)
                    }
                    guard images.isEmpty, route.isInvestment || files.isEmpty else {
                        model.showBubble("Chỉ Skill đầu tư hỗ trợ tệp báo cáo. Hãy bỏ ảnh hoặc tệp không phù hợp.")
                        return
                    }
                    guard route.isInvestment else {
                        accepted = await model.sendRouted?(route, prompt, prompt, classification.account) == true
                        return
                    }
                    preparingReport = !files.isEmpty
                    defer { preparingReport = false }
                    do {
                        let cloud = route.isCloud
                        let text = try await Task.detached(priority: .userInitiated) {
                            try InvestmentReport.prepare(question: prompt, paths: files, cloud: cloud)
                        }.value
                        guard unchanged() else {
                            model.showBubble("Nội dung hoặc model đã đổi. Hãy kiểm tra và gửi lại.")
                            return
                        }
                        preparingReport = false
                        let names = files.map { URL(fileURLWithPath: $0).lastPathComponent }
                        accepted = await model.sendRouted?(route, text, ([prompt] + names).joined(separator: "\n"), nil) == true
                    } catch {
                        model.showBubble(error.localizedDescription)
                    }
                }
            }
            return
        }
        switch ModelRouter.decide(typed: t, pasted: model.pendingTexts, mode: mode) {
        case .fixed: onSend(full, model.pendingImages)
        case .block(let reason):
            model.showBubble(reason)
            return
        case .turn(let route, let prompt):
            guard !hasAttachments else {
                model.showBubble("Hãy gửi lệnh riêng, không kèm tệp hoặc ảnh.")
                return
            }
            pendingQuestion = ChatMessage(role: .user, text: t)
            let original = input
            Task { @MainActor in
                defer { pendingQuestion = nil }
                guard mode == model.brainModel, await model.sendRouted?(route, prompt, prompt, nil) == true else { return }
                if input == original && !hasAttachments { clearSentInput(t) }
            }
            return
        }
        clearSentInput(t)
    }

    private func clearSentInput(_ t: String) {
        if !t.isEmpty { InputHistory.append(t) }
        input = ""
        model.pendingImages = []
        model.pendingTexts = []
        model.pendingFiles = []
    }

    private func executeSlashCommand(_ cmd: SlashCommand) {
        slashQuery = nil
        input = ""
        switch cmd.id {
        case "rec":
            onStartRecording?()
        case "stop":
            onStopRecording?()
        case "today":
            onSend("Hôm nay có chat Teams nào tôi cần quan tâm? Đọc hết các chat có tin hôm nay rồi tóm tắt.", [])
        case "catchup":
            if let bar = model.meetingBar, case .recording(_, let mid, _) = bar {
                onSend(BrainSession.catchupPrompt(meetingId: mid), [])
            } else {
                onSend(BrainSession.catchupPrompt(meetingId: nil), [])
            }
        case "summary":
            if let bar = model.meetingBar {
                let mid: Int64
                switch bar {
                case .recording(_, let m, _): mid = m
                case .ended(_, let m, _): mid = m
                default: onSend("[summary] Không có cuộc họp nào đang ghi hoặc vừa xong.", []); return
                }
                onSend(BuddyRoutine.summary(mid), [])
            } else {
                onSend("[summary] Dùng list_meetings để tìm cuộc họp gần nhất và tóm tắt.", [])
            }
        case "meetings":
            onSend("[meetings] Dùng list_meetings để liệt kê các cuộc họp gần đây.", [])
        case "actions":
            onSend("[actions] Dùng get_meeting_actions(mine_only: true) để lấy action items của tôi.", [])
        case "restart":
            model.restartBrain?()
        case "diag":
            model.runSelfCheck?()
        default:
            break
        }
    }

    // MARK: - Status bar (đáy) — khớp mockup: ● state · N repos · $cost

    private var brainBusy: Bool { model.chat.last?.streaming ?? false }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(brainBusy ? ChatTheme.secondary : Color(red: 0.42, green: 0.82, blue: 0.35))
                .frame(width: 6, height: 6)
            Text(brainBusy ? "thinking…" : "ready")
            if model.brainCostUsd > 0 {
                Text("·").foregroundColor(ChatTheme.secondary.opacity(0.5))
                Text("$\(model.brainCostUsd, specifier: "%.2f")")
            }
            Spacer()
            Text(brainBusy ? "⌘⏎ queue · ⇧⏎ newline" : "⇧⏎ newline")
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundColor(ChatTheme.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(ChatTheme.headerBackground)
        .overlay(alignment: .top) { Rectangle().fill(ChatTheme.divider).frame(height: 1) }
    }
}


/// Lịch sử ô nhập (chỉ phần người dùng gõ, tối đa 50, lưu UserDefaults để còn sau khi mở lại app).
enum InputHistory {
    static let key = "deskbuddy.inputHistory"
    static let limit = 50

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func append(_ text: String) {
        var h = load()
        if h.last == text { return }
        h.append(text)
        if h.count > limit { h.removeFirst(h.count - limit) }
        UserDefaults.standard.set(h, forKey: key)
    }
}


/// Vùng kéo cửa sổ cho panel borderless: mouseDown → `performDrag` (hệ thống tự kéo,
/// tự bám mép màn hình). Đặt làm `.background` để các nút phía trên vẫn nhận click.
struct WindowDragArea: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragView {
        let v = DragView()
        v.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
                return
            }
            window?.performDrag(with: event)
        }
    }
}
