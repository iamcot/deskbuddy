import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // không hiện ở Dock, chỉ menu bar + nhân vật
let delegate = AppDelegate()
app.delegate = delegate
app.run()
