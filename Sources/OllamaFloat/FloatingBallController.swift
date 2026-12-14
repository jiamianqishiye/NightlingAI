import AppKit

/// 悬浮球窗口：无边框 / 透明背景 / 始终置顶 / 永不成为 key window（不抢焦点）
final class FloatingBallWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 60x60 圆形悬浮球：可拖拽、位置记忆、左键点击切换聊天窗
final class FloatingBallController: NSObject {
    private let ballSize: CGFloat = 60
    private let window: FloatingBallWindow
    var onTap: (() -> Void)?
    /// 球位置变化时回调（拖拽中 / 拖拽后约束完成），供聊天窗跟随
    var onFrameChanged: ((NSRect) -> Void)?
    var ballFrame: NSRect { window.frame }

    init(onTap: @escaping () -> Void) {
        self.onTap = onTap
        let saved = Settings.shared.ballOrigin ?? NSPoint(x: 80, y: 80)
        let frame = NSRect(origin: saved, size: NSSize(width: ballSize, height: ballSize))
        self.window = FloatingBallWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        super.init()
        configure()
    }

    private func configure() {
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.ignoresMouseEvents = false
        // 关键：app 失去焦点时不要隐藏窗口，否则 accessory app 下球会"消失"
        window.hidesOnDeactivate = false
        // 悬浮球比聊天窗再高一层，保证永远不被聊天窗盖住
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let view = BallView(frame: NSRect(origin: .zero, size: NSSize(width: ballSize, height: ballSize)))
        view.onTap = { [weak self] in self?.onTap?() }
        view.onMoved = { [weak self] _ in
            self?.clampToScreen()
        }
        view.onDragging = { [weak self] frame in
            self?.onFrameChanged?(frame)   // 拖拽中实时跟随
        }
        window.contentView = view

        clampToScreen()
        window.orderFrontRegardless()
    }

    func show() { window.orderFrontRegardless() }
    func hide() { window.orderOut(nil) }
    var isVisible: Bool { window.isVisible }

    /// 找到球中心点所在屏幕的可见区域；多屏时避免用错屏幕导致跳位
    private func visibleFrameForBall() -> NSRect {
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) }
            ?? window.screen
            ?? NSScreen.main
        return screen?.visibleFrame ?? .zero
    }

    /// 拖拽松手后把球约束在当前屏幕可见区域内，并持久化位置
    private func clampToScreen() {
        let visible = visibleFrameForBall()
        guard visible.width > 0, visible.height > 0 else { return }
        var frame = window.frame
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
        window.setFrameOrigin(frame.origin)
        Settings.shared.ballOrigin = frame.origin
        onFrameChanged?(window.frame)
    }
}

/// 圆形球视图：layer 圆角裁剪 + 拖拽移动 + 点击（未拖动才触发）
private final class BallView: NSView {
    var onTap: (() -> Void)?
    var onMoved: ((NSPoint) -> Void)?
    var onDragging: ((NSRect) -> Void)?
    private var didDrag = false
    /// 拖拽锚点：鼠标全局坐标 与 窗口原点 的差值（固定不变）
    private var dragOffset: NSPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = frameRect.width / 2
        layer?.masksToBounds = true
        // 细描边：让球在任意壁纸上都有清晰边界
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.5).cgColor

        // 真实磨砂玻璃：模糊窗口后面的内容（桌面/其他 app），不再是半透明硬透
        let effect = NSVisualEffectView(frame: bounds)
        effect.autoresizingMask = [.width, .height]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = frameRect.width / 2
        effect.layer?.masksToBounds = true
        addSubview(effect)

        // 暗紫染色 + 高光 + 内阴影 + 亮紫精灵，画在玻璃之上（普通 NSView 不拦截鼠标）
        let overlay = BallOverlayView(frame: bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.spirit = NSImage(named: "spirit_ball_bright")
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 所有鼠标事件都归 BallView 处理，两个覆盖层（磨砂/染色）不参与命中
    override func hitTest(_ point: NSPoint) -> NSView? {
        return bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        guard let win = window else { return }
        // 用全局鼠标坐标 - 窗口原点 作为固定锚点，避免 deltaX/deltaY 在悬浮窗上的反馈失控
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - win.frame.origin.x,
                             y: mouse.y - win.frame.origin.y)
    }

    override func mouseDragged(with event: NSEvent) {
        didDrag = true
        guard let win = window else { return }
        let mouse = NSEvent.mouseLocation
        // 新原点 = 当前鼠标全局坐标 - 固定锚点；坐标系同为 AppKit 左下原点，方向天然一致
        let origin = NSPoint(x: mouse.x - dragOffset.x,
                             y: mouse.y - dragOffset.y)
        win.setFrameOrigin(origin)
        onDragging?(win.frame)
    }

    override func mouseUp(with event: NSEvent) {
        guard let win = window else { return }
        if !didDrag { onTap?() }
        onMoved?(win.frame.origin)
    }
}

/// 玻璃上的绘制层：暗紫染色 + 内阴影 + 亮紫精灵（无高光，避免半边白）。
/// 普通 NSView 不拦截鼠标，事件照常落到 BallView 的拖拽/点击逻辑。
private final class BallOverlayView: NSView {
    var spirit: NSImage?

    /// 让鼠标事件穿透到父视图 BallView，保证拖拽/点击不受覆盖层影响
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    override func draw(_ dirtyRect: NSRect) {
        // 1) 暗紫染色：按参考色 #141414 深灰黑底 + #2b184f 暗紫，
        //    半透明叠在磨砂玻璃上，压成近黑的暗紫色调
        NSColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.90).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor(red: 0.17, green: 0.09, blue: 0.31, alpha: 0.45).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()

        // 2) 内阴影环：边缘一圈深色，制造玻璃厚度
        NSColor(red: 0.04, green: 0.02, blue: 0.09, alpha: 0.55).setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
        ring.lineWidth = 3
        ring.stroke()

        // 3) 亮紫精灵：叠在暗紫底之上，清晰醒目
        if let spirit = spirit {
            spirit.draw(in: bounds.insetBy(dx: 4, dy: 4))
        }
    }
}
