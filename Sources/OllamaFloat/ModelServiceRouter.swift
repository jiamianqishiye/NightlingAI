import Foundation

/// 模型服务路由：根据当前配置把调用分发到 Ollama 原生或 OpenAI 兼容服务
/// 未配置自定义模型时，回退到内置 Ollama（保持原有行为）
final class ModelServiceRouter {
    static let shared = ModelServiceRouter()

    private let ollama = OllamaService.shared
    private let openAI = OpenAICompatibleService()
    private let store = ProviderStore.shared
    private let keychain = KeychainStore.shared

    /// 当前生效的配置描述（用于 UI 显示）
    var currentDescription: String {
        if let config = store.activeConfig() {
            return "\(config.name) · \(currentModel)"
        }
        return "内置 Ollama · \(store.legacyModel)"
    }

    /// 当前模型名：以下拉框选中的值为准（Settings.model 由下拉框写入），
    /// 无自定义配置时就是内置 Ollama 的模型
    var currentModel: String {
        store.legacyModel
    }

    /// 当前激活自定义配置的模型名（无激活配置时为 nil）；
    /// 启动/配置切换时用它对齐下拉框选择，保证"下拉框显示 = 实际服务"
    var activeCustomModelName: String? {
        store.activeConfig()?.model
    }

    /// 当前是否存在可用的自定义配置（配置存在且启用）
    var hasActiveCustomConfig: Bool {
        store.activeConfig() != nil
    }

    /// 当前激活配置 ID（无激活配置时为 nil）
    var activeProviderID: UUID? {
        store.activeConfig()?.id
    }

    /// 发送前上下文预算：自定义配置按自己的 contextLength/maxTokens 计算，
    /// 本地 Ollama 按设置里的上下文长度计算。回复预留不超过上下文的一半，避免预算被挤成 1。
    var contextBudget: (contextLength: Int, maxReplyTokens: Int) {
        if Settings.shared.modelSource.isCustom, let config = store.activeConfig() {
            let context = max(1024, config.contextLength)
            return (context, min(config.maxTokens, max(1, context / 2)))
        }
        let context = max(1024, Settings.shared.localContextLength)
        return (context, min(Self.localMaxTokens, max(1, context / 2)))
    }

    /// 下拉框切换模型后同步"当前服务"（单一事实源 = 下拉框选中项）：
    /// 选本地模型 → 服务切回内置 Ollama（自定义分组仍保留在列表里）；
    /// 选自定义模型 → 激活它归属的配置
    func syncActiveProvider(isCustom: Bool, ownerID: UUID?) {
        if isCustom {
            if let id = ownerID { store.activeID = id }
        } else {
            store.activeID = nil
        }
    }

    /// 所有已启用配置的远端模型 + 每个模型归属的配置 ID。
    /// 下拉框的自定义分组由此构建：列表与"当前服务哪个"解耦，
    /// 选本地模型不会让自定义分组消失。单个配置拉取失败只跳过，不影响其他。
    /// 缓存策略：5 分钟内直接返回缓存（开窗不重复拉远端）；全部拉取失败时
    /// 用旧缓存兜底（附提示）；配置变更后调用方传 force=true 绕过缓存。
    /// 拉列表一律用短超时（5s），不再等满 config.timeout（最长 600s）。
    private var customCache: (models: [String], owners: [String: UUID], error: String?)?
    private var customCacheTime: Date?
    private let customCacheLock = NSLock()
    private let cacheTTL: TimeInterval = 300
    private let listTimeout: TimeInterval = 5

    /// 读缓存（短锁，不跨 await）；返回 nil 表示未命中或已过期
    private func cachedModels() -> (models: [String], owners: [String: UUID], error: String?)? {
        customCacheLock.lock(); defer { customCacheLock.unlock() }
        guard let cache = customCache, let at = customCacheTime,
              Date().timeIntervalSince(at) < cacheTTL else { return nil }
        return cache
    }

    /// 全部失败时的旧缓存兜底（短锁）
    private func staleCachedModels() -> (models: [String], owners: [String: UUID], error: String?)? {
        customCacheLock.lock(); defer { customCacheLock.unlock() }
        return customCache
    }

    /// 写入缓存（短锁）
    private func storeModels(_ value: (models: [String], owners: [String: UUID], error: String?)) {
        customCacheLock.lock(); defer { customCacheLock.unlock() }
        customCache = value
        customCacheTime = Date()
    }

