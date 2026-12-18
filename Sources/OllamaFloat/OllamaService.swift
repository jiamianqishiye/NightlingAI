import Foundation

// MARK: - Ollama 线上协议模型：content 是正文，thinking 是推理过程（新版独立字段）

struct OllamaWireMessage: Codable, Sendable {
    let role: String
    let content: String
    let thinking: String?
    /// 图片附件：base64（不含 data: 前缀）；nil = 不发送该字段。
    /// 旧版 Ollama 响应里没有这个字段，解码时按缺失处理
    let images: [String]?
}

private struct ChatRequest: Encodable {
    let model: String
    let messages: [OllamaWireMessage]
    let stream: Bool
    let options: Options
    /// false = 跳过 thinking，日常问答秒回；true = 保留推理；
    /// nil = 不发送该字段（模型不具备 thinking 能力时，带这个参数可能被服务端直接拒绝）
    let think: Bool?

    struct Options: Encodable {
        let temperature: Double
        let topP: Double
        let numPredict: Int
        /// 上下文长度；nil = 不发送，用 Ollama 服务端的默认值
        let numCtx: Int?

        enum CodingKeys: String, CodingKey {
            case temperature
            case topP = "top_p"
            case numPredict = "num_predict"
            case numCtx = "num_ctx"
        }
    }
}

private struct ShowResponse: Decodable {
    let capabilities: [String]?
}

private struct ChatChunk: Decodable {
    let message: OllamaWireMessage?
    let done: Bool?
    let error: String?
}

private struct TagsResponse: Decodable {
    let models: [ModelEntry]?
}

private struct ModelEntry: Decodable {
    let name: String
}

/// Ollama 原生服务：/api/tags + /api/chat（NDJSON 流式）
/// 线程安全说明：无共享可变状态（thinkingCache 由锁保护），可在并发任务中调用
final class OllamaService: ChatServing, @unchecked Sendable {
    static let shared = OllamaService()

    func listModels(baseURL: String, apiKey: String?, timeout: TimeInterval) async throws -> [String] {
        let root = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: root + "/api/tags") else { throw ModelServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        if let key = apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try checkStatus(response, data: data)
        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        return (decoded.models ?? []).map(\.name).sorted()
    }

    /// 模型能力缓存（"服务地址|模型名" → capabilities 集合）；只记录查到的确定结果。
    /// 流式请求、深度模式检测与内置视觉能力探测可能并发查询，需加锁保护
    private var capabilityCache: [String: Set<String>] = [:]
    private let capabilityCacheLock = NSLock()

    private func cachedCapabilities(for key: String) -> Set<String>? {
        capabilityCacheLock.lock(); defer { capabilityCacheLock.unlock() }
        return capabilityCache[key]
    }

    private func storeCapabilities(_ value: Set<String>, for key: String) {
        capabilityCacheLock.lock(); defer { capabilityCacheLock.unlock() }
        capabilityCache[key] = value
    }

    /// 查询 /api/show 的 capabilities 字段并缓存。
    /// 返回 nil 表示查不到（接口失败 / 旧版 Ollama 没有该字段），调用方按"不确定"处理
    private func capabilities(baseURL: String,
                              model: String,
                              timeout: TimeInterval,
                              apiKey: String?,
                              force: Bool = false) async -> Set<String>? {
        let root = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cacheKey = root + "|" + model
        if !force, let cached = cachedCapabilities(for: cacheKey) { return cached }

        guard let url = URL(string: root + "/api/show") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = min(timeout, 10)
        if let key = apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONEncoder().encode(["model": model])

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let capabilities = Self.parseCapabilities(data) else { return nil }
        storeCapabilities(capabilities, for: cacheKey)
        return capabilities
    }

    /// 解析 /api/show 响应里的 capabilities（内部可见，便于单元测试）
    static func parseCapabilities(_ data: Data) -> Set<String>? {
        guard let info = try? JSONDecoder().decode(ShowResponse.self, from: data),
              let capabilities = info.capabilities else { return nil }
        return Set(capabilities)
    }

