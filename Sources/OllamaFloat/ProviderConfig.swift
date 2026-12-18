import Foundation

/// 模型服务协议类型
enum ProviderProtocol: String, Codable, Sendable, CaseIterable {
    case ollama           // Ollama 原生 /api/chat（NDJSON）
    case openAICompatible // OpenAI 兼容 /v1/chat/completions（SSE）

    var displayName: String {
        switch self {
        case .ollama: return "Ollama（原生）"
        case .openAICompatible: return "OpenAI 兼容"
        }
    }
}

/// 单个子模型的附件能力偏好。
/// 一个服务（配置）下可以有多个模型，图片/文件能力必须按模型分别保存，
/// 否则「同一服务里 A 模型能看图、B 模型不能」就无法表达。
struct ModelCapabilityPrefs: Codable, Sendable, Equatable {
    var supportsImages: Bool
    var supportsFiles: Bool

    init(supportsImages: Bool = false, supportsFiles: Bool = false) {
        self.supportsImages = supportsImages
        self.supportsFiles = supportsFiles
    }

    var isEnabled: Bool { supportsImages || supportsFiles }
}

/// 用户自定义模型接入配置（不含密钥，密钥单独存 Keychain）
struct ProviderConfig: Codable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var protocolType: ProviderProtocol
    var baseURL: String
    var model: String
    /// 调用参数
    var temperature: Double
    var topP: Double
    var maxTokens: Int
    /// 服务端上下文长度（token）。用于发送前裁剪历史；老配置缺省按 8192 处理
    var contextLength: Int
    var timeout: TimeInterval
    /// 是否启用该配置（停用后不出现在切换列表）
    var enabled: Bool
    /// 配置级默认的图片能力（兼容旧配置 / 尚未记录偏好的子模型）。
    /// 聊天时实际按当前子模型从 modelCapabilityPrefs 取，默认模型的值与这里同步。
    var supportsImages: Bool
    /// 配置级默认的文件能力（兼容旧配置 / 尚未记录偏好的子模型）
    var supportsFiles: Bool
    /// 按子模型保存的附件能力偏好（键 = 模型名）。
    /// 老配置没有该字段时为空字典，查询时回落到上面的 supportsImages/supportsFiles。
    var modelCapabilityPrefs: [String: ModelCapabilityPrefs]

    init(id: UUID = UUID(),
         name: String = "新模型",
         protocolType: ProviderProtocol = .openAICompatible,
         baseURL: String = "",
         model: String = "",
         temperature: Double = 0.7,
         topP: Double = 1.0,
         maxTokens: Int = 2048,
         contextLength: Int = 8192,
         timeout: TimeInterval = 60,
         enabled: Bool = true,
         supportsImages: Bool = false,
         supportsFiles: Bool = false,
         modelCapabilityPrefs: [String: ModelCapabilityPrefs] = [:]) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.baseURL = baseURL
        self.model = model
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.contextLength = contextLength
        self.timeout = timeout
        self.enabled = enabled
        self.supportsImages = supportsImages
        self.supportsFiles = supportsFiles
        self.modelCapabilityPrefs = modelCapabilityPrefs
    }

    /// 兼容旧 providers.json：旧文件没有 contextLength / 附件能力字段，不能因为缺字段导致整份配置解码失败
    private enum CodingKeys: String, CodingKey {
        case id, name, protocolType, baseURL, model
        case temperature, topP, maxTokens, contextLength, timeout, enabled
        case supportsImages, supportsFiles, modelCapabilityPrefs
    }

    /// 早期版本的合并开关，只用于读取迁移（不属于当前模型字段，不能进 CodingKeys）
    private enum LegacyCodingKeys: String, CodingKey {
        case supportsAttachments
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        protocolType = try c.decode(ProviderProtocol.self, forKey: .protocolType)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        model = try c.decode(String.self, forKey: .model)
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? 1.0
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 2048
        contextLength = try c.decodeIfPresent(Int.self, forKey: .contextLength) ?? 8192
        timeout = try c.decodeIfPresent(TimeInterval.self, forKey: .timeout) ?? 60
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        // 早期合并开关「图片/文件附件」迁移为图片能力：文件能力更依赖具体服务，不自动继承
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyAttachments = try legacy.decodeIfPresent(Bool.self, forKey: .supportsAttachments)
        supportsImages = try c.decodeIfPresent(Bool.self, forKey: .supportsImages) ?? legacyAttachments ?? false
        supportsFiles = try c.decodeIfPresent(Bool.self, forKey: .supportsFiles) ?? false
        modelCapabilityPrefs = try c.decodeIfPresent([String: ModelCapabilityPrefs].self,
                                                     forKey: .modelCapabilityPrefs) ?? [:]
    }

    /// 本地密钥文件中的账户键（与 id 绑定，改名不影响）
    var keychainAccount: String { id.uuidString }

    /// 某个子模型的能力偏好：
    /// 优先取按模型保存的值；没有记录时回落到配置级开关（兼容旧配置 / 新出现的子模型）
    func capabilityPrefs(for model: String) -> ModelCapabilityPrefs {
        let name = Self.normalizedModel(model)
        if let prefs = modelCapabilityPrefs[name] { return prefs }
        return ModelCapabilityPrefs(supportsImages: supportsImages,
                                    supportsFiles: supportsFiles)
    }

    /// 写入某个子模型的偏好；如果正好是配置的默认模型，同步配置级开关
    mutating func setCapabilityPrefs(_ prefs: ModelCapabilityPrefs, for model: String) {
        let name = Self.normalizedModel(model)
        guard !name.isEmpty else { return }
        modelCapabilityPrefs[name] = prefs
        if name == Self.normalizedModel(self.model) {
            supportsImages = prefs.supportsImages
            supportsFiles = prefs.supportsFiles
        }
    }

    /// 是否任一子模型开启了附件能力（用于判断聊天窗要不要发起探测）
    var hasAnyCapabilityEnabled: Bool {
        if supportsImages || supportsFiles { return true }
        return modelCapabilityPrefs.values.contains { $0.isEnabled }
    }

    private static func normalizedModel(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 规范化后的接口根地址（去尾斜杠）
    var normalizedBaseURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

/// 配置校验错误
enum ConfigValidationError: LocalizedError {
    case emptyName
    case emptyBaseURL
    case invalidURL(String)
    case unsupportedScheme(String)
    case emptyModel
    case temperatureOutOfRange(Double)
    case topPOutOfRange(Double)
    case maxTokensOutOfRange(Int)
    case contextLengthOutOfRange(Int)
    case timeoutOutOfRange(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .emptyName:                  return "配置名称不能为空"
        case .emptyBaseURL:               return "接口地址不能为空"
        case .invalidURL(let s):          return "接口地址格式无效：\(s)"
        case .unsupportedScheme(let s):   return "接口地址只支持 http 或 https，当前为 \(s)"
        case .emptyModel:                 return "模型名称不能为空"
        case .temperatureOutOfRange(let v): return "temperature 需在 0～2 之间，当前 \(v)"
        case .topPOutOfRange(let v):      return "top_p 需在 0～1 之间，当前 \(v)"
        case .maxTokensOutOfRange(let v): return "最大 token 数需在 1～128000 之间，当前 \(v)"
        case .contextLengthOutOfRange(let v): return "上下文长度需在 1024～1000000 之间，当前 \(v)"
        case .timeoutOutOfRange(let v):   return "超时需在 5～600 秒之间，当前 \(Int(v))"
        }
    }
}

