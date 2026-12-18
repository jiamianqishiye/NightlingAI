import AppKit
import WebKit
import PDFKit
import UniformTypeIdentifiers

/// 聊天窗口：无边框 + 置顶，重写 canBecomeKey 以支持输入
private final class ChatPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 用户输入中的待发送附件（尚未落盘；发送时才写入 AttachmentStore）
struct PendingAttachment {
    let data: Data
    let fileName: String
    let mimeType: String
    let kind: ChatAttachment.Kind

    var image: NSImage? { NSImage(data: data) }
    var fileExtension: String {
        // 图片以处理后的 MIME 为准：大图可能已从 PNG 转成 JPEG，扩展名必须跟着变
        if kind == .image {
            switch mimeType {
            case "image/png": return "png"
            case "image/jpeg": return "jpg"
            case "image/gif": return "gif"
            case "image/webp": return "webp"
            case "image/tiff": return "tiff"
            case "image/heic": return "heic"
            default: break
            }
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard ext.isEmpty else { return ext }
        switch mimeType {
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/tiff": return "tiff"
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        case "application/json": return "json"
        default: return "bin"
        }
    }
}

/// 输入框：回车发送，Shift+回车换行，Esc 关窗；
/// 支持粘贴/拖入图片或文件（按当前服务的能力开关过滤）
final class InputTextView: NSTextView {
    var onSend: (() -> Void)?
    var onEscape: (() -> Void)?
    /// 上/下方向键在“合适时机”触发（返回 true 表示已接管）
    var onArrowUp: (() -> Bool)?
    var onArrowDown: (() -> Bool)?
    /// 粘贴/拖入附件时回调（由 Controller 落盘并刷新附件条）
    var onAttachments: (([PendingAttachment]) -> Void)?
    /// 附件被拒绝/限制时的提示（由 Controller 显示到状态栏）
    var onNotice: ((String) -> Void)?
    /// 当前服务允许的附件类型（由 Controller 按 provider 配置更新）
    var supportsImages = false
    var supportsFiles = false
    /// 拖拽悬停高亮
    private var dragHighlighted = false

    override func keyDown(with event: NSEvent) {
        // Cmd+V：兜底拦截粘贴（菜单未匹配时也能把剪贴板图片变附件）
        if event.modifierFlags.contains(.command), event.keyCode == 9 {   // 9 = V
            paste(self)
            return
        }
        // 36 = Return, 76 = 数字键盘 Enter
        if event.keyCode == 36 || event.keyCode == 76 {
            if event.modifierFlags.contains(.shift) {
                super.keyDown(with: event)   // 换行
            } else {
                onSend?()                    // 发送
            }
            return
        }
        if event.keyCode == 53 {             // Esc：关闭聊天窗
            onEscape?()
            return
        }
        if event.keyCode == 126 {            // Up
            if onArrowUp?() == true { return }
        }
        if event.keyCode == 125 {            // Down
            if onArrowDown?() == true { return }
        }
        super.keyDown(with: event)
    }

    /// 右键菜单用中文精简版：只保留撤销/重做/剪切/复制/粘贴/全选，
    /// 不再弹出系统默认的英文拼写、语法、语音、自动填充等文本菜单
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: String, _ key: String = "") {
            menu.addItem(NSMenuItem(title: title,
                                    action: NSSelectorFromString(action),
                                    keyEquivalent: key))
        }
        add("撤销", "undo:", "z")
        add("重做", "redo:", "Z")
        menu.addItem(.separator())
        add("剪切", "cut:", "x")
        add("复制", "copy:", "c")
        add("粘贴", "paste:", "v")
        add("全选", "selectAll:", "a")
        return menu
    }

    override func paste(_ sender: Any?) {
        let result = AttachmentExtractor.extract(from: NSPasteboard.general,
                                                 supportsImages: supportsImages,
                                                 supportsFiles: supportsFiles)
        if !result.attachments.isEmpty {
            onAttachments?(result.attachments)
            result.notices.forEach { onNotice?($0) }
            return
        }
        if !result.notices.isEmpty {
            result.notices.forEach { onNotice?($0) }
            return
        }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = AttachmentExtractor.canAccept(from: sender.draggingPasteboard,
                                                      supportsImages: supportsImages,
                                                      supportsFiles: supportsFiles)
        setDragHighlight(accepted)
        return accepted ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = AttachmentExtractor.canAccept(from: sender.draggingPasteboard,
                                                      supportsImages: supportsImages,
                                                      supportsFiles: supportsFiles)
        setDragHighlight(accepted)
        return accepted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDragHighlight(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDragHighlight(false)
        let result = AttachmentExtractor.extract(from: sender.draggingPasteboard,
                                                  supportsImages: supportsImages,
                                                  supportsFiles: supportsFiles)
        result.notices.forEach { onNotice?($0) }
        guard !result.attachments.isEmpty else { return false }
        onAttachments?(result.attachments)
        return true
    }

    /// 拖拽板里是否有当前能力允许的附件（只查类型/体积，不解码内容）
    func dragSupported(_ pasteboard: NSPasteboard) -> Bool {
        AttachmentExtractor.canAccept(from: pasteboard,
                                       supportsImages: supportsImages,
                                       supportsFiles: supportsFiles)
    }

    /// 从剪贴板/拖拽板提取图片或文件，按当前服务的能力开关过滤。
    func collectAttachments(from pasteboard: NSPasteboard) -> [PendingAttachment] {
        AttachmentExtractor.attachments(from: pasteboard,
                                         supportsImages: supportsImages,
                                         supportsFiles: supportsFiles)
    }

    private func setDragHighlight(_ on: Bool) {
        guard dragHighlighted != on else { return }
        dragHighlighted = on
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard dragHighlighted else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5),
                                xRadius: 5, yRadius: 5)
        path.lineWidth = 2
        NSColor(red: 0.627, green: 0.361, blue: 0.941, alpha: 0.9).setStroke()
        path.stroke()
    }
}

/// 附件提取结果：真正采纳的附件 + 需要提示用户的原因（超限/格式不支持等）
struct AttachmentExtraction {
    var attachments: [PendingAttachment] = []
    var notices: [String] = []

    var isEmpty: Bool { attachments.isEmpty }
}

/// 附件提取：把剪贴板/拖拽板里的图片、文件转成待发送附件。
/// 独立成纯逻辑类型，便于单元测试（不依赖 NSTextView / 界面）。
enum AttachmentExtractor {
    static func extract(from pasteboard: NSPasteboard,
                        supportsImages: Bool,
                        supportsFiles: Bool) -> AttachmentExtraction {
        var result = AttachmentExtraction()

        // 文件 URL（Finder 复制的文件、拖入的文件）：先看文件，避免图片文件被重复算成剪贴板图片
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let isImage = imageExtensions.contains(ext)
            guard isImage ? supportsImages : supportsFiles else { continue }
            let (attachment, notice) = readFileAttachment(url)
            if let attachment { result.attachments.append(attachment) }
            if let notice { result.notices.append(notice) }
        }
        if !result.attachments.isEmpty { return result }

        guard pasteboardHasImage(pasteboard) else { return result }
        if !supportsImages {
            // 纯图片剪贴板：明确告诉用户为什么没反应；图文混合则交给默认粘贴
            if pasteboard.types?.contains(.string) != true {
                result.notices.append("当前模型未开启图片输入，已忽略图片")
            }
            return result
        }
        // 图文混合（网页复制等）：优先按文字粘贴，避免把正文弄丢
        guard pasteboard.types?.contains(.string) != true else { return result }

        // 多图：逐项读取，每一项优先 PNG，其次 TIFF
        var found = false
        for item in pasteboard.pasteboardItems ?? [] {
            let png = item.data(forType: .png)
            let tiff = item.data(forType: .tiff)
            guard let data = png ?? tiff else { continue }
            let mime = png != nil ? "image/png" : "image/tiff"
            if data.count > AttachmentLimits.maxRawImageBytes {
                result.notices.append("图片超过 \(AttachmentLimits.readableSize(AttachmentLimits.maxRawImageBytes))，已跳过")
                continue
            }
            if let attachment = makeImageAttachment(data, mimeType: mime) {
                result.attachments.append(attachment)
                found = true
            }
        }
        if !found {
            // 兜底：只声明 public.image 的截图工具
            let images = pasteboard.readObjects(forClasses: [NSImage.self], options: [:]) as? [NSImage] ?? []
            for image in images {
                if let attachment = makeImageAttachment(image) {
                    result.attachments.append(attachment)
                    found = true
                }
            }
        }
        if !found, result.notices.isEmpty {
            result.notices.append("无法读取剪贴板里的图片")
        }
        return result
    }

    /// 兼容旧调用：只取附件，不关心提示
    static func attachments(from pasteboard: NSPasteboard,
                            supportsImages: Bool,
                            supportsFiles: Bool) -> [PendingAttachment] {
        extract(from: pasteboard, supportsImages: supportsImages, supportsFiles: supportsFiles).attachments
    }

    /// 拖拽悬停时使用：只检查类型和体积，不读文件内容、不做图片解码
    static func canAccept(from pasteboard: NSPasteboard,
                          supportsImages: Bool,
                          supportsFiles: Bool) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let isImage = imageExtensions.contains(ext)
            guard isImage ? supportsImages : supportsFiles else { continue }
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let limit = isImage ? AttachmentLimits.maxRawImageBytes : AttachmentLimits.maxFileBytes
            if size <= limit { return true }
        }
        if supportsImages,
           pasteboard.types?.contains(.string) != true,
           pasteboardHasImage(pasteboard) {
            return true
        }
        return false
    }

    private static func pasteboardHasImage(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.availableType(from: [.png, .tiff]) != nil { return true }
        let images = pasteboard.readObjects(forClasses: [NSImage.self], options: [:]) as? [NSImage]
        return images?.isEmpty == false
    }

    /// 读取文件并做体积/图片处理；返回附件或提示
    static func readFileAttachment(_ url: URL) -> (PendingAttachment?, String?) {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let kind: ChatAttachment.Kind = imageExtensions.contains(ext) ? .image : .file
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0

        if kind == .image {
            guard size <= AttachmentLimits.maxRawImageBytes else {
                return (nil, "图片 \(name) 超过 \(AttachmentLimits.readableSize(AttachmentLimits.maxRawImageBytes))，已跳过")
            }
            guard let raw = try? Data(contentsOf: url),
                  let processed = AttachmentImageProcessor.process(data: raw,
                                                                  mimeType: mimeType(forExtension: ext)) else {
                return (nil, "无法处理图片 \(name)")
            }
            return (PendingAttachment(data: processed.data, fileName: name,
                                      mimeType: processed.mimeType, kind: .image), nil)
        }

        guard size <= AttachmentLimits.maxFileBytes else {
            return (nil, "文件 \(name) 超过 \(AttachmentLimits.readableSize(AttachmentLimits.maxFileBytes))，已跳过")
        }
        guard let data = try? Data(contentsOf: url) else {
            return (nil, "无法读取文件 \(name)")
        }
        return (PendingAttachment(data: data, fileName: name,
                                  mimeType: mimeType(forExtension: ext), kind: .file), nil)
    }

    /// 兼容旧调用：直接返回附件（超限/读取失败时为 nil）
    static func makeFileAttachment(_ url: URL) -> PendingAttachment? {
        readFileAttachment(url).0
    }

    private static func makeImageAttachment(_ data: Data, mimeType: String) -> PendingAttachment? {
        guard let processed = AttachmentImageProcessor.process(data: data, mimeType: mimeType) else {
            return nil
        }
        let ext = processed.mimeType == "image/jpeg" ? "jpg" : "png"
        return PendingAttachment(data: processed.data,
                                 fileName: "Pasted Image.\(ext)",
                                 mimeType: processed.mimeType, kind: .image)
    }

    private static func makeImageAttachment(_ image: NSImage) -> PendingAttachment? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return makeImageAttachment(png, mimeType: "image/png")
    }

    private static let imageExtensions: Set<String> =
        ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif", "heic"]

    static func mimeType(forExtension ext: String) -> String {
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "txt", "md", "markdown", "log": return "text/plain"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "html", "htm": return "text/html"
        case "xml": return "application/xml"
        default: return "application/octet-stream"
        }
    }
}

