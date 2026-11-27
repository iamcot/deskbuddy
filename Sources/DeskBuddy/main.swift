import AppKit

// Bỏ qua SIGPIPE: ghi vào stdin của tiến trình con đã chết (bộ não claude) không
// được phép giết cả app — ta xử lý lỗi ghi bằng tay thay vì nhận signal.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // không hiện ở Dock, chỉ menu bar + nhân vật
let delegate = AppDelegate()
app.delegate = delegate
app.run()