/// 配置校验：保存前统一调用，避免非法配置进入路由
enum ConfigValidator {
    static func validate(_ config: ProviderConfig) throws {
        guard !config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigValidationError.emptyName
        }
        let urlString = config.normalizedBaseURL
        guard !urlString.isEmpty else { throw ConfigValidationError.emptyBaseURL }
        guard let url = URL(string: urlString), url.host != nil else {
            throw ConfigValidationError.invalidURL(urlString)
        }
        if let scheme = url.scheme?.lowercased(), !["http", "https"].contains(scheme) {
            throw ConfigValidationError.unsupportedScheme(scheme)
        }
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigValidationError.emptyModel
        }
        guard config.temperature >= 0, config.temperature <= 2 else {
            throw ConfigValidationError.temperatureOutOfRange(config.temperature)
        }
        guard config.topP >= 0, config.topP <= 1 else {
            throw ConfigValidationError.topPOutOfRange(config.topP)
        }
        guard config.maxTokens >= 1, config.maxTokens <= 128_000 else {
            throw ConfigValidationError.maxTokensOutOfRange(config.maxTokens)
        }
        guard config.contextLength >= 1024, config.contextLength <= 1_000_000 else {
            throw ConfigValidationError.contextLengthOutOfRange(config.contextLength)
        }
        guard config.timeout >= 5, config.timeout <= 600 else {
            throw ConfigValidationError.timeoutOutOfRange(config.timeout)
        }
    }
}