    /// 模型是否具备 thinking 能力
    func supportsThinking(baseURL: String,
                          model: String,
                          timeout: TimeInterval,
                          apiKey: String? = nil) async -> Bool? {
        await capabilities(baseURL: baseURL, model: model,
                           timeout: timeout, apiKey: apiKey)?.contains("thinking")
    }

    /// 模型是否具备视觉（图片输入）能力；Ollama 新版 /api/show 的 capabilities 含 "vision"
    func supportsVision(baseURL: String,
                        model: String,
                        timeout: TimeInterval,
                        apiKey: String? = nil) async -> Bool? {
        await capabilities(baseURL: baseURL, model: model,
                           timeout: timeout, apiKey: apiKey)?.contains("vision")
    }

    /// 查询模型完整能力集合（供统一能力探测使用）。
    /// 返回 nil 表示查询失败或旧版 Ollama 没有 capabilities 字段
    func modelCapabilities(baseURL: String,
                           model: String,
                           timeout: TimeInterval,
                           apiKey: String? = nil,
                           force: Bool = false) async -> Set<String>? {
        await capabilities(baseURL: baseURL, model: model,
                           timeout: timeout, apiKey: apiKey, force: force)
    }

    func streamChat(
        baseURL: String,
        options: ChatCallOptions,
        messages: [ChatMessage],
        onChunk: @escaping (String, StreamChunkKind) -> Void
    ) async throws {
        let root = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: root + "/api/chat") else { throw ModelServiceError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = options.timeout
        if let key = options.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        // 实测（Ollama 0.40.x + qwen3）：think=false 并不会关闭思考，而是把推理
        // 裸写进 content 字段（没有任何 <think> 标签，事后无法剥离）——这正是
        // "思考混进正文"的根源。唯一干净的形态是 think=true：推理进独立 thinking
        // 字段、正文进 content，协议级分离。因此只要模型支持 thinking 就一律发 true。
        let think: Bool? = (await supportsThinking(baseURL: baseURL, model: options.model,
                                                   timeout: options.timeout,
                                                   apiKey: options.apiKey) == true)
            ? true : nil

        let wire = messages.map { msg -> OllamaWireMessage in
            let images = msg.imagePayloads.map { $0.data.base64EncodedString() }
            return OllamaWireMessage(role: msg.role.rawValue, content: msg.content,
                                     thinking: nil, images: images.isEmpty ? nil : images)
        }
        let opts = ChatRequest.Options(
            temperature: options.temperature,
            topP: options.topP,
            numPredict: options.maxTokens,
            numCtx: options.numCtx
        )
        request.httpBody = try JSONEncoder().encode(
            ChatRequest(model: options.model, messages: wire, stream: true,
                        options: opts, think: think)
        )

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try checkStatus(response, data: nil)

        var buffer = Data()
        for try await byte in bytes {
            if Task.isCancelled { throw ModelServiceError.cancelled }
            buffer.append(byte)
            if byte == 0x0A {
                try handleLine(buffer, onChunk: onChunk)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty { try handleLine(buffer, onChunk: onChunk) }
    }

    private func checkStatus(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 { throw ModelServiceError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            var detail = ""
            if let data, let json = try? JSONDecoder().decode(ChatChunk.self, from: data) {
                detail = json.error ?? ""
            }
            throw ModelServiceError.badStatus(http.statusCode, detail)
        }
    }

    /// 解析单行 NDJSON（内部可见，便于单元测试）
    func handleLine(_ data: Data, onChunk: (String, StreamChunkKind) -> Void) throws {
        guard !data.isEmpty else { return }
        guard let chunk = try? JSONDecoder().decode(ChatChunk.self, from: data) else { return }
        if let error = chunk.error, !error.isEmpty {
            throw ModelServiceError.serverError(error)
        }
        // 新版 Ollama：thinking 独立字段，单独回调为 .thinking
        if let thinking = chunk.message?.thinking, !thinking.isEmpty {
            onChunk(thinking, .thinking)
        }
        if let content = chunk.message?.content, !content.isEmpty {
            onChunk(content, .content)
        }
    }
}
