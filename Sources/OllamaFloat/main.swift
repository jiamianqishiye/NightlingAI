import AppKit

let app = NSApplication.shared
// 顶层常量持有 delegate，避免 weak delegate 被提前释放
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
