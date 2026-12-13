import AppKit

// Bỏ qua SIGPIPE: ghi vào stdin của tiến trình con đã chết (bộ não claude) không
// được phép giết cả app — ta xử lý lỗi ghi bằng tay thay vì nhận signal.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.dropFirst().first == MarketBridge.flag {
    do { try MarketBridge.serve(CommandLine.arguments); exit(0) }
    catch { exit(1) }
}

if CommandLine.arguments.dropFirst().first == "--evaluate-agent" {
    Task { @MainActor in
        do { exit(try await AgentEvaluation.run(Array(CommandLine.arguments.dropFirst(2)))) }
        catch { print("Evaluation failed · \(type(of: error))"); exit(2) }
    }
    dispatchMain()
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // không hiện ở Dock, chỉ menu bar + nhân vật
let delegate = AppDelegate()
app.delegate = delegate
app.run()
