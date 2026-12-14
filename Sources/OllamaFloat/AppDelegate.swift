import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var ball: FloatingBallController!
    private var chat: ChatWindowController!
    private var menuBar: MenuBarManager!
    private var hotKey: HotKeyManager!
    private lazy var configWindow = ModelConfigWindowController()

    /// 双击 app（或 启动助手.command 里的 open）且应用已在运行时，macOS 会调用这个方法。
    /// 不实现它的话，"再次打开"只会激活这个没有窗口的后台应用，看起来毫无反应。
    /// 语义是"唤出"：无论窗口当前是否可见都显示并聚焦——已经开着时 toggle 会把它藏起来，
    /// 和「启动助手」的提示语正好相反
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        chat.show()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // accessory 模式：不显示 Dock 图标、不抢占系统焦点（与 Info.plist 的 LSUIElement 双保险）
        NSApp.setActivationPolicy(.accessory)
        installEditMenu()

        let chatController = ChatWindowController()
        self.chat = chatController

        // 悬浮球左键、菜单栏、全局热键共用同一个切换动作
        let toggle: () -> Void = { [weak chatController] in
            chatController?.toggle()
        }

        ball = FloatingBallController(onTap: toggle)
        // 悬浮球移动时聊天窗实时跟随；启动时先定位一次
        ball.onFrameChanged = { [weak chatController] frame in
            chatController?.followBall(frame)
        }
        chat.followBall(ball.ballFrame)
        hotKey = HotKeyManager(
            presetID: Settings.shared.hotKeyID,
            onTrigger: toggle
        ) { [weak chatController] message in
            chatController?.setStickyStatus(message)
        }
        hotKey.register()
        menuBar = MenuBarManager(
            onShowChat: toggle,
            onOpenConfig: { [weak self] in self?.configWindow.show() },
            onQuit: { NSApp.terminate(nil) },
            chatController: chatController,
            hotKeyManager: hotKey,
            onExportSession: { [weak chatController] includeAttachments in
                chatController?.exportCurrentSession(includeAttachments: includeAttachments)
            }
        )
    }

    /// LSUIElement / accessory 应用不显示菜单栏，但 AppKit 的标准编辑命令
    /// （⌘V 粘贴 / ⌘C 拷贝 / ⌘X 剪切 / ⌘A 全选）仍依赖 mainMenu 中的菜单项
    /// 来分发按键等价物。不装主菜单时，所有 NSTextField / NSTextView 都收不到
    /// paste: 等 action，表现为"无法复制进去"。
    /// 该菜单在 accessory 模式下不会显示，只为让快捷键生效；
    /// 且刻意不添加带 ⌘Q 的退出项，避免误触退出（退出统一走菜单栏右键）。
    private func installEditMenu() {
        let mainMenu = NSMenu()

        // 第一项作为应用菜单占位（accessory 下不可见）
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        // 这些是 AppKit 的隐式 responder action，没有可直接引用的 Swift 声明，
        // 用 NSSelectorFromString 按 ObjC selector 名解析，避免显式构造 Selector 的告警
        func add(_ title: String, _ action: String, _ key: String) {
            editMenu.addItem(NSMenuItem(title: title,
                                        action: NSSelectorFromString(action),
                                        keyEquivalent: key))
        }
        add("撤销", "undo:", "z")
        add("重做", "redo:", "Z")
        editMenu.addItem(NSMenuItem.separator())
        add("剪切", "cut:", "x")
        add("拷贝", "copy:", "c")
        add("粘贴", "paste:", "v")
        add("全选", "selectAll:", "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    /// 关闭聊天窗口不退出应用，菜单栏与悬浮球继续常驻
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 退出前把聊天记录后台写队列刷完，避免最后一条消息还没落盘
    func applicationWillTerminate(_ notification: Notification) {
        ChatHistoryStore.shared.flush()
    }
}