    func customModelOwners(force: Bool = false) async -> (models: [String], owners: [String: UUID], error: String?) {
        if !force, let cache = cachedModels() {
            return cache
        }
        let configs = store.loadAll().filter { $0.enabled }
        // 预取密钥：KeychainStore 不进入并发任务，避免共享状态跨线程访问
        let keys = Dictionary(uniqueKeysWithValues: configs.map {
            ($0.id, keychain.get(for: $0.keychainAccount))
        })
        let ollama = self.ollama
        let openAI = self.openAI
        let shortTimeout = listTimeout
        // 各 provider 并发拉取：串行时 N 个不可达服务最坏要等 N×5s
        let results = await withTaskGroup(of: (UUID, [String]?, String?).self) { group in
            for config in configs {
                group.addTask {
                    let service: ChatServing = config.protocolType == .ollama ? ollama : openAI
                    do {
                        let list = try await service.listModels(
                            baseURL: config.normalizedBaseURL,
                            apiKey: keys[config.id] ?? nil,
                            timeout: min(config.timeout, shortTimeout)
                        )
                        return (config.id, list, nil)
                    } catch {
                        return (config.id, nil, error.localizedDescription)
                    }
                }
            }
            var collected: [(UUID, [String]?, String?)] = []
            for await result in group { collected.append(result) }
            return collected
        }

        // 按配置顺序合并，保证下拉框里的模型顺序稳定
        var models: [String] = []
        var owners: [String: UUID] = [:]
        var firstError: String?
        for config in configs {
            guard let result = results.first(where: { $0.0 == config.id }) else { continue }
            if let list = result.1 {
                for m in list where owners[m] == nil {
                    owners[m] = config.id
                    models.append(m)
                }
            } else if firstError == nil {
                firstError = result.2
            }
        }
        // 全部拉取失败但有旧缓存：先用缓存兜底，避免下拉框自定义分组消失
        if models.isEmpty, firstError != nil, let cache = staleCachedModels() {
            return (cache.models, cache.owners, "自定义服务暂不可达，已显示缓存的模型列表")
        }
        let result = (models, owners, firstError)
        storeModels(result)
        return result
    }

    /// 本地模型列表短缓存：开窗/切换会话时不必每次都请求 /api/tags
    private var localCache: [String]?
    private var localCacheTime: Date?
    private let localCacheLock = NSLock()
    private let localCacheTTL: TimeInterval = 15

    private func cachedLocalModels() -> [String]? {
        localCacheLock.lock(); defer { localCacheLock.unlock() }
        guard let cache = localCache, let at = localCacheTime,
              Date().timeIntervalSince(at) < localCacheTTL else { return nil }
        return cache
    }

    private func storeLocalModels(_ list: [String]) {
        localCacheLock.lock(); defer { localCacheLock.unlock() }
        localCache = list
        localCacheTime = Date()
    }

    /// 内置 Ollama 的本地模型列表（/api/tags，本地接口用短超时即可）。
    /// force=true 跳过短缓存（手动刷新/配置变更时用）
    func localModels(force: Bool = false) async throws -> [String] {
        if !force, let cached = cachedLocalModels() { return cached }
        let list = try await ollama.listModels(
            baseURL: store.legacyBaseURL,
            apiKey: nil,
            timeout: min(60, listTimeout)
        )
        storeLocalModels(list)
        return list
    }

    /// 把下拉框选中的模型名对齐到当前激活配置：
    /// 已知归属且属于其他配置时回退到该配置的默认模型；
    /// 未知归属（模型列表尚未刷新/配置刚新增）时原样使用。
    private func resolvedModel(_ requested: String, for config: ProviderConfig) -> String {
        guard let cache = cachedModels(), let owner = cache.owners[requested],
              owner != config.id else { return requested }
        return config.model
    }

    /// 当前路由的模型是否支持「深度思考」。
    /// true / false = 确定支持 / 不支持；
    /// nil = 不适用（OpenAI 兼容接口本来就不发 think 参数）或查询失败，调用方按"不确定"处理
    func supportsThinking() async -> Bool? {
        if Settings.shared.modelSource.isCustom {
            guard let config = store.activeConfig(), config.protocolType == .ollama else { return nil }
            return await ollama.supportsThinking(
                baseURL: config.normalizedBaseURL,
                model: resolvedModel(currentModel, for: config),
                timeout: min(config.timeout, listTimeout),
                apiKey: keychain.get(for: config.keychainAccount)
            )
        }
        return await ollama.supportsThinking(
            baseURL: store.legacyBaseURL,
            model: currentModel,
            timeout: listTimeout,
            apiKey: nil
        )
    }

