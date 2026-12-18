import AppKit

/// 菜单栏图标：左键切换聊天窗口；右键菜单含
/// 「显示聊天窗口 / 模型配置… / 上下文长度 / 呼出快捷键 / 退出程序」。
/// 上下文长度与快捷键改完即时生效，结果借聊天窗状态栏提示（聊天窗没开时只写日志）
final class MenuBarManager: NSObject {
    private let statusItem: NSStatusItem
    private let onShowChat: () -> Void
    private let onOpenConfig: () -> Void
    private let onQuit: () -> Void
    /// 导出当前会话（true = Markdown + 附件 zip）
    private let onExportSession: ((Bool) -> Void)?
    /// 借聊天窗的状态栏显示菜单操作结果
    private weak var chatController: ChatWindowController?
    /// 当前快捷键管理器（读当前预设 / 切换预设）
    private weak var hotKey: HotKeyManager?

    init(onShowChat: @escaping () -> Void,
         onOpenConfig: @escaping () -> Void,
         onQuit: @escaping () -> Void,
         chatController: ChatWindowController? = nil,
         hotKeyManager: HotKeyManager? = nil,
         onExportSession: ((Bool) -> Void)? = nil) {
        self.onShowChat = onShowChat
        self.onOpenConfig = onOpenConfig
        self.onQuit = onQuit
        self.chatController = chatController
        self.hotKey = hotKeyManager
        self.onExportSession = onExportSession
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        guard let button = statusItem.button else { return }
        // 精灵剪影 template 图标：系统自动按深浅色反色，与菜单栏原生图标一致
        if let image = NSImage(named: "spirit_menu") {
            image.isTemplate = true
            button.image = image
        } else if let fallback = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI 助手") {
            fallback.isTemplate = true
            button.image = fallback
        } else {
            button.title = "✦"
        }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "AI 助手 · 左键显示/隐藏 · 右键菜单"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let isRight = NSApp.currentEvent?.type == .rightMouseUp
        NSLog("[OllamaFloat] 菜单栏点击：\(isRight ? "右键" : "左键")")
        if isRight {
            popUpMenu()
        } else {
            onShowChat()
        }
    }

    private func popUpMenu() {
        let menu = NSMenu()

        let showItem = NSMenuItem(title: "显示聊天窗口", action: #selector(showChat), keyEquivalent: "")
        showItem.toolTip = "唤出聊天窗（已打开时隐藏），等同于左键点击菜单栏图标"
        showItem.target = self
        menu.addItem(showItem)

        let configItem = NSMenuItem(title: "模型配置…", action: #selector(openConfig), keyEquivalent: "")
        configItem.toolTip = "管理本地 Ollama 与自定义服务，探测子模型的图片/文件能力"
        configItem.target = self
        menu.addItem(configItem)

        menu.addItem(exportSubmenu())

        menu.addItem(NSMenuItem.separator())
        menu.addItem(contextSubmenu())
        menu.addItem(hotKeySubmenu())
        let promptItem = NSMenuItem(title: "回复风格…", action: #selector(editSystemPrompt), keyEquivalent: "")
        promptItem.toolTip = "编辑每次请求都发给模型的系统提示词，留空则不限定风格"
        promptItem.target = self
        menu.addItem(promptItem)
        menu.addItem(NSMenuItem.separator())

        // 移除 keyEquivalent: "q"：accessory app 下 Cmd+Q 可能被菜单项误捕获导致退出
        let quitItem = NSMenuItem(title: "退出程序", action: #selector(quit), keyEquivalent: "")
        quitItem.toolTip = "退出 NightlingAI（聊天记录会先落盘）"
        quitItem.target = self
        menu.addItem(quitItem)

        // 不把 menu 挂到 statusItem 上，避免系统菜单接管导致左键动作失效
        if let button = statusItem.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
        }
    }

    // MARK: - 导出当前会话

    private func exportSubmenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "导出当前会话", action: nil, keyEquivalent: "")
        parent.toolTip = "把当前聊天内容保存为文件"
        parent.isEnabled = onExportSession != nil
        let submenu = NSMenu()
        let zipItem = NSMenuItem(title: "Markdown + 附件（zip）…",
                                 action: #selector(exportWithAttachments), keyEquivalent: "")
        zipItem.toolTip = "导出 Markdown 对话和所有图片/文件附件，打包成 zip"
        zipItem.target = self
        submenu.addItem(zipItem)
        let mdItem = NSMenuItem(title: "仅 Markdown…",
                                action: #selector(exportMarkdownOnly), keyEquivalent: "")
        mdItem.toolTip = "只导出对话文本为 Markdown 文件，不带附件"
        mdItem.target = self
        submenu.addItem(mdItem)
        parent.submenu = submenu
        return parent
    }

    @objc private func exportWithAttachments() { onExportSession?(true) }

    @objc private func exportMarkdownOnly() { onExportSession?(false) }

    // MARK: - 上下文长度

    /// 上下文长度子菜单：内置 Ollama 每次请求携带的 num_ctx，改完即时生效。
    /// 越大模型记得越多，占内存也越多
    private func contextSubmenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "上下文长度", action: nil, keyEquivalent: "")
        parent.toolTip = "控制本地 Ollama 每次请求携带的历史长度；越大记得越多，内存占用也越高"
        let submenu = NSMenu()
        let current = Settings.shared.localContextLength
        for option in Settings.localContextOptions {
            let item = NSMenuItem(title: "\(option) tokens",
                                  action: #selector(contextLengthChanged(_:)),
                                  keyEquivalent: "")
            item.toolTip = "发送时最多携带 \(option) tokens 的历史；超过会按时间从旧到新裁剪"
            item.target = self
            item.representedObject = option
            item.state = option == current ? .on : .off
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    @objc private func contextLengthChanged(_ sender: NSMenuItem) {
        guard let length = sender.representedObject as? Int else { return }
        Settings.shared.localContextLength = length
        let text = "上下文长度已改为 \(length) tokens"
        NSLog("[OllamaFloat] \(text)")
        chatController?.showMenuNotice(text)
    }

    // MARK: - 呼出快捷键

    /// 快捷键子菜单：切换全局呼出快捷键；当前项打勾，
    /// 注册失败（被占用）的当前项会在标题里注明
    private func hotKeySubmenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "呼出快捷键", action: nil, keyEquivalent: "")
        parent.toolTip = "切换全局呼出聊天窗的快捷键；被占用时当前项会标注未生效"
        let submenu = NSMenu()
        let currentID = hotKey?.currentPreset.id ?? Settings.shared.hotKeyID
        let currentFailed = (hotKey?.registerSucceeded == false) && currentID != "none"
        for preset in HotKeyPresets.all {
            var title = preset.menuTitle
            if preset.id == currentID, currentFailed {
                title += "（未生效，可能被占用）"
            }
            let item = NSMenuItem(title: title,
                                  action: #selector(hotKeyChanged(_:)),
                                  keyEquivalent: "")
            item.toolTip = preset.description.isEmpty ? "不注册全局快捷键，只能点菜单栏/悬浮球" : "按 \(preset.description) 唤出聊天窗"
            item.target = self
            item.representedObject = preset.id
            item.state = preset.id == currentID ? .on : .off
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    @objc private func hotKeyChanged(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = HotKeyPresets.preset(for: id) else { return }
        hotKey?.switchTo(presetID: id)
        let text: String
        if preset.id == "none" {
            text = "已禁用全局快捷键"
        } else if hotKey?.registerSucceeded == true {
            text = "快捷键已切换为 \(preset.description)"
        } else {
            text = "⚠️ \(preset.description) 注册失败（可能被其他应用占用），请换一个"
        }
        NSLog("[OllamaFloat] \(text)")
        chatController?.showMenuNotice(text)
    }

    // MARK: - 回复风格（系统提示词）

    @objc private func editSystemPrompt() {
        let alert = NSAlert()
        alert.messageText = "回复风格"
        alert.informativeText = "这里写给模型的默认要求（可选）。留空则不额外限制。示例：语气自然、简洁，像真人聊天，不要客服腔，不要固定模板。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空")

        let input = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        input.string = Settings.shared.systemPrompt
        input.font = .systemFont(ofSize: 12)
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        scroll.documentView = input
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertThirdButtonReturn {
            Settings.shared.systemPrompt = ""
            chatController?.showMenuNotice("已清空回复风格")
            return
        }
        guard response == .alertFirstButtonReturn else { return }
        Settings.shared.systemPrompt = input.string
        let text = Settings.shared.systemPrompt.isEmpty ? "已清空回复风格" : "回复风格已保存"
        chatController?.showMenuNotice(text)
    }

    // MARK: - 原有动作

    @objc private func showChat() { onShowChat() }

    @objc private func openConfig() { onOpenConfig() }

    @objc private func quit() {
        NSLog("[OllamaFloat] 退出程序被触发")
        onQuit()
    }
}
