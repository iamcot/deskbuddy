import SwiftUI

/// Explicit sandbox for local inference. Never receives the app's chat, tools or files.
@MainActor
struct OllamaTrialView: View {
    @State private var endpoint = UserDefaults.standard.string(forKey: "deskbuddy.trial.endpoint") ?? "http://127.0.0.1:11434"
    @AppStorage("deskbuddy.trial.model") private var model = BrainSession.localAlias
    @State private var prompt = ""
    @State private var transcript = ""
    @State private var status = ""
    @State private var host: OllamaHost?
    @State private var busy = false
    @State private var confirmRemote = false
    @State private var remotePrompt = ""
    @State private var approvedEndpoint: String?
    @State private var start = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Thử Ollama").font(.title2.bold())
            Text("Mỗi lượt độc lập. Chỉ gửi nội dung bạn nhập tại đây. Không dùng Teams, MCP hay lịch sử Cotlet.")
                .foregroundStyle(.secondary)
            Grid(alignment: .leading) {
                GridRow {
                    Text("Máy chủ")
                    TextField("http://127.0.0.1:11434", text: $endpoint)
                }
                GridRow {
                    Text("Model")
                    TextField(BrainSession.localAlias, text: $model)
                    Button("Dùng Instruct") { model = BrainSession.localAlias }
                        .disabled(model == BrainSession.localAlias)
                }
            }
            .disabled(busy)
            .onChange(of: endpoint) { _, _ in reset() }
            .onChange(of: model) { _, _ in reset(keepTranscript: true) }
            HStack {
                Button("Thử kết nối") { submit("Hãy trả lời đúng một từ: OK") }.disabled(busy)
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Xóa") { reset() }.disabled(busy)
            }
            ScrollView {
                Text(verbatim: transcript).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            TextField("Nhập câu hỏi hoặc biên bản mẫu", text: $prompt, axis: .vertical)
                .lineLimit(2...6)
            HStack {
                Button("Hủy lượt") { host?.cancel() }.disabled(!busy)
                Button("Dừng tất cả") { host?.stop() }.disabled(!busy)
                Spacer()
                Button(busy ? "Xếp hàng" : "Gửi") { submit(prompt) }
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20).frame(minWidth: 540, minHeight: 440)
        .alert("Cho phép gửi đến máy khác?", isPresented: $confirmRemote) {
            Button("Hủy", role: .cancel) { remotePrompt = "" }
            Button("Cho phép trong cửa sổ này") {
                approvedEndpoint = endpoint
                submit(remotePrompt)
                remotePrompt = ""
            }
        } message: {
            Text("Nội dung thử sẽ gửi đến \(endpoint) bằng HTTPS. Chỉ tiếp tục nếu bạn tin cậy máy chủ này.")
        }
        .onDisappear { reset() }
    }

    private func reset(keepTranscript: Bool = false) {
        host?.onEvent = nil
        host?.stop()
        host = nil
        busy = false
        approvedEndpoint = nil
        if !keepTranscript { transcript = "" }
        status = ""
    }

    private func submit(_ text: String) {
        do {
            if host == nil {
                let selectedModel = model
                let client = try OllamaClient(endpoint: endpoint, allowRemote: approvedEndpoint == endpoint, model: selectedModel)
                UserDefaults.standard.set(endpoint, forKey: "deskbuddy.trial.endpoint")
                let engine = OllamaHost(client: client)
                engine.onEvent = { event in
                    switch event {
                    case .began(_, let input):
                        busy = true
                        start = Date()
                        status = "Đang chạy…"
                        transcript += "Bạn · " + input + "\nOllama · " + selectedModel + "\n"
                    case .text(_, let delta):
                        transcript += delta
                    case .ended(_, let reason):
                        busy = false
                        status = reason ?? String(format: "%.1f s", Date().timeIntervalSince(start))
                        transcript += "\n[" + status + "]"
                        transcript += "\n\n"
                    }
                }
                engine.start()
                host = engine
            }
            host?.send(text)
            if let count = host?.queued, count > 0 { status = "Đang chờ: \(count)" }
            if text == prompt { prompt = "" }
        } catch OllamaClient.Failure.remoteDisabled {
            remotePrompt = text
            confirmRemote = true
        } catch {
            status = "Kiểm tra model và URL gốc. Máy khác cần HTTPS."
        }
    }
}
