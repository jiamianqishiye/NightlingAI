import AppKit
import Carbon

/// 可选的全局快捷键预设
enum HotKeyPresets {
    struct Preset {
        let id: String
        let menuTitle: String
        let keyCode: UInt32
        let modifiers: UInt32
        /// 提示文案里用的写法
        let description: String
    }

    static let all: [Preset] = [
        Preset(id: "optionSpace", menuTitle: "Option+空格",
               keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), description: "Option+空格"),
        Preset(id: "ctrlSpace", menuTitle: "Control+空格",
               keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey), description: "Control+空格"),
        Preset(id: "cmdSpace", menuTitle: "Command+空格",
               keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), description: "Command+空格（可能被输入法/聚焦抢占）"),
        Preset(id: "f9", menuTitle: "F9",
               keyCode: UInt32(kVK_F9), modifiers: 0, description: "F9"),
        Preset(id: "none", menuTitle: "禁用快捷键",
               keyCode: 0, modifiers: 0, description: ""),
    ]

    /// 默认预设 id（与旧行为一致）
    static let defaultID = "optionSpace"

    static func preset(for id: String) -> Preset? {
        all.first { $0.id == id }
    }
}

/// 全局快捷键：Carbon Event HotKey，稳定且无需辅助功能权限。
/// 快捷键可在菜单栏右键菜单里切换；注册失败（被其他应用占用）时
/// 通过 onNotice 在聊天窗口状态栏提示，不再只有日志
final class HotKeyManager {
    /// 当前预设（菜单显示与设置持久化用）
    private(set) var currentPreset: HotKeyPresets.Preset
    /// 注册是否成功（false = 被占用或已禁用）
    private(set) var registerSucceeded = false

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    /// 事件处理器只装一次：切换快捷键只重新 RegisterEventHotKey，
    /// 否则每切一次就多装一个 handler，按一下触发多次
    private var handlerInstalled = false
    fileprivate let onTrigger: () -> Void   // 供文件内 C 回调访问
    /// 注册结果的通知通道（写进聊天窗状态栏）；成功时回调 nil 撤掉提示
    private let onNotice: ((String?) -> Void)?

    init(presetID: String = HotKeyPresets.defaultID,
         onTrigger: @escaping () -> Void,
         onNotice: ((String?) -> Void)? = nil) {
        self.currentPreset = HotKeyPresets.preset(for: presetID) ?? HotKeyPresets.all[0]
        self.onTrigger = onTrigger
        self.onNotice = onNotice
    }

    /// 注册当前预设的快捷键；结果写 registerSucceeded 并通过 onNotice 反馈
    func register() {
        let preset = currentPreset
        let hotKeyID = EventHotKeyID(signature: OSType(0x4F4C4C46), id: UInt32(1))
        let status = RegisterEventHotKey(
            preset.keyCode,
            preset.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr else {
            registerSucceeded = false
            NSLog("[OllamaFloat] 注册全局热键失败：\(status)（\(preset.description)）")
            onNotice?("⚠️ 快捷键 \(preset.description) 注册失败，可能被其他应用占用；可在菜单栏右键「呼出快捷键」换一个")
            return
        }

        if !handlerInstalled {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let installStatus = InstallEventHandler(
                GetApplicationEventTarget(),
                hotKeyHandler,
                1,
                &eventType,
                Unmanaged.passUnretained(self).toOpaque(),
                &eventHandlerRef
            )
            guard installStatus == noErr else {
                registerSucceeded = false
                NSLog("[OllamaFloat] 安装热键事件处理器失败：\(installStatus)")
                onNotice?("⚠️ 快捷键 \(preset.description) 安装事件处理器失败")
                return
            }
            handlerInstalled = true
        }
        registerSucceeded = true
        onNotice?(nil)
    }

    /// 切换快捷键预设：注销旧的 → 保存设置 → 注册新的；结果通过 onNotice 反馈
    func switchTo(presetID: String) {
        unregisterHotKey()
        guard let preset = HotKeyPresets.preset(for: presetID) else { return }
        currentPreset = preset
        Settings.shared.hotKeyID = preset.id
        if preset.id == "none" {
            registerSucceeded = false
            onNotice?(nil)
            return
        }
        register()
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    deinit {
        unregisterHotKey()
        if let ref = eventHandlerRef { RemoveEventHandler(ref) }
    }
}

/// C 函数指针回调：切回主线程执行业务闭包
private func hotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData = userData else { return noErr }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    DispatchQueue.main.async { manager.onTrigger() }
    return noErr
}
