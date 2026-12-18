import AppKit
import Foundation

/// 轻量配置封装：全部基于 UserDefaults，个人自用无需配置文件
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let ballOrigin = "ollamafloat.ballOrigin"
        static let baseURL = "ollamafloat.baseURL"
        static let model = "ollamafloat.model"
        static let currentSessionID = "ollamafloat.currentSessionID"
        static let deepThink = "ollamafloat.deepThink"
        static let thinkMode = "ollamafloat.thinkMode"
        static let modelSource = "ollamafloat.modelSource"
        static let hotKeyID = "ollamafloat.hotKeyID"
        static let localContextLength = "ollamafloat.localContextLength"
        static let systemPrompt = "ollamafloat.systemPrompt"
    }

    /// 读取一个以字符串保存的坐标；没有记录返回 nil
    private func point(forKey key: String) -> NSPoint? {
        guard let raw = defaults.string(forKey: key), !raw.isEmpty else { return nil }
        return NSPointFromString(raw)
    }

    /// 保存坐标；传 nil 表示清除记录
    private func setPoint(_ point: NSPoint?, forKey key: String) {
        if let point = point {
            defaults.set(NSStringFromPoint(point), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// 思考模式五档（下拉直接选择）：
    /// fast2/fast4/fast8 = 快速（只带最近 N 条历史，长对话不再越聊越慢；思考照常并独立显示）
    /// normal = 正常（完整历史）
    /// deep   = 深度思考（完整历史 + 显式请求思考，较慢）
    /// 注：实测 Ollama 0.40.x 上 think=false 会把推理裸写进正文（无标签），
    /// 所以凡支持 thinking 的模型一律按思考请求发送，各模式只差历史条数。
    var thinkMode: ThinkMode {
        get {
            ThinkMode(stored: defaults.string(forKey: Key.thinkMode),
                       legacyDeepThink: defaults.bool(forKey: Key.deepThink))
        }
        set { defaults.set(newValue.rawValue, forKey: Key.thinkMode) }
    }

    /// 是否启用深度思考（供服务路由层使用的布尔形式）
    var isDeepThink: Bool { thinkMode.isDeep }

    /// 是否为快速模式（发送时按最近几条历史截断上下文）
    var isFastMode: Bool { thinkMode.isFast }

    /// 快速模式携带的历史条数（2 / 4 / 8 三档，仅 isFastMode 时生效）
    var fastContextLimit: Int { thinkMode.fastContextLimit ?? 8 }

    /// 悬浮球位置（屏幕坐标，origin 为左下角）
    var ballOrigin: NSPoint? {
        get { point(forKey: Key.ballOrigin) }
        set { setPoint(newValue, forKey: Key.ballOrigin) }
    }

    // MARK: - 内置 Ollama

    /// 菜单里可选的上下文长度（num_ctx）
    static let localContextOptions = [4096, 8192, 16384, 32768]
    static let defaultLocalContextLength = 8192

    /// 内置 Ollama 的上下文长度：模型一次能读到的内容上限，随每次请求发送。
    /// 越大记得越多，但占内存越多、加载越慢；存了菜单之外的值时回到默认
    var localContextLength: Int {
        get {
            let stored = defaults.integer(forKey: Key.localContextLength)
            return Self.localContextOptions.contains(stored) ? stored : Self.defaultLocalContextLength
        }
        set { defaults.set(newValue, forKey: Key.localContextLength) }
    }

    // MARK: - 全局快捷键

    /// 全局快捷键的预设标识（见 HotKeyPresets）；空串表示用默认值
    var hotKeyID: String {
        get { defaults.string(forKey: Key.hotKeyID) ?? "" }
        set { defaults.set(newValue, forKey: Key.hotKeyID) }
    }

    /// Ollama 服务地址，默认 http://localhost:11434
    var baseURL: String {
        get {
            let raw = defaults.string(forKey: Key.baseURL) ?? ""
            return raw.isEmpty ? "http://localhost:11434" : raw
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Key.baseURL)
            } else {
                defaults.set(trimmed, forKey: Key.baseURL)
            }
        }
    }

    /// 当前打开的会话 ID（UUID 字符串），nil 表示尚未选择
    var currentSessionID: String? {
        get {
            let raw = defaults.string(forKey: Key.currentSessionID) ?? ""
            return raw.isEmpty ? nil : raw
        }
        set {
            if let value = newValue, !value.isEmpty {
                defaults.set(value, forKey: Key.currentSessionID)
            } else {
                defaults.removeObject(forKey: Key.currentSessionID)
            }
        }
    }

    /// 当前选中的模型，默认 qwen3:1.7b
    var model: String {
        get {
            let raw = defaults.string(forKey: Key.model) ?? ""
            return raw.isEmpty ? "qwen3:1.7b" : raw
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Key.model)
            } else {
                defaults.set(trimmed, forKey: Key.model)
            }
        }
    }

    /// 选中模型的来源："custom" = 自定义配置服务，"local" = 内置 Ollama（默认）
    /// 决定发送时路由到自定义服务还是本地 Ollama
    var modelSource: ModelSource {
        get { ModelSource(stored: defaults.string(forKey: Key.modelSource)) }
        set { defaults.set(newValue.rawValue, forKey: Key.modelSource) }
    }

    /// 自定义系统提示词（可选）。留空则不额外注入。
    /// 用于控制语气/风格，例如“自然、简洁，不要客服腔”。
    var systemPrompt: String {
        get { defaults.string(forKey: Key.systemPrompt) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Key.systemPrompt)
            } else {
                defaults.set(trimmed, forKey: Key.systemPrompt)
            }
        }
    }
}
