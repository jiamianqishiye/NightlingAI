import Foundation

/// 思考模式：快速三档 + 正常 + 深度。
/// 用枚举代替裸字符串，避免设置里出现拼写错误后行为不可预测。
enum ThinkMode: String, CaseIterable, Equatable, Sendable {
    /// 快速：只带最近 N 条历史（N = 2）
    case fast2
    /// 快速：只带最近 N 条历史（N = 4）
    case fast4
    /// 快速：只带最近 N 条历史（N = 8）
    case fast8
    /// 正常：按上下文预算带完整历史
    case normal
    /// 深度：完整历史 + 显式请求思考（较慢）
    case deep

    /// 从旧设置迁移：空值回落到 normal（或旧的 deepThink 布尔）；
    /// 旧三档版的 "fast" 视为 fast8（原快速档固定带 8 条）；不认识的值回落到 normal
    init(stored: String?, legacyDeepThink: Bool) {
        if let stored = stored, !stored.isEmpty {
            self = ThinkMode(rawValue: stored == "fast" ? "fast8" : stored) ?? .normal
        } else {
            self = legacyDeepThink ? .deep : .normal
        }
    }

    /// 快速模式携带的历史条数；非快速模式返回 nil
    var fastContextLimit: Int? {
        switch self {
        case .fast2: return 2
        case .fast4: return 4
        case .fast8: return 8
        case .normal, .deep: return nil
        }
    }

    /// 是否为快速模式（发送时按最近几条历史截断上下文）
    var isFast: Bool { fastContextLimit != nil }

    /// 是否启用深度思考（供服务路由层使用的布尔形式）
    var isDeep: Bool { self == .deep }

    /// 五态循环的下一档
    var next: ThinkMode {
        switch self {
        case .fast2: return .fast4
        case .fast4: return .fast8
        case .fast8: return .normal
        case .normal: return .deep
        case .deep: return .fast2
        }
    }
}

/// 选中模型的来源：决定发送时路由到自定义服务还是内置 Ollama
enum ModelSource: String, Sendable {
    case local
    case custom

    var isCustom: Bool { self == .custom }

    /// 从设置读取；空值/未知值一律视为本地，避免配置损坏后误发到自定义服务
    init(stored: String?) {
        self = ModelSource(rawValue: stored ?? "") ?? .local
    }
}