/// 附件条中的一项：缩略图（图片）或 📄 + 文件名 + 删除按钮
private final class AttachmentChipView: NSView {
    private let attachment: PendingAttachment
    var onRemove: (() -> Void)?

    init(attachment: PendingAttachment) {
        self.attachment = attachment
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 28))
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 28) }

    private func build() {
        if let image = attachment.image {
            let icon = NSImageView(frame: NSRect(x: 2, y: 2, width: 24, height: 24))
            icon.imageScaling = .scaleProportionallyDown
            icon.image = image
            addSubview(icon)
        } else {
            let icon = NSTextField(labelWithString: "📄")
            icon.frame = NSRect(x: 2, y: 2, width: 24, height: 24)
            icon.alignment = .center
            icon.font = .systemFont(ofSize: 15)
            icon.textColor = .secondaryLabelColor
            addSubview(icon)
        }

        let name = NSTextField(labelWithString: attachment.fileName)
        name.frame = NSRect(x: 30, y: 7, width: 104, height: 15)
        name.font = .systemFont(ofSize: 11)
        name.textColor = .white
        name.lineBreakMode = .byTruncatingMiddle
        addSubview(name)

        let remove = NSButton(title: "✕", target: self, action: #selector(removeTapped))
        remove.frame = NSRect(x: 136, y: 7, width: 14, height: 14)
        remove.bezelStyle = .inline
        remove.font = .systemFont(ofSize: 9)
        remove.toolTip = "移除此附件（只影响待发送消息）"
        addSubview(remove)
    }

    @objc private func removeTapped() { onRemove?() }
}

/// 标题栏空白处可拖动窗口。
/// 拖动手法与悬浮球一致：记下「鼠标全局坐标 - 窗口原点」的固定差值，
/// 拖动时用 当前鼠标坐标 - 差值 定位（不用 deltaX/deltaY，悬浮窗上会累积误差）
private final class DragBarView: NSView {
    private var dragOffset: NSPoint?
    private var didDrag = false

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - win.frame.origin.x,
                             y: mouse.y - win.frame.origin.y)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window, let offset = dragOffset else { return }
        didDrag = true
        let mouse = NSEvent.mouseLocation
        win.setFrameOrigin(NSPoint(x: mouse.x - offset.x,
                                   y: mouse.y - offset.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragOffset = nil
    }
}

/// 扁平幽灵按钮：无边框文字按钮，悬停时轻微提亮（标题栏统一视觉）
private final class GhostButton: NSButton {
    private var trackingArea: NSTrackingArea?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        font = NSFont.systemFont(ofSize: 11)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingArea == nil {
            let area = NSTrackingArea(rect: bounds,
                                      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            trackingArea = area
        }
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

/// 快捷动作胶囊：圆角浅底，悬停轻微提亮
private final class PillButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private let normalBg = NSColor.white.withAlphaComponent(0.055).cgColor
    private let hoverBg = NSColor.white.withAlphaComponent(0.13).cgColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = normalBg
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingArea == nil {
            let area = NSTrackingArea(rect: bounds,
                                      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            trackingArea = area
        }
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = hoverBg
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = normalBg
    }
}

/// 流式文本累加容器，避免在并发闭包里直接捕获 var
private final class TextBox {
    var value = ""
}

/// 标记首个正文 chunk 是否已到达，用于切换状态提示
private final class BoolFlag {
    var value = false
}

/// 最近一次收到 chunk 的时间（空闲超时看门狗用）
private final class TimeStamp {
    var value = Date()
}

/// 400x600 聊天窗口控制器
final class ChatWindowController: NSObject, WKNavigationDelegate, NSTextViewDelegate, WKScriptMessageHandler {
    private let width: CGFloat = 400
    private let height: CGFloat = 600

    private let window: ChatPanelWindow
    private let webView: WKWebView
    private let inputView: InputTextView
    private let modelPopup: NSPopUpButton
    /// 输入框历史草稿：用于 ↑/↓ 在历史提问与当前草稿之间切换
    private var inputDraft: String = ""
    private var inputHistoryIndex: Int? = nil
    private let sendButton: NSButton

    /// 所有会话（按更新时间倒序）与当前打开的会话
    private var sessions: [ChatSession] = []
    private var currentSessionID: UUID?

    /// 思考模式下拉选择（快速·2 / ·4 / ·8 / 正常 / 深度，直接选不循环）
    private let thinkPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 历史按钮与弹出列表
    private let historyButton = GhostButton(title: "历史", target: nil, action: nil)
    private let historyPopover = NSPopover()
    private let historyVC = HistoryListViewController()

    private var messages: [ChatMessage] = []
    private var isStreaming = false
    /// 需要特别提醒一件事时设置（如快捷键注册失败）：在聊天窗下次显示时显示一次，不反复打扰。
    /// 优先级高于模型列表的常规提示；设回 nil 表示没有
    private var stickyStatus: String?
    private var stickyStatusPending = false
    /// 消息区页面是否加载完成（页面未就绪时往里写状态会丢失）
    private var webViewReady = false
    /// 自定义服务的模型名集合与归属映射：下拉框切换时据此判断来源并激活对应配置
    private var customModelTitles: Set<String> = []
    private var customModelOwners: [String: UUID] = [:]
    /// 请求代号：每次发送自增，用于丢弃超时后迟到的旧响应，避免污染新对话
    private var requestGeneration: UInt64 = 0
    /// 当前进行中的生成任务，超时或新请求时可取消
    private var generationTask: Task<Void, Never>?
    /// 空闲超时（秒）：连续这么久没有任何输出才判超时——长回复只要在出字就不会被掐
    private let idleTimeout: TimeInterval = 120
    /// 本次生成累计的文本（停止/超时时用于保留半截内容）
    private var currentAccumulated: TextBox?
    /// 输入框占位提示（空内容时显示）
    private var inputPlaceholder: NSTextField?
    // MARK: - 附件（P1）
    /// 待发送附件（发送时落盘并拼进消息）
    private var pendingAttachments: [PendingAttachment] = []
    /// 内置 Ollama 当前模型是否支持视觉（/api/show 探测结果）；自定义服务不用它
    private var builtinVisionSupported = false
    /// 探测对应的模型名，切换模型后旧结果立即失效
    private var builtinVisionModel: String?
    /// 自定义模型后台能力探测任务；切换模型时取消上一轮，避免旧结果覆盖新模型
    private var customCapabilityTask: Task<Void, Never>?
    /// 正在探测的自定义模型缓存键（协议|地址|模型）
    private var customCapabilityKey: String?
    /// 📎 选择按钮与附件条容器（附件条放在横向滚动视图里，多附件不会挤出窗口）
    private let attachButton = GhostButton(title: "📎", target: nil, action: nil)
    private let attachmentBar = NSStackView()
    private let attachmentScroll = NSScrollView()
    /// 底部输入区总高度：基础 150（卡片 134），带附件时 184（卡片 168）
    private let composerBaseHeight: CGFloat = 150
    private let composerExpandedHeight: CGFloat = 184
    private var inputArea: NSView?
    private var inputScroll: NSScrollView?
    /// 输入卡片（圆角容器）：快捷动作、附件、输入框、工具行都收在里面
    private let composerCard = NSView()
    /// 卡片顶部的快捷动作条（点击插入 /总结、/翻译 等命令）
    private let quickActionBar = NSView()
    /// 会话动作按钮（重试 / 重新生成 / 编辑上一条）放在网页消息区末尾的状态栏，
    /// 由 LocalHTML 里的 retryBtn / regenBtn / editBtn 承接，点击经 WKWebView 桥回到原生逻辑

    var isVisible: Bool { window.isVisible }