    /// 内置 Ollama 当前模型是否支持图片输入（/api/show 的 capabilities 含 vision）。
    /// 返回 nil 表示查询失败/旧版 Ollama 无该字段，调用方按"不支持"保守处理
    func supportsVisionForLocalModel(_ model: String) async -> Bool? {
        await ollama.supportsVision(
            baseURL: store.legacyBaseURL,
            model: model,
            timeout: listTimeout,
            apiKey: nil
        )
    }

    /// 内置 Ollama 单次回复的最大 token 数（聊天窗口估算上下文余量时用同一个值）。
    /// 思考模型的推理也计入该预算（qwen3 一轮思考约 1000+ token），2048 容易把正文截没
    static let localMaxTokens = 4096

    /// 内置 Ollama 的服务地址（提示信息用）
    var localBaseURL: String { store.legacyBaseURL }

    /// 流式对话：把配置中的参数与密钥注入调用
    /// 选中模型来源为自定义且配置存在 → 走自定义服务；否则一律走内置 Ollama
    func streamChat(
        messages: [ChatMessage],
        model: String? = nil,
        deepThink: Bool,
        onChunk: @escaping (String, StreamChunkKind) -> Void
    ) async throws {
        if Settings.shared.modelSource.isCustom {
            // 选中项属于自定义服务，但它的配置已经不在了（被删除 / 配置文件损坏）：
            // 明确报错，而不是拿云端模型名去问本地 Ollama（那只会得到"模型不存在"）
            guard let config = store.activeConfig() else {
                throw ModelServiceError.custom("所选模型所属的配置已不存在，请在下拉框里重新选择模型")
            }
            let contextLength = max(1024, config.contextLength)
            let requested = model ?? config.model
            let options = ChatCallOptions(
                model: resolvedModel(requested, for: config),
                temperature: config.temperature,
                topP: config.topP,
                maxTokens: min(config.maxTokens, max(1, contextLength / 2)),
                timeout: config.timeout,
                // think 仅对 Ollama 原生有意义；OpenAI 兼容侧忽略
                think: config.protocolType == .ollama ? deepThink : false,
                // Ollama 协议的自定义配置同样由应用指定上下文长度，否则长对话会在服务端被悄悄截断
                numCtx: config.protocolType == .ollama ? contextLength : nil,
                apiKey: keychain.get(for: config.keychainAccount)
            )
            try await service(for: config.protocolType).streamChat(
                baseURL: config.normalizedBaseURL,
                options: options,
                messages: messages,
                onChunk: onChunk
            )
        } else {
            let contextLength = max(1024, Settings.shared.localContextLength)
            let options = ChatCallOptions(
                model: model ?? store.legacyModel,
                maxTokens: min(Self.localMaxTokens, max(1, contextLength / 2)),
                timeout: 120,
                think: deepThink,
                // 上下文长度由应用指定，不依赖 Ollama 服务端的环境变量（那个值重启后可能变回去）
                numCtx: contextLength
            )
            try await ollama.streamChat(
                baseURL: store.legacyBaseURL,
                options: options,
                messages: messages,
                onChunk: onChunk
            )
        }
    }

    /// 配置窗口"测试连接"用：验证地址/密钥/模型是否可用
    func testConnection(_ config: ProviderConfig, apiKey: String?) async throws -> [String] {
        try ConfigValidator.validate(config)
        return try await service(for: config.protocolType).listModels(
            baseURL: config.normalizedBaseURL,
            apiKey: apiKey,
            timeout: config.timeout
        )
    }

    /// 设置窗口探测子模型能力用：按短超时拉取单个配置的模型列表。
    /// 失败返回 nil（不阻塞设置窗口，调用方回落到配置里的默认模型）。
    func modelList(for config: ProviderConfig, apiKey: String?) async -> [String]? {
        do {
            let list = try await service(for: config.protocolType).listModels(
                baseURL: config.normalizedBaseURL,
                apiKey: apiKey,
                timeout: min(config.timeout, listTimeout)
            )
            return list
        } catch {
            return nil
        }
    }

    private func service(for type: ProviderProtocol) -> ChatServing {
        switch type {
        case .ollama: return ollama
        case .openAICompatible: return openAI
        }
    }
}