    override init() {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 600)
        self.window = ChatPanelWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        self.webView = WKWebView(frame: .zero)
        self.inputView = InputTextView(frame: .zero)
        self.modelPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        self.sendButton = NSButton(frame: .zero)
        super.init()
        buildUI()
        configureWindow()
        setupHistoryUI()
        updateAttachmentUI()
        refreshModelCapabilities()
        // 模型配置变更后刷新下拉框与状态
        NotificationCenter.default.addObserver(
            self, selector: #selector(providerChanged),
            name: .ollamaFloatProviderChanged, object: nil
        )
        // 能力探测结果（设置窗口 / 后台）更新后，立即校正附件入口
        NotificationCenter.default.addObserver(
            self, selector: #selector(capabilitiesChanged),
            name: .ollamaFloatCapabilitiesChanged, object: nil
        )
        // 任一存储（历史/配置/密钥）写盘失败时收到提示
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveFailed(_:)),
            name: .ollamaFloatSaveFailed, object: nil
        )

        // 载入会话并恢复上次打开的会话（找不到则取最新一个）
        sessions = ChatHistoryStore.shared.loadSessions()
        if let saved = Settings.shared.currentSessionID,
           let uuid = UUID(uuidString: saved),
           sessions.contains(where: { $0.id == uuid }) {
            currentSessionID = uuid
        } else {
            currentSessionID = sessions.first?.id
        }
        messages = currentSession?.messages ?? []

        // 「重试」按钮从网页侧发回原生的单向消息桥
        webView.configuration.userContentController.add(self, name: "retry")
        webView.configuration.userContentController.add(self, name: "regenerate")
        webView.configuration.userContentController.add(self, name: "editLast")
        webView.loadHTMLString(LocalHTML.string, baseURL: nil)
    }

    /// 删掉已无消息引用的附件文件，避免磁盘越积越多
    private func cleanupOrphanAttachments() {
        var referenced = Set<String>()
        for session in sessions {
            for message in session.messages {
                for attachment in message.attachments {
                    referenced.insert(attachment.storedName)
                }
            }
        }
        AttachmentStore.shared.removeOrphans(keeping: referenced)
    }

    /// 当前会话（计算属性，避免各处重复查找）
    private var currentSession: ChatSession? {
        guard let id = currentSessionID else { return nil }
        return sessions.first { $0.id == id }
    }

    // MARK: - UI 构建

    private func buildUI() {
        let topBarHeight: CGFloat = 44
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        content.wantsLayer = true
        // 配色跟随悬浮球：暗紫黑底（#181420），圆角描边让窗口更像现代卡片
        content.layer?.backgroundColor = NSColor(red: 0.094, green: 0.078, blue: 0.125, alpha: 1).cgColor
        content.layer?.cornerRadius = 14
        content.layer?.masksToBounds = true
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        window.contentView = content

        /// 图标按钮统一用 SF Symbols（系统无该符号时退回文字）
        func styleIcon(_ button: NSButton, symbol: String, fallback: String,
                       tint: NSColor, tooltip: String) {
            button.toolTip = tooltip
            button.setAccessibilityLabel(tooltip)
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
                let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                button.image = image.withSymbolConfiguration(config)
                button.imagePosition = .imageOnly
                button.contentTintColor = tint
                button.title = ""
            } else {
                button.title = fallback
                button.attributedTitle = NSAttributedString(
                    string: fallback,
                    attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                 .foregroundColor: tint])
            }
        }

        // 顶部栏（44pt）：左侧模型选择，右侧历史 / 新对话 / 关闭。
        // 思考模式移到输入卡片工具行，顶栏只留最常用的导航
        let bar = DragBarView(frame: NSRect(x: 0, y: height - topBarHeight, width: width, height: topBarHeight))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(red: 0.125, green: 0.102, blue: 0.173, alpha: 1).cgColor
        content.addSubview(bar)

        let barIconTint = NSColor(red: 0.80, green: 0.77, blue: 0.88, alpha: 1)
        modelPopup.frame = NSRect(x: 10, y: 10, width: 88, height: 24)
        modelPopup.isBordered = false
        modelPopup.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        modelPopup.toolTip = "选择聊天使用的模型；悬浮显示当前模型服务"
        modelPopup.addItem(withTitle: Settings.shared.model)
        updateModelPopupWidth()
        modelPopup.target = self
        modelPopup.action = #selector(modelChanged(_:))
        bar.addSubview(modelPopup)

        historyButton.frame = NSRect(x: width - 104, y: 10, width: 26, height: 24)
        styleIcon(historyButton, symbol: "clock.arrow.circlepath", fallback: "历",
                  tint: barIconTint, tooltip: "历史会话")
        historyButton.target = self
        historyButton.action = #selector(showHistory)
        bar.addSubview(historyButton)

        let clearButton = GhostButton(title: "＋", target: self, action: #selector(clearChat))
        clearButton.frame = NSRect(x: width - 70, y: 10, width: 26, height: 24)
        styleIcon(clearButton, symbol: "square.and.pencil", fallback: "＋",
                  tint: barIconTint, tooltip: "新对话")
        bar.addSubview(clearButton)

        let closeButton = GhostButton(title: "✕", target: self, action: #selector(closeTapped))
        closeButton.frame = NSRect(x: width - 38, y: 10, width: 26, height: 24)
        styleIcon(closeButton, symbol: "xmark", fallback: "✕",
                  tint: NSColor(red: 0.70, green: 0.67, blue: 0.78, alpha: 1), tooltip: "关闭窗口（Esc）")
        bar.addSubview(closeButton)

        // 消息展示区（WKWebView，内嵌渲染模板）
        webView.frame = NSRect(x: 0, y: composerBaseHeight, width: width,
                               height: height - composerBaseHeight - topBarHeight)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        content.addSubview(webView)

        // 底部输入区：容器保持底色，内部放一张圆角输入卡片（快捷胶囊 / 附件 / 输入框 / 工具行）
        let inputArea = NSView(frame: NSRect(x: 0, y: 0, width: width, height: composerBaseHeight))
        inputArea.wantsLayer = true
        inputArea.layer?.backgroundColor = NSColor(red: 0.094, green: 0.078, blue: 0.125, alpha: 1).cgColor
        content.addSubview(inputArea)
        self.inputArea = inputArea

        composerCard.wantsLayer = true
        composerCard.layer?.backgroundColor = NSColor(red: 0.141, green: 0.114, blue: 0.188, alpha: 1).cgColor
        composerCard.layer?.cornerRadius = 14
        composerCard.layer?.borderWidth = 1
        composerCard.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        inputArea.addSubview(composerCard)

        // 快捷动作：卡片顶部一排轻量胶囊（不再单独占一条工具栏）
        compositionQuickActions()

        // 附件条：有附件时显示，横向排列（缩略图 + 文件名 + ×）。
        // 放进横向滚动视图，多附件时不会挤出卡片
        attachmentBar.orientation = .horizontal
        attachmentBar.spacing = 6
        attachmentBar.distribution = .fill
        attachmentBar.alignment = .centerY
        attachmentBar.autoresizingMask = []

        attachmentScroll.hasHorizontalScroller = true
        attachmentScroll.hasVerticalScroller = false
        attachmentScroll.autohidesScrollers = true
        attachmentScroll.drawsBackground = false
        attachmentScroll.borderType = .noBorder
        attachmentScroll.documentView = attachmentBar
        composerCard.addSubview(attachmentScroll)

        // 📎 选择图片/文件（放在输入卡片工具行最左）
        attachButton.target = self
        attachButton.action = #selector(chooseAttachment)
        styleIcon(attachButton, symbol: "paperclip", fallback: "📎",
                  tint: NSColor(red: 0.72, green: 0.68, blue: 0.82, alpha: 1),
                  tooltip: "添加图片或文件")
        composerCard.addSubview(attachButton)

        // 思考模式下拉：放在输入卡片工具行，和附件按钮一组
        thinkPopup.frame = .zero
        thinkPopup.isBordered = false
        thinkPopup.font = NSFont.systemFont(ofSize: 11)
        thinkPopup.target = self
        thinkPopup.action = #selector(thinkModeChanged(_:))
        for item in Self.thinkModeItems {
            let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            menuItem.representedObject = item.id
            menuItem.toolTip = item.tip
            thinkPopup.menu?.addItem(menuItem)
        }
        composerCard.addSubview(thinkPopup)
        selectCurrentThinkMode()
        updateThinkModeTooltip()

        // 输入框：无边框，融进卡片里
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay

        inputView.autoresizingMask = [.width]
        inputView.isRichText = false
        inputView.font = NSFont.systemFont(ofSize: 13)
        inputView.textColor = NSColor(red: 0.93, green: 0.92, blue: 0.95, alpha: 1)
        inputView.backgroundColor = .clear
        inputView.drawsBackground = false
        inputView.textContainerInset = .zero
        inputView.insertionPointColor = .white
        inputView.onSend = { [weak self] in self?.sendTapped() }
        inputView.onEscape = { [weak self] in self?.hide() }
        inputView.onArrowUp = { [weak self] in
            guard let self else { return false }
            return self.editPreviousUserMessage()
        }
        inputView.onArrowDown = { [weak self] in
            guard let self else { return false }
            return self.editNextUserMessage()
        }
        inputView.onAttachments = { [weak self] in self?.addPendingAttachments($0) }
        inputView.onNotice = { [weak self] in self?.showAttachmentNotice($0) }
        inputView.delegate = self
        inputView.registerForDraggedTypes([.fileURL, .png, .tiff])
        scroll.documentView = inputView
        composerCard.addSubview(scroll)
        self.inputScroll = scroll

        // 输入框占位提示：无内容时显示；用约束钉在输入区左上角，高度变化时不与框体错位
        let placeholder = NSTextField(labelWithString: "输入消息…")
        placeholder.font = .systemFont(ofSize: 13)
        placeholder.textColor = NSColor(red: 0.48, green: 0.44, blue: 0.56, alpha: 1)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        composerCard.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 2),
            placeholder.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8)
        ])
        inputPlaceholder = placeholder

        // 发送键：圆形主色按钮（亮紫 #7c4dff），生成中变成红色停止键
        sendButton.isBordered = false
        sendButton.wantsLayer = true
        sendButton.layer?.cornerRadius = 15
        sendButton.layer?.masksToBounds = true
        sendButton.focusRingType = .none
        sendButton.target = self
        sendButton.action = #selector(sendOrStop)
        composerCard.addSubview(sendButton)
        updateSendButton(streaming: false)

        layoutInputArea()
    }

    /// 模型下拉宽度按当前模型名自适应：文字短就收窄，名字长则放宽，
    /// 但最多到右侧按钮前，避免遮挡「历史 / 新对话 / 关闭」
    private func updateModelPopupWidth() {
        let title = modelPopup.titleOfSelectedItem ?? Settings.shared.model ?? ""
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let wanted = textWidth + 34   // 下拉箭头 + 左右内边距
        let maxWidth = width - 122    // x=10 起算，右侧按钮从 width-104 开始
        modelPopup.frame.size.width = min(max(wanted, 88), maxWidth)
    }

    /// 生成输入卡片顶部的快捷动作胶囊
    private func compositionQuickActions() {
        composerCard.addSubview(quickActionBar)
        for (index, template) in Self.quickActionTemplates.enumerated() {
            let pill = PillButton(title: template.title, target: self,
                                  action: #selector(quickActionTapped(_:)))
            pill.tag = index
            pill.toolTip = "插入 \(template.command)（也可直接在输入框输入）"
            pill.attributedTitle = NSAttributedString(
                string: template.title,
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                             .foregroundColor: NSColor(red: 0.84, green: 0.80, blue: 0.99, alpha: 1)])
            quickActionBar.addSubview(pill)
        }
    }


    /// 输入区布局：底部 8pt 外边距 + 圆角卡片；带附件时卡片加高 34pt 显示附件条。
    /// 消息区贴在输入区上方，快捷胶囊在卡片顶部，工具行在卡片底部。
    private func layoutInputArea() {
        guard let inputArea = inputArea, let scroll = inputScroll else { return }
        let topBarHeight: CGFloat = 44
        let expanded = !pendingAttachments.isEmpty
        let areaH = expanded ? composerExpandedHeight : composerBaseHeight
        let cardH = areaH - 16
        let cardW = width - 16

        inputArea.frame = NSRect(x: 0, y: 0, width: width, height: areaH)
        composerCard.frame = NSRect(x: 8, y: 8, width: cardW, height: cardH)
        webView.frame = NSRect(x: 0, y: areaH, width: width,
                               height: height - areaH - topBarHeight)

        // 快捷胶囊：卡片顶部一排，等分宽度
        let chipsInset: CGFloat = 10
        let chipGap: CGFloat = 5
        let chipW = (cardW - chipsInset * 2 -
                     CGFloat(Self.quickActionTemplates.count - 1) * chipGap) /
                    CGFloat(Self.quickActionTemplates.count)
        let chipY = cardH - 32
        quickActionBar.frame = NSRect(x: chipsInset, y: chipY,
                                      width: cardW - chipsInset * 2, height: 22)
        for button in quickActionBar.subviews.compactMap({ $0 as? NSButton }) {
            button.frame = NSRect(x: CGFloat(button.tag) * (chipW + chipGap), y: 0,
                                  width: chipW, height: 22)
        }

        // 附件条：位于快捷胶囊下方，只在有附件时占高度
        let attachY = cardH - 64
        attachmentScroll.frame = NSRect(x: 10, y: attachY, width: cardW - 20, height: 28)

        // 输入框：卡片中部；上方给快捷胶囊/附件条留位置，下方给工具行留 36pt
        let inputLimit = expanded ? (attachY - 6) : (chipY - 6)
        let inputY: CGFloat = 36
        let inputH = max(40, inputLimit - inputY)
        scroll.frame = NSRect(x: 10, y: inputY, width: cardW - 20, height: inputH)
        inputView.frame = NSRect(origin: .zero,
                                 size: NSSize(width: cardW - 20 - 16, height: inputH - 2))

        // 工具行：📎 + 思考模式（左），圆形发送键（右）；
        // 会话动作按钮已放到消息区末尾的状态栏，不再占输入卡片空间
        attachButton.frame = NSRect(x: 10, y: 8, width: 24, height: 24)
        thinkPopup.frame = NSRect(x: 38, y: 8, width: 78, height: 24)
        sendButton.frame = NSRect(x: cardW - 40, y: 7, width: 30, height: 30)
    }

    private func configureWindow() {
        window.backgroundColor = .clear
        window.isOpaque = true
        window.hasShadow = true
        // 界面全部自绘深色，固定深色外观保证按钮文字/控件用浅色 labelColor
        window.appearance = NSAppearance(named: .darkAqua)
        // accessory app 失焦时不隐藏，否则弹出聊天窗后一切换应用窗口就没了
        window.hidesOnDeactivate = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.orderOut(nil)   // 默认隐藏
    }

    // MARK: - 会话管理

    private func setupHistoryUI() {
        historyVC.onOpen = { [weak self] session in
            self?.openSession(session)
        }
        historyVC.onDelete = { [weak self] session in
            self?.deleteSession(session)
        }
        historyPopover.contentViewController = historyVC
        historyPopover.behavior = .transient
        historyPopover.animates = false
    }

    /// 把当前消息写回当前会话并落盘；无当前会话时按首条消息新建
    private func persistCurrentSession() {
        guard !messages.isEmpty else { return }

        if let id = currentSessionID, let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].messages = messages
            sessions[idx].title = ChatSession.makeTitle(from: messages)
            sessions[idx].updatedAt = Date()
        } else {
            let session = ChatSession(title: ChatSession.makeTitle(from: messages), messages: messages)
            sessions.insert(session, at: 0)
            currentSessionID = session.id
            Settings.shared.currentSessionID = session.id.uuidString
        }
        // 按更新时间重排
        sessions.sort { $0.updatedAt > $1.updatedAt }
        ChatHistoryStore.shared.saveSessions(sessions)
    }

    /// 打开历史会话：先存好当前会话，再切换并重载消息
    private func openSession(_ session: ChatSession) {
        guard !isStreaming else {
            callJS("setStatus", ["生成中，请稍后再切换对话"])
            return
        }
        persistCurrentSession()
        historyPopover.close()

        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        currentSessionID = session.id
        Settings.shared.currentSessionID = session.id.uuidString
        messages = sessions[idx].messages
        // 刷新消息区（didFinish 会用当前 messages 调 loadHistory）
        webView.loadHTMLString(LocalHTML.string, baseURL: nil)
    }

    /// 删除会话：确认已在列表控制器完成，这里执行落盘 + 界面同步
    private func deleteSession(_ session: ChatSession) {
        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: idx)
        ChatHistoryStore.shared.saveSessions(sessions)
        cleanupOrphanAttachments()

        // 若删的是当前会话，切到最新一个；没有则空对话
        if currentSessionID == session.id {
            currentSessionID = sessions.first?.id
            Settings.shared.currentSessionID = currentSessionID?.uuidString
            messages = currentSession?.messages ?? []
            webView.loadHTMLString(LocalHTML.string, baseURL: nil)
        }
        // 同步列表界面
        historyVC.reload(sessions)
    }

    @objc private func showHistory() {
        historyVC.reload(sessions)
        historyPopover.show(relativeTo: historyButton.bounds, of: historyButton, preferredEdge: .minY)
    }

    // MARK: - 导出

    /// 导出当前会话：Markdown，或 Markdown + 附件 zip
    func exportCurrentSession(includeAttachments: Bool) {
        // 先把内存中的最新消息写回会话，保证导出内容与界面一致
        persistCurrentSession()
        let session: ChatSession
        if let current = currentSession {
            session = current
        } else {
            session = ChatSession(title: ChatSession.makeTitle(from: messages), messages: messages)
        }
        guard !session.messages.isEmpty else {
            callJS("setStatus", ["当前没有可导出的消息"])
            return
        }
        if !window.isVisible { show() }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = includeAttachments ? "导出会话（Markdown + 附件）" : "导出会话（Markdown）"
        let base = SessionExporter.sanitizeFileName(session.title.isEmpty ? "会话" : session.title)
        if includeAttachments {
            panel.nameFieldStringValue = base + ".zip"
            panel.allowedContentTypes = [.zip]
        } else {
            panel.nameFieldStringValue = base + ".md"
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self = self else { return }
            do {
                try SessionExporter.write(session: session,
                                          includeAttachments: includeAttachments,
                                          to: url)
                self.callJS("setStatus", ["已导出：\(url.lastPathComponent)"])
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                self.callJS("setStatus", ["⚠️ 导出失败：\(error.localizedDescription)"])
            }
        }
    }

    // MARK: - 显示 / 隐藏

    /// 让聊天窗锚定到悬浮球旁边（球中心所在屏幕内），球拖拽时实时跟随
    func followBall(_ ballFrame: NSRect) {
        // 始终跟随悬浮球：即使手动拖过聊天窗，只要球一动就重新锚定过去
        let center = NSPoint(x: ballFrame.midX, y: ballFrame.midY)
        let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let gap: CGFloat = 12
        var x: CGFloat
        // 优先放球左侧；左侧空间不足则放右侧；都不够则贴屏幕边缘
        let leftX = ballFrame.minX - gap - width
        let rightX = ballFrame.maxX + gap
        if leftX >= visible.minX {
            x = leftX
        } else if rightX + width <= visible.maxX {
            x = rightX
        } else {
            x = min(max(ballFrame.minX - gap - width, visible.minX), visible.maxX - width)
        }
        // 垂直方向：以球中心为参考，让窗口落在屏幕内
        var y = ballFrame.midY - height / 2
        y = min(max(y, visible.minY), visible.maxY - height)

        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func show() {
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 必须用 window.makeFirstResponder，不要用异步的 inputView.becomeFirstResponder
        // 后者在 accessory app 的 borderless window 上会触发 AppKit 崩溃
        window.makeFirstResponder(inputView)
        refreshModels()
        flushStickyStatus()
    }

    func hide() { window.orderOut(nil) }

    func toggle() { isVisible ? hide() : show() }

    /// 设置一条需要用户知道的提醒（nil = 没有提醒）。
    /// 聊天窗可见时立刻显示；不可见时留到下次显示时显示一次，不反复打扰
    func setStickyStatus(_ text: String?) {
        stickyStatus = text
        stickyStatusPending = (text != nil)
        // 提醒被撤掉时，如果聊天窗正显示着，就把状态栏清空
        if text == nil, window.isVisible, webViewReady, !isStreaming {
            callJS("setStatus", [""])
        }
        if window.isVisible { flushStickyStatus() }
    }

    /// 有待显示的提醒就写到状态栏；页面还没加载完时不动，等 didFinish 再调一次
    private func flushStickyStatus() {
        guard window.isVisible, webViewReady, !isStreaming,
              stickyStatusPending, let sticky = stickyStatus else { return }
        callJS("setStatus", [sticky])
        stickyStatusPending = false
    }

    /// 菜单栏操作（如修改上下文长度）后的即时提示：只在聊天窗可见时显示
    func showMenuNotice(_ text: String) {
        guard window.isVisible, webViewReady else { return }
        callJS("setStatus", [text])
    }

    @objc private func closeTapped() { hide() }

    // MARK: - 思考模式下拉选择（五档，直接选不循环）

    private struct ThinkModeItem {
        let id: String
        let title: String
        let tip: String
        let hint: String
    }

    /// 五档模式：显示文案与原循环按钮一致，选中即生效
    private static let thinkModeItems: [ThinkModeItem] = [
        ThinkModeItem(id: "fast2", title: "⚡ 快速·2",
                      tip: "快速：只带最近 2 条历史，最快",
                      hint: "已切换：快速（只带最近 2 条历史，最快）"),
        ThinkModeItem(id: "fast4", title: "⚡ 快速·4",
                      tip: "快速：只带最近 4 条历史",
                      hint: "已切换：快速（只带最近 4 条历史）"),
        ThinkModeItem(id: "fast8", title: "⚡ 快速·8",
                      tip: "快速：只带最近 8 条历史，长对话不再变慢",
                      hint: "已切换：快速（只带最近 8 条历史，长对话不再变慢）"),
        ThinkModeItem(id: "normal", title: "💬 正常",
                      tip: "正常：完整历史（思考过程与正文分开显示）",
                      hint: "已切换：正常（完整历史，思考与正文分开）"),
        ThinkModeItem(id: "deep", title: "🧠 深度",
                      tip: "深度：思考模式，较慢，适合复杂推理",
                      hint: "已切换：深度思考（较慢）")
    ]

    /// 按当前设置选中下拉项
    private func selectCurrentThinkMode() {
        let current = Settings.shared.thinkMode
        let index = Self.thinkModeItems.firstIndex { $0.id == current.rawValue } ?? 3  // 未知值回落到"正常"
        thinkPopup.selectItem(at: index)
    }

    /// 思考模式下拉的悬浮提示：当前档位 + 具体含义
    private func updateThinkModeTooltip() {
        let item = thinkPopup.selectedItem
        thinkPopup.toolTip = item?.toolTip ?? "切换回复模式与携带的历史长度"
    }

    @objc private func thinkModeChanged(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem,
              let modeID = item.representedObject as? String else { return }
        guard !isStreaming else {
            callJS("setStatus", ["生成中，请稍后再切换模式"])
            selectCurrentThinkMode()   // 回退显示到实际生效的模式
            return
        }
        let selected = Self.thinkModeItems.first { $0.id == modeID }
        Settings.shared.thinkMode = ThinkMode(rawValue: modeID) ?? .normal
        updateThinkModeTooltip()
        // 立即生效：发送链路直接读 Settings.shared.thinkMode，此处只更新提示与深度模式提醒
        callJS("setStatus", [selected?.hint ?? "已切换模式"])
        if modeID == "deep" { refreshDeepModeNotice() }
    }

    // MARK: - 模型切换

    @objc private func modelChanged(_ sender: NSPopUpButton) {
        // 保险：点到分组标题/分隔线时不算切换，回退显示实际生效的模型
        guard let item = sender.selectedItem,
              item.isEnabled, !item.title.hasPrefix("──") else {
            if sender.indexOfItem(withTitle: Settings.shared.model) >= 0 {
                sender.selectItem(withTitle: Settings.shared.model)
            }
            return
        }
        let title = item.title
        Settings.shared.model = title
        updateModelPopupWidth()
        let isCustom = customModelTitles.contains(title)
        Settings.shared.modelSource = isCustom ? .custom : .local
        // 同步"当前服务"：本地 → 回内置 Ollama；自定义 → 激活归属配置（分组列表不受影响）
        ModelServiceRouter.shared.syncActiveProvider(isCustom: isCustom, ownerID: customModelOwners[title])
        updateAttachmentUI()
        refreshModelCapabilities()
        callJS("setStatus", ["已切换模型：\(title)（\(isCustom ? "自定义服务" : "本地 Ollama")）"])
    }

    @objc private func providerChanged() {
        refreshModels(force: true)   // 配置变更：绕过缓存强制刷新
        updateAttachmentUI()
        refreshModelCapabilities()
    }

    /// 能力探测结果更新（通知可能在主线程发出，直接刷新附件入口）
    @objc private func capabilitiesChanged() {
        updateAttachmentUI()
    }

    /// 分组拉取模型：自定义配置的远端模型在上，内置 Ollama 本地模型始终在下方。
    /// force=false 时 5 分钟内走缓存（开窗不再重复拉远端）；配置变更后 force 刷新
    private func refreshModels(force: Bool = false) {
        // 顶栏模型下拉的悬浮提示显示当前生效服务，不再往消息区状态栏写常驻文字
        modelPopup.toolTip = "当前模型服务：\(ModelServiceRouter.shared.currentDescription)"
        Task { [weak self] in
            guard let self = self else { return }
            // 自定义列表来自所有已配置服务（与"当前服务哪个"解耦）；
            // 任一配置拉取失败只跳过该配置，不影响本地模型展示
            let result = await ModelServiceRouter.shared.customModelOwners(force: force)
            let custom = result.models
            let customError = result.error
            var local: [String] = []
            var localError: String?
            do { local = try await ModelServiceRouter.shared.localModels() }
            catch { local = []; localError = error.localizedDescription }

            await MainActor.run {
                // 单一事实源：有激活的自定义配置 → 下拉框对齐到它的模型（与状态栏一致）；
                // 否则用上次下拉框选择
                let activeModel = ModelServiceRouter.shared.activeCustomModelName
                let current: String
                if let p = activeModel, custom.contains(p) {
                    current = p
                } else {
                    current = Settings.shared.model
                }
                self.customModelTitles = Set(custom)
                self.customModelOwners = result.owners
                self.modelPopup.removeAllItems()

                if !custom.isEmpty {
                    self.addMenuHeader("── 自定义模型 ──")
                    custom.forEach { name in
                        self.modelPopup.addItem(withTitle: name)
                        self.modelPopup.item(withTitle: name)?.toolTip = "自定义服务模型：\(name)（选中后自动切换到所属服务）"
                    }
                    self.modelPopup.menu?.addItem(NSMenuItem.separator())
                }
                if !local.isEmpty {
                    self.addMenuHeader("── 本地模型（Ollama）──")
                    local.forEach { name in
                        self.modelPopup.addItem(withTitle: name)
                        self.modelPopup.item(withTitle: name)?.toolTip = "本地 Ollama 模型：\(name)"
                    }
                }

                // 恢复选择；不在列表中则回退到第一个真实模型项
                let selectable = custom + local
                if selectable.contains(current) {
                    self.modelPopup.selectItem(withTitle: current)
                } else if let first = selectable.first {
                    self.modelPopup.selectItem(withTitle: first)
                } else {
                    self.modelPopup.addItem(withTitle: current)
                    self.modelPopup.selectItem(withTitle: current)
                }
                self.updateModelPopupWidth()
                if let selected = self.modelPopup.titleOfSelectedItem {
                    Settings.shared.model = selected
                    Settings.shared.modelSource = self.customModelTitles.contains(selected) ? .custom : .local
                    // 列表里选中了谁，就同步激活谁（比如当前配置已被删除时回落到本地模型）
                    ModelServiceRouter.shared.syncActiveProvider(
                        isCustom: Settings.shared.modelSource.isCustom,
                        ownerID: self.customModelOwners[selected])
                    // 选中模型后重新探测图片/文件能力（自定义走模型探测，内置走 /api/show）
                    self.refreshModelCapabilities()
                }

                self.showModelListStatus(customError: customError, localError: localError)
                // 当前模型不支持思考时提醒，避免"深度模式发出去没反应"
                self.refreshDeepModeNotice()
            }
        }
    }

    /// 深度模式 + 当前模型不具备 thinking 能力时给出状态栏提醒。
    /// 模型支持或能力查询失败（不确定）时不打扰
    private func refreshDeepModeNotice() {
        guard Settings.shared.thinkMode == .deep else { return }
        Task { [weak self] in
            guard let self = self else { return }
            let supported = await ModelServiceRouter.shared.supportsThinking()
            await MainActor.run {
                guard Settings.shared.thinkMode == .deep else { return }
                guard !(self.stickyStatusPending && self.stickyStatus != nil) else { return }
                if supported == false {
                    self.callJS("setStatus", ["⚠️ 当前模型不支持深度思考，请切换到其他模式"])
                }
            }
        }
    }

    /// 模型列表刷新后的状态栏提示：有待显示的"特别提醒"时优先显示它；
    /// 否则把"本地连不上"和"自定义拉取失败"分开说明，谁有问题说谁，互不覆盖；
    /// 都正常时不动状态栏（保留已有提示或保持空白）
    private func showModelListStatus(customError: String?, localError: String?) {
        guard !(stickyStatusPending && stickyStatus != nil) else {
            flushStickyStatus()
            return
        }
        var notices: [String] = []
        if localError != nil {
            notices.append("⚠️ 连不上本地 Ollama（\(ModelServiceRouter.shared.localBaseURL)），请确认 Ollama 已启动")
        }
        if let err = customError {
            let suffix = localError == nil ? "（已显示本地模型）" : ""
            notices.append("⚠️ 自定义模型列表获取失败：\(err)\(suffix)")
        }
        if !notices.isEmpty {
            callJS("setStatus", [notices.joined(separator: "；")])
        }
    }

    /// 下拉框分组标题项（不可选）
    @MainActor private func addMenuHeader(_ title: String) {
        // NSMenu 默认 autoenablesItems 会按 action 校验覆盖 isEnabled，导致标题项仍可点；
        // 关掉后 isEnabled=false 才真正生效（标题不可选、不高亮）
        modelPopup.menu?.autoenablesItems = false
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        modelPopup.menu?.addItem(item)
    }

    // MARK: - 附件输入

    /// 当前服务允许的附件类型：
    /// - 自定义服务：用户开关 + 当前模型探测结论（明确不支持时强制关闭）
    /// - 内置 Ollama：文件恒关闭；图片仅在 /api/show 探测到 vision 时开启
    private var activeCapabilities: (images: Bool, files: Bool) {
        if Settings.shared.modelSource.isCustom, let config = ProviderStore.shared.activeConfig() {
            // 下拉框可以选同一服务的任意子模型，能力必须按“当前选中的模型”取偏好与缓存
            let selectedModel = Settings.shared.model
            let prefs = config.capabilityPrefs(for: selectedModel)
            let report = ModelCapabilityProbe.shared.cachedReport(
                protocolType: config.protocolType,
                baseURL: config.baseURL,
                model: selectedModel)
            let effective = ModelCapabilityReport.effective(
                savedImages: prefs.supportsImages,
                savedFiles: prefs.supportsFiles,
                report: report)
            return AttachmentCapabilities.resolve(isCustom: true,
                                                  configImages: effective.images,
                                                  configFiles: effective.files,
                                                  builtinVision: false)
        }
        let model = ModelServiceRouter.shared.currentModel
        let vision = builtinVisionSupported && builtinVisionModel == model
        return AttachmentCapabilities.resolve(isCustom: false,
                                              configImages: false,
                                              configFiles: false,
                                              builtinVision: vision)
    }

    /// 切换模型/服务后重新探测附件能力。
    /// 自定义模型：按当前下拉框选中的模型探测（缓存 30 分钟），用于校正配置级开关；
    /// 内置 Ollama：走 /api/show 的 capabilities。探测结果按「地址|模型」缓存。
    private func refreshModelCapabilities() {
        customCapabilityTask?.cancel()
        customCapabilityTask = nil
        customCapabilityKey = nil

        guard Settings.shared.modelSource.isCustom else {
            builtinVisionSupported = false
            builtinVisionModel = nil
            let model = ModelServiceRouter.shared.currentModel
            Task { [weak self] in
                let supported = await ModelServiceRouter.shared.supportsVisionForLocalModel(model) ?? false
                await MainActor.run {
                    guard let self = self,
                          !Settings.shared.modelSource.isCustom,
                          ModelServiceRouter.shared.currentModel == model else { return }
                    self.builtinVisionSupported = supported
                    self.builtinVisionModel = model
                    self.updateAttachmentUI()
                }
            }
            updateAttachmentUI()
            return
        }

        builtinVisionSupported = false
        builtinVisionModel = nil
        guard let config = ProviderStore.shared.activeConfig() else {
            updateAttachmentUI()
            return
        }
        // 所有子模型的附件能力都关着时没有附件入口，不必为聊天窗额外发探测请求
        guard config.hasAnyCapabilityEnabled else {
            updateAttachmentUI()
            return
        }
        let selectedModel = Settings.shared.model
        let key = ModelCapabilityProbe.cacheKey(protocolType: config.protocolType,
                                                baseURL: config.baseURL,
                                                model: selectedModel)
        customCapabilityKey = key
        // 设置窗口刚探测过 / 30 分钟内查过：直接校正，不重复发请求
        if ModelCapabilityProbe.shared.cachedReport(protocolType: config.protocolType,
                                                    baseURL: config.baseURL,
                                                    model: selectedModel) != nil {
            updateAttachmentUI()
            return
        }

        // 后台探测当前模型；完成前先按配置开关显示，完成后自动校正
        var probeConfig = config
        probeConfig.model = selectedModel
        let apiKey = KeychainStore.shared.get(for: config.keychainAccount)
        customCapabilityTask = Task { [weak self] in
            _ = await ModelCapabilityProbe.shared.probe(config: probeConfig, apiKey: apiKey)
            await MainActor.run {
                guard let self = self,
                      !Task.isCancelled,
                      Settings.shared.modelSource.isCustom,
                      self.customCapabilityKey == key else { return }
                self.updateAttachmentUI()
            }
        }
        updateAttachmentUI()
    }

    /// 附件被拒绝/截断时的统一提示（状态栏 + 轻提示音）
    private func showAttachmentNotice(_ text: String) {
        callJS("setStatus", [text])
        NSSound.beep()
    }

    /// 按当前能力刷新入口显隐与粘贴/拖拽类型
    private func updateAttachmentUI() {
        let cap = activeCapabilities
        inputView.supportsImages = cap.images
        inputView.supportsFiles = cap.files
        attachButton.isHidden = !(cap.images || cap.files)
        // 切换模型/服务后，清掉当前能力不再允许的待发附件，避免误发到不支持的服务
        let allowed = pendingAttachments.filter { $0.kind == .image ? cap.images : cap.files }
        if allowed.count != pendingAttachments.count {
            pendingAttachments = allowed
            showAttachmentNotice("当前模型不支持部分附件，已移除")
        }
        refreshAttachmentBar()
    }

    private func refreshAttachmentBar() {
        for view in attachmentBar.arrangedSubviews {
            attachmentBar.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, item) in pendingAttachments.enumerated() {
            let chip = AttachmentChipView(attachment: item)
            chip.onRemove = { [weak self] in self?.removePendingAttachment(at: index) }
            attachmentBar.addArrangedSubview(chip)
        }
        let count = CGFloat(pendingAttachments.count)
        let contentWidth = count > 0 ? count * 150 + max(0, count - 1) * 6 : 0
        attachmentBar.frame = NSRect(x: 0, y: 0,
                                     width: max(contentWidth, attachmentScroll.contentSize.width),
                                     height: 28)
        attachmentScroll.isHidden = pendingAttachments.isEmpty
        layoutInputArea()
    }

    private func addPendingAttachments(_ list: [PendingAttachment]) {
        guard !list.isEmpty else { return }
        let room = max(0, AttachmentLimits.maxCount - pendingAttachments.count)
        if room == 0 {
            showAttachmentNotice("一条消息最多 \(AttachmentLimits.maxCount) 个附件")
            return
        }
        if list.count > room {
            showAttachmentNotice("一条消息最多 \(AttachmentLimits.maxCount) 个附件，已保留前 \(room) 个")
        }
        pendingAttachments.append(contentsOf: list.prefix(room))
        refreshAttachmentBar()
    }

    private func removePendingAttachment(at index: Int) {
        guard pendingAttachments.indices.contains(index) else { return }
        pendingAttachments.remove(at: index)
        refreshAttachmentBar()
    }

    /// 📎 选择图片/文件（可选类型按当前服务的能力限定）
    @objc private func chooseAttachment() {
        let cap = activeCapabilities
        guard cap.images || cap.files else { return }

        var allowed: [UTType] = []
        if cap.images { allowed.append(.image) }
        if cap.files { allowed.append(contentsOf: [.pdf, .plainText, .text, .json, .xml]) }

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = allowed
        panel.message = cap.images && cap.files ? "选择图片或文件"
            : (cap.images ? "选择图片" : "选择文件")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            var items: [PendingAttachment] = []
            var skipped = 0
            for url in panel.urls {
                let (attachment, notice) = AttachmentExtractor.readFileAttachment(url)
                if let attachment {
                    items.append(attachment)
                } else if notice != nil {
                    skipped += 1
                }
            }
            if skipped > 0 {
                self?.showAttachmentNotice("有 \(skipped) 个文件超过大小限制或无法读取，已跳过")
            }
            self?.addPendingAttachments(items)
        }
    }

    /// 组装用户消息：图片转视觉负载，文件本地提取文本后拼进正文
    private func composeMessage(_ text: String, attachments: [PendingAttachment])
        -> (content: String, metas: [ChatAttachment], payloads: [ChatImagePayload]) {
        let store = AttachmentStore.shared
        var content = text
        var metas: [ChatAttachment] = []
        var payloads: [ChatImagePayload] = []

        for item in attachments {
            guard let stored = store.save(data: item.data, fileExtension: item.fileExtension) else { continue }
            var extracted: String?
            if item.kind == .file {
                extracted = Self.extractText(from: item.data, mimeType: item.mimeType, fileName: item.fileName)
                if let extracted, !extracted.isEmpty {
                    if !content.isEmpty { content += "\n" }
                    content += "（来自文件 \(item.fileName)：\n\(extracted)）"
                } else {
                    if !content.isEmpty { content += "\n" }
                    content += "（附件 \(item.fileName)：无法提取文本内容）"
                }
            }
            metas.append(ChatAttachment(kind: item.kind, fileName: item.fileName,
                                        mimeType: item.mimeType, storedName: stored,
                                        extractedText: extracted))
            if item.kind == .image {
                payloads.append(ChatImagePayload(data: item.data, mimeType: item.mimeType))
            }
        }
        return (content, metas, payloads)
    }

    /// 文件文本提取：纯文本/代码直接读，PDF 用 PDFKit 逐页抽取
    private static func extractText(from data: Data, mimeType: String, fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "pdf" || mimeType == "application/pdf" { return extractPDFText(data: data) }
        if textFileExtensions.contains(ext) || mimeType.hasPrefix("text/") || mimeType.contains("json") {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private static let textFileExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "log", "json", "xml", "yaml", "yml", "toml", "ini",
        "swift", "py", "js", "ts", "html", "htm", "css", "sh", "c", "cpp", "h", "hpp",
        "java", "go", "rs", "rb", "php", "sql"
    ]

    private static func extractPDFText(data: Data) -> String? {
        guard let document = PDFDocument(data: data) else { return nil }
        var result = ""
        for index in 0..<document.pageCount {
            if let page = document.page(at: index), let text = page.string {
                result += text
                result += "\n"
            }
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 供网页渲染的附件 JSON（图片含 base64 data URL）
    private static func renderedAttachmentsJSON(_ metas: [ChatAttachment]) -> String {
        guard !metas.isEmpty else { return "[]" }
        let store = AttachmentStore.shared
        let array: [[String: String]] = metas.map { meta in
            if meta.kind == .image {
                // 历史渲染用缩略图（PNG），避免长会话把原图全量塞进 HTML
                if let thumb = store.thumbnail(for: meta.storedName, maxPixel: 480) {
                    return ["kind": "image", "fileName": meta.fileName, "mimeType": "image/png",
                            "data": "data:image/png;base64,\(thumb.base64EncodedString())"]
                }
                if let original = store.load(meta.storedName) {
                    return ["kind": "image", "fileName": meta.fileName, "mimeType": meta.mimeType,
                            "data": "data:\(meta.mimeType);base64,\(original.base64EncodedString())"]
                }
            }
            return ["kind": meta.kind.rawValue, "fileName": meta.fileName, "mimeType": meta.mimeType]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: array),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    /// 当前电脑本地时间（含时区/星期），作为 system 消息给模型，帮助其回答日期时间类问题
    private static func systemTimeMessage() -> ChatMessage {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss EEEE（ZZZZ）"
        let now = f.string(from: Date())
        return ChatMessage(
            role: .system,
            content: "当前电脑本地时间：\(now)。回答涉及现在、今天、昨天、明天、日期、时间、星期的问题时，以这个时间为准。"
        )
    }

    /// 仅用于本次请求的 system 消息（不写入会话历史）
    private static func systemMessagesForRequest(extra: String? = nil) -> [ChatMessage] {
        var result: [ChatMessage] = []
        let prompt = Settings.shared.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty {
            result.append(ChatMessage(role: .system, content: prompt))
        }
        if let extra = extra?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
            result.append(ChatMessage(role: .system, content: extra))
        }
        result.append(systemTimeMessage())
        return result
    }

    // MARK: - 快捷动作

    private struct QuickAction {
        let command: String
        let title: String
        let hint: String
        let instruction: String
    }

    struct QuickActionTemplate {
        let command: String
        let title: String
    }

    static let quickActionTemplates: [QuickActionTemplate] = [
        QuickActionTemplate(command: "/总结", title: "总结"),
        QuickActionTemplate(command: "/翻译", title: "翻译"),
        QuickActionTemplate(command: "/润色", title: "润色"),
        QuickActionTemplate(command: "/解释", title: "解释"),
        QuickActionTemplate(command: "/待办", title: "待办"),
    ]

    private static let quickActions: [QuickAction] = [
        QuickAction(command: "/总结", title: "总结", hint: "总结要点",
                    instruction: "请总结下面内容，提炼关键要点，简洁清晰。"),
        QuickAction(command: "/翻译", title: "翻译", hint: "翻译成自然中文/英文",
                    instruction: "请翻译下面内容。若原文主要是中文，翻译成自然英文；若原文主要是其他语言，翻译成自然中文。保留专有名词和代码。"),
        QuickAction(command: "/润色", title: "润色", hint: "润色文字",
                    instruction: "请润色下面内容，使表达更自然、清楚、得体，保留原意，不要夸张。"),
        QuickAction(command: "/解释", title: "解释代码/内容", hint: "解释含义",
                    instruction: "请解释下面内容的含义。若是代码，说明它做什么、关键逻辑和潜在问题。"),
        QuickAction(command: "/待办", title: "提取待办", hint: "提取待办事项",
                    instruction: "请从下面内容中提取待办事项，用简洁的 Markdown 清单列出；没有明确待办就说“没有明确待办”。"),
    ]

    /// 点击输入区上方的快捷按钮：按 tag 找到对应命令
    @objc private func quickActionTapped(_ sender: NSButton) {
        guard Self.quickActionTemplates.indices.contains(sender.tag) else { return }
        applyQuickActionTemplate(Self.quickActionTemplates[sender.tag].command)
    }

    func applyQuickActionTemplate(_ command: String) {
        show()
        let trimmed = inputView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        // 已经是同一个命令前缀就不重复插入
        if trimmed.hasPrefix(command + " ") || trimmed == command {
            window.makeFirstResponder(inputView)
            return
        }
        let prefix = command + " "
        if trimmed.isEmpty {
            inputView.string = prefix
        } else if trimmed.hasPrefix("/") {
            // 替换已有命令
            if let range = trimmed.range(of: "\\s|\\n", options: .regularExpression) {
                let rest = String(trimmed[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                inputView.string = rest.isEmpty ? prefix : prefix + rest
            } else {
                inputView.string = prefix
            }
        } else {
            inputView.string = prefix + trimmed
        }
        inputPlaceholder?.isHidden = !inputView.string.isEmpty
        window.makeFirstResponder(inputView)
        let ns = inputView.string as NSString
        inputView.setSelectedRange(NSRange(location: ns.length, length: 0))
        callJS("setStatus", ["已插入快捷动作 \(command)，补充内容后回车发送"])
    }


    // MARK: - 发送与流式输出

    @objc private func sendTapped() {
        let raw = inputView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = pendingAttachments
        guard (!raw.isEmpty || !pending.isEmpty), !isStreaming else { return }

        var textToSend = raw
        var extraSystem: String? = nil
        if let action = Self.quickActions.first(where: { raw == $0.command || raw.hasPrefix($0.command + " ") || raw.hasPrefix($0.command + "\n") }) {
            let body = String(raw.dropFirst(action.command.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                if pending.isEmpty {
                    callJS("setStatus", ["请输入内容，例如：\(action.command) 要处理的文本"])
                    return
                }
                textToSend = "\(action.instruction)\n\n请根据我提供的附件内容处理。"
                extraSystem = "请按用户指定的快捷动作执行，输出直接可用。"
            } else {
                textToSend = "\(action.instruction)\n\n内容：\n\(body)"
                extraSystem = "请按用户指定的快捷动作执行，输出直接可用。"
            }
        }

        inputView.string = ""
        pendingAttachments.removeAll()
        refreshAttachmentBar()
        sendText(textToSend, attachments: pending, extraSystemPrompt: extraSystem)
    }

    /// 实际发送主体：正常输入与「重试/重新生成」共用
    private func sendText(_ text: String, attachments: [PendingAttachment] = [], extraSystemPrompt: String? = nil) {
        let (content, metas, payloads) = composeMessage(text, attachments: attachments)
        var userMessage = ChatMessage(role: .user, content: content, attachments: metas)
        userMessage.imagePayloads = payloads
        sendPreparedUserMessage(userMessage, extraSystemPrompt: extraSystemPrompt)
    }

    /// 发送已组装好的用户消息（用于重试/重新生成，避免重复提取附件）
    private func resendPreparedMessage(_ message: ChatMessage) {
        sendPreparedUserMessage(message)
    }

    private static func imagePayloads(for attachments: [ChatAttachment]) -> [ChatImagePayload] {
        let store = AttachmentStore.shared
        return attachments.compactMap { att in
            guard att.kind == .image, let data = store.load(att.storedName) else { return nil }
            return ChatImagePayload(data: data, mimeType: att.mimeType)
        }
    }

    private func sendPreparedUserMessage(_ userMessage: ChatMessage, extraSystemPrompt: String? = nil) {
        var msg = userMessage
        if msg.imagePayloads.isEmpty {
            msg.imagePayloads = Self.imagePayloads(for: msg.attachments)
        }
        messages.append(msg)
        persistCurrentSession()
        inputPlaceholder?.isHidden = false
        inputDraft = ""
        inputHistoryIndex = nil

        updateActionButtons(retry: false, regen: false, edit: false)   // 新一轮开始：撤掉上一轮的动作按钮
        callJS("appendUserMessage", [msg.content, Self.renderedAttachmentsJSON(msg.attachments)])
        // qwen3 等推理模型先输出 thinking（content 为空），先给出反馈避免看似卡住
        callJS("setStatus", ["思考中…"])
        isStreaming = true
        // 发送键进入"停止"态（生成中可随时点击中止）
        updateSendButton(streaming: true)

        // 代号自增：本次请求之后的超时/迟到回调都靠它识别
        requestGeneration += 1
        let generation = requestGeneration
        // 发送前的上下文处理：
        // 快速模式按档截断（最近 2/4/8 条），长对话不再越聊越慢；
        // 正常/深度模式按上下文预算裁剪，丢了几条会明说，不再悄悄丢
        let contextLength = Settings.shared.localContextLength
        let snapshot: [ChatMessage]
        let trimmedNotice: String?
        if Settings.shared.isFastMode {
            snapshot = ChatContext.recent(messages, keep: Settings.shared.fastContextLimit)
            trimmedNotice = nil
        } else {
            let budget = ChatContext.tokenBudget(
                contextLength: contextLength,
                maxReplyTokens: ModelServiceRouter.localMaxTokens)
            let fit = ChatContext.fit(messages, tokenBudget: budget)
            snapshot = fit.messages
            if fit.dropped > 0 {
                trimmedNotice = "⚠️ 本次发送省略了最早 \(fit.dropped) 条历史（超出上下文长度 \(contextLength)）。" +
                    "想保留更多请把菜单栏「上下文长度」调大，或改用快速模式"
            } else {
                trimmedNotice = nil
            }
        }
        let selectedModel = ModelServiceRouter.shared.currentModel
        // 注入系统提示词 + 当前电脑时间：只用于本次请求，不写入会话历史
        let requestMessages = Self.systemMessagesForRequest(extra: extraSystemPrompt) + snapshot
        let accumulated = TextBox()
        let started = BoolFlag()
        currentAccumulated = accumulated
        // 空闲计时起点：发出请求的时刻；之后每收到一个 chunk 都会刷新
        let lastActivity = TimeStamp()

        let task = Task { [weak self] in
            guard let self = self else { return }
            do {
                await MainActor.run { self.callJS("beginAI", []) }
                try await ModelServiceRouter.shared.streamChat(
                    messages: requestMessages,
                    model: selectedModel,
                    deepThink: Settings.shared.isDeepThink
                ) { chunk, kind in
                    // 正文累积保存；思考过程实时显示但不进历史（支持 thinking 的模型各模式都会收到）
                    if kind == .content { accumulated.value += chunk }
                    lastActivity.value = Date()   // 有输出就续命，空闲看门狗不会触发
                    DispatchQueue.main.async {
                        guard self.requestGeneration == generation else { return } // 丢弃过期响应
                        if !started.value {
                            started.value = true
                            self.callJS("setStatus", ["正在生成…"])
                        }
                        self.callJS("queueChunk", [chunk, kind == .thinking ? "thinking" : "content"])
                    }
                }
                await MainActor.run {
                    guard self.requestGeneration == generation else { return }
                    // 部分模型即使关闭 think 仍把推理内联进 content，存历史前剥掉，避免污染上下文与下次发送
                    let cleanContent = Self.stripInlineThink(accumulated.value)
                    let reply = ChatMessage(role: .assistant, content: cleanContent)
                    self.messages.append(reply)
                    self.persistCurrentSession()
                    self.callJS("endAI", [])
                    let hasUser = self.messages.contains(where: { $0.role == .user })
                    self.updateActionButtons(retry: false, regen: hasUser, edit: hasUser)   // 成功收尾：只留重新生成/编辑
                    // 裁剪提示放在回复完成后显示，避免顶掉"正在生成…"；
                    // 覆盖掉这里不设置的常规状态也没关系，下一轮发送会重新设置
                    self.callJS("setStatus", [trimmedNotice ?? ""])
                    self.isStreaming = false
                    self.currentAccumulated = nil
                    self.updateSendButton(streaming: false)
                }
            } catch {
                await MainActor.run {
                    guard self.requestGeneration == generation else { return }
                    self.finishInterrupted(
                        partial: accumulated.value,
                        notice: Self.friendlyError(error),
                        isErrorStyle: accumulated.value.isEmpty)
                }
            }
        }
        generationTask = task

        // 空闲看门狗：每 2 秒检查一次，连续 idleTimeout 秒没有任何输出才判超时。
        // 规范是"卡住才掐"而不是"总时长掐"——CPU 慢机上 2 分钟的长回复不会误杀。
        Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self = self else { return }
                var fire = false
                var stopWatching = false
                await MainActor.run {
                    if self.requestGeneration != generation || !self.isStreaming {
                        stopWatching = true
                    } else {
                        fire = Date().timeIntervalSince(lastActivity.value) >= self.idleTimeout
                    }
                }
                if stopWatching { return }
                if fire {
                    await MainActor.run {
                        guard self.requestGeneration == generation, self.isStreaming else { return }
                        self.generationTask?.cancel()
                        self.requestGeneration += 1   // 令本次请求的迟到回调全部失效
                        self.finishInterrupted(
                            partial: self.currentAccumulated?.value ?? "",
                            notice: "生成超时：连续 \(Int(self.idleTimeout)) 秒没有输出，已停止（已保留上面的内容）",
                            isErrorStyle: (self.currentAccumulated?.value.isEmpty ?? true))
                    }
                    return
                }
            }
        }
    }

    /// 发送键双态：空闲 = 发送；生成中 = 停止
    @objc private func sendOrStop() {
        if isStreaming { stopGeneration() } else { sendTapped() }
    }

    /// 圆形发送键双态：空闲 = 紫色 ↑ 发送；生成中 = 红色 ■ 停止
    private func updateSendButton(streaming: Bool) {
        let bg = streaming
            ? NSColor(red: 0.93, green: 0.36, blue: 0.42, alpha: 1)
            : NSColor(red: 0.486, green: 0.302, blue: 1.0, alpha: 1)
        sendButton.layer?.backgroundColor = bg.cgColor
        sendButton.attributedTitle = NSAttributedString(
            string: streaming ? "■" : "↑",
            attributes: [.font: NSFont.systemFont(ofSize: streaming ? 11 : 15, weight: .bold),
                         .foregroundColor: NSColor.white])
        sendButton.toolTip = streaming ? "停止生成" : "发送（回车）"
        sendButton.setAccessibilityLabel(streaming ? "停止生成" : "发送")
    }

    /// 对话末尾动作按钮显隐（所有状态变化统一走这里）。
    /// 按钮本体在 LocalHTML 的状态栏里，点击通过 WKWebView 桥回到原生重试/重生成/编辑逻辑。
    private func updateActionButtons(retry: Bool, regen: Bool, edit: Bool) {
        callJS("showRetry", [retry])
        callJS("showRegen", [regen])
        callJS("showEdit", [edit])
    }

    /// 用户点击停止：取消请求，保留已生成的半截内容
    @objc private func stopGeneration() {
        guard isStreaming else { return }
        generationTask?.cancel()
        requestGeneration += 1   // 令迟到回调全部失效
        finishInterrupted(partial: currentAccumulated?.value ?? "",
                          notice: "已停止（已保留上面的内容）",
                          isErrorStyle: false)
    }

    /// 中断（停止/超时/出错）的统一收尾：保留半截内容、解锁界面。
    /// 同时显示「↺ 重试」，把最后一轮原样重发
    private func finishInterrupted(partial: String, notice: String, isErrorStyle: Bool) {
        let hasUser = messages.contains(where: { $0.role == .user })
        updateActionButtons(retry: hasUser, regen: hasUser && !isErrorStyle, edit: hasUser)
        if partial.isEmpty {
            if isErrorStyle {
                callJS("setAIError", [notice])          // 没收到内容：气泡整体替换为错误提示
            } else {
                callJS("discardEmptyBubble", [])        // 手动停止且无内容：撤掉空气泡
                callJS("setStatus", [notice])
            }
        } else {
            // 已有半截内容：作为正式消息保留并落盘，错误/停止原因只放状态栏
            messages.append(ChatMessage(role: .assistant, content: Self.stripInlineThink(partial)))
            persistCurrentSession()
            callJS("endAI", [])
            callJS("setStatus", [notice])
        }
        currentAccumulated = nil
        isStreaming = false
        updateSendButton(streaming: false)
        generationTask = nil
    }

    /// 剥掉模型内联在正文里的 <think>…</think> 推理块，避免思考混进正文/历史。
    /// 用正则做全局替换；未闭合的 <think>（模型被中断）连同其后内容一并去掉，只保留推理前的正文。
    private static func stripInlineThink(_ text: String) -> String {
        let pattern = "<think>[\\s\\S]*?(</think>|$)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let cleaned = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把底层错误翻译成人话（附下一步动作提示）
    private static func friendlyError(_ error: Error) -> String {
        if let ms = error as? ModelServiceError {
            switch ms {
            case .unauthorized:
                return "认证失败：API Key 无效或未保存，请在「模型配置」里检查（401/403）"
            case .invalidURL:
                return "接口地址格式无效，请在「模型配置」里检查"
            case .decodeFailed:
                return "返回的数据格式无法解析，请确认该服务是 OpenAI 兼容接口"
            case .badStatus(let code, let detail):
                return "服务返回 \(code)：\(detail.isEmpty ? "无详细信息" : detail)"
            case .serverError(let msg):
                return "服务报错：\(msg)"
            case .timeout:
                return "请求超时，请重试或检查服务地址"
            case .cancelled:
                return "已取消"
            case .custom(let msg):
                return msg
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
                 .networkConnectionLost, .dnsLookupFailed:
                return "连不上模型服务：本地模型请确认 Ollama 正在运行（ollama serve）；自定义服务请检查地址和网络"
            case .timedOut:
                return "请求超时，请重试或检查服务地址"
            default:
                break
            }
        }
        return error.localizedDescription
    }

    /// 快速模式上下文截断逻辑已移到 ChatContext.recent（纯函数，便于测试）

    @objc private func clearChat() {
        guard !isStreaming else {
            callJS("setStatus", ["生成中，请等回复结束或点「停止」后再开新对话"])
            return
        }
        historyPopover.close()
        // 先把当前会话落盘保存，旧对话不丢
        persistCurrentSession()
        // 切到"新对话"：清空界面与输入框，等下次发消息时创建新会话
        currentSessionID = nil
        Settings.shared.currentSessionID = nil
        messages.removeAll()
        inputView.string = ""
        inputPlaceholder?.isHidden = false
        inputDraft = ""
        inputHistoryIndex = nil
        pendingRetryMessage = nil
        pendingStatusAfterLoad = nil
        updateActionButtons(retry: false, regen: false, edit: false)   // 新对话没有"最后一轮"可重试
        callJS("clearChat", [])
    }

    /// 输入框内容变化时切换占位提示
    func textDidChange(_ notification: Notification) {
        inputPlaceholder?.isHidden = !inputView.string.isEmpty
    }

    // MARK: - 重试 / 重新生成 / 编辑上一条

    private func editLastUserMessage() {
        guard !isStreaming, let lastUser = messages.last(where: { $0.role == .user }) else { return }
        if let idx = messages.lastIndex(where: { $0.id == lastUser.id }) {
            messages.removeSubrange(idx...)
        }
        persistCurrentSession()
        // 恢复附件为待发送状态（图片/文件都可恢复）；正文里已包含文件提取文本，保留原样便于用户编辑
        pendingAttachments = Self.pendingAttachments(from: lastUser.attachments)
        refreshAttachmentBar()
        inputView.string = lastUser.content
        inputPlaceholder?.isHidden = !lastUser.content.isEmpty
        inputDraft = ""
        inputHistoryIndex = nil
        pendingStatusAfterLoad = "已载入上一条消息，可修改后发送"
        webView.loadHTMLString(LocalHTML.string, baseURL: nil)
        show()
        window.makeFirstResponder(inputView)
    }

    private static func pendingAttachments(from attachments: [ChatAttachment]) -> [PendingAttachment] {
        let store = AttachmentStore.shared
        return attachments.compactMap { att in
            guard let data = store.load(att.storedName) else { return nil }
            return PendingAttachment(data: data, fileName: att.fileName,
                                     mimeType: att.mimeType, kind: att.kind)
        }
    }

    /// 上方向键：输入框为空或正在浏览历史时，回填上一条用户消息
    private func editPreviousUserMessage() -> Bool {
        guard !isStreaming else { return false }
        let history = messages.filter { $0.role == .user }.map(\.content)
        guard !history.isEmpty else { return false }
        let text = inputView.string
        let cursorAtStart = (inputView.selectedRange().location == 0)
        let canTakeOver = text.isEmpty || inputHistoryIndex != nil || cursorAtStart
        guard canTakeOver else { return false }

        if inputHistoryIndex == nil {
            inputDraft = text
            inputHistoryIndex = history.count - 1
        } else if let idx = inputHistoryIndex, idx > 0 {
            inputHistoryIndex = idx - 1
        }
        guard let idx = inputHistoryIndex else { return false }
        inputView.string = history[idx]
        inputPlaceholder?.isHidden = !history[idx].isEmpty
        inputView.setSelectedRange(NSRange(location: (history[idx] as NSString).length, length: 0))
        return true
    }

    private func editNextUserMessage() -> Bool {
        guard !isStreaming, let idx = inputHistoryIndex else { return false }
        let history = messages.filter { $0.role == .user }.map(\.content)
        let canTakeOver = inputView.string.isEmpty || inputHistoryIndex != nil
        guard canTakeOver else { return false }
        if idx < history.count - 1 {
            let next = idx + 1
            inputHistoryIndex = next
            inputView.string = history[next]
            inputPlaceholder?.isHidden = !history[next].isEmpty
            inputView.setSelectedRange(NSRange(location: (history[next] as NSString).length, length: 0))
        } else {
            inputHistoryIndex = nil
            inputView.string = inputDraft
            inputPlaceholder?.isHidden = !inputDraft.isEmpty
            inputView.setSelectedRange(NSRange(location: (inputDraft as NSString).length, length: 0))
        }
        return true
    }

    // MARK: - 重试与存储提示

    /// 重试/重新生成：把最后一条用户提问原样重发。
    /// 之前那轮如果留下了半截回复或空气泡，先撤掉，避免对话里出现重复的提问
    private func retryLastUserMessage() { resendLastUserMessage() }
    private func regenerateLastUserMessage() { resendLastUserMessage() }

    private func resendLastUserMessage() {
        guard !isStreaming, let lastUser = messages.last(where: { $0.role == .user }) else { return }
        // 回退到"最后一条用户消息之前"，被撤掉的半截回复不进历史
        if let idx = messages.lastIndex(where: { $0.id == lastUser.id }) {
            messages.removeSubrange(idx...)
        }
        // 界面同步：整页按裁剪后的 messages 重载（最简单可靠，不需要逐个删气泡）
        var retry = lastUser
        retry.imagePayloads = Self.imagePayloads(for: lastUser.attachments)
        pendingRetryMessage = retry
        updateActionButtons(retry: false, regen: false, edit: false)
        webView.loadHTMLString(LocalHTML.string, baseURL: nil)
    }

    /// 网页侧兼容：旧版网页按钮若仍发回 retry / regenerate / editLast 消息，转给同一套原生逻辑
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard !isStreaming else { return }
        switch message.name {
        case "retry":
            retryLastUserMessage()
        case "regenerate":
            regenerateLastUserMessage()
        case "editLast":
            editLastUserMessage()
        default:
            break
        }
    }

    /// 重试/重新生成时等页面重载完成后再发出的消息（已组装好，避免重复提取附件）
    private var pendingRetryMessage: ChatMessage?
    /// 页面重载后补一条状态栏提示
    private var pendingStatusAfterLoad: String?

    /// 存储写盘失败：只提示，不打断使用（下次成功写入会自动恢复）
    @objc private func saveFailed(_ notification: Notification) {
        let what = notification.userInfo?["what"] as? String ?? "数据"
        let detail = notification.userInfo?["error"] as? String ?? ""
        callJS("setStatus", ["⚠️ \(what)保存失败：\(detail.isEmpty ? "请检查磁盘空间和权限" : detail)"])
    }

    // MARK: - WebView 桥接

    private func callJS(_ function: String, _ arguments: [Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments, options: []),
              let json = String(data: data, encoding: .utf8) else { return }
        let script = "if (typeof \(function) === 'function') { \(function)(...\(json)); }"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webViewReady = true
        let payload = messages.map {
            ["role": $0.role.rawValue, "content": $0.content,
             "attachments": Self.renderedAttachmentsJSON($0.attachments)]
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("[]".utf8)
        callJS("loadHistory", [String(data: data, encoding: .utf8) ?? "[]"])
        let hasUser = messages.contains(where: { $0.role == .user })
        let canShow = hasUser && pendingRetryMessage == nil
        updateActionButtons(retry: false,
                            regen: canShow && pendingStatusAfterLoad == nil,
                            edit: canShow)
        // 页面就绪后补发留到现在的提醒（应用启动即设置、聊天窗后打开的场景）
        flushStickyStatus()
        if let status = pendingStatusAfterLoad {
            pendingStatusAfterLoad = nil
            callJS("setStatus", [status])
        }
        // 重试/重新生成：历史画完后再把上一条用户消息重发出去
        if let retryMessage = pendingRetryMessage {
            pendingRetryMessage = nil
            updateActionButtons(retry: false, regen: false, edit: false)
            resendPreparedMessage(retryMessage)
        }
    }

    /// 消息区链接交给系统浏览器，不在悬浮窗里导航
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}
