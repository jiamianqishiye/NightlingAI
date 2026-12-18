import Foundation

/// 单个能力（图片 / 文件）的探测结论。
/// unknown 表示没查清（网络、密钥、旧版服务），调用方应保留用户原来的选择，避免误伤。
enum CapabilitySupport: String, Codable, Sendable, Equatable {
    case supported
    case unsupported
    case unknown
}

/// 一个模型的能力探测结果。
struct ModelCapabilityReport: Sendable, Equatable {
    var images: CapabilitySupport
    var files: CapabilitySupport
    /// 给设置界面显示的一句补充说明（可为空）
    var note: String?

    init(images: CapabilitySupport, files: CapabilitySupport, note: String? = nil) {
        self.images = images
        self.files = files
        self.note = note
    }

    static let unknown = ModelCapabilityReport(images: .unknown, files: .unknown)

    var hasSupportedCapability: Bool {
        images == .supported || files == .supported
    }

    /// 把「探测结论」和「用户保存的开关」合并成聊天界面真正放行的能力：
    /// - 探测明确不支持 → 关闭
    /// - 探测支持 / 不确定 → 沿用用户开关（不确定时保留旧行为）
    static func effective(savedImages: Bool,
                          savedFiles: Bool,
                          report: ModelCapabilityReport?) -> (images: Bool, files: Bool) {
        guard let report else { return (savedImages, savedFiles) }
        return (savedImages && report.images != .unsupported,
                savedFiles && report.files != .unsupported)
    }
}

/// 所有模型（内置 Ollama / 自定义 Ollama / OpenAI 兼容）的图片、文件能力探测。
///
/// 策略：
/// - Ollama 协议优先读 /api/show 的 capabilities（vision / completion）；
///   旧版没有 capabilities 时退化为一次最小对话探测，必要时再做图片挑战。
/// - OpenAI 兼容没有统一的能力接口，用最小对话判断「能否接收文件提取出的文本」，
///   再用一张写有固定代码的图片做挑战，只有真正读出代码才判定支持视觉。
///   请求都限制 token 数，失败即按 unknown 处理。
/// 结果按「协议|地址|模型」缓存，支持/不支持缓存 30 分钟，unknown 只缓存 2 分钟便于重试。
final class ModelCapabilityProbe: @unchecked Sendable {
    static let shared = ModelCapabilityProbe()

    /// 探测用 256×128 图片：白底黑字 `K7Q`（542 字节，完整 PNG）。
    /// 不能只发一张 1×1 图：部分服务会因面积太小拒绝（LongCat 要求 >200px），
    /// 也不能只看 HTTP 200：部分文本模型（如 deepseek-v4-pro）会接受图片但返回
    /// “Unsupported Image”，实际看不到内容。
    /// 用固定三字符做挑战，只有真正读出代码才判定支持视觉。
    /// 图片探测给 640 token：推理模型会先大段思考，上限太小会把支持视觉的模型误判成未确认。
    static let probeImageBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAQAAAACACAIAAABr1yBdAAAB5UlEQVR42u3awQ2AMAwEQfffNLQQpMg5h9kKzCnzox7px5UJBIAEgASABIAEgASABIAEgASABIAEgASABIAEgASABIAEgASABIAEgHQ9gFqo9cO23lMD698z83IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJIBpI3YXz/vuV8HAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMCpoz3uzB/dAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA4Gset6sAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMgHMPeJuPzWNwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAywEAwOUAAOByAA4f7ZeysZfH/XhnRAAAMCIAABgRAACMCAAARgQAACMCAIARAQDAiAAAYEQAADAiAAAYEQAA8j+s/Z65AHZ9nZ/hAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAO4AII2EbQIBIAEgASABIAEgASABIAEgASABIAEgASABIAEgASABIAEgASABIAEgpfYCzN35GvT/Fv8AAAAASUVORK5CYII="

    /// 挑战图里的代码（大小写不敏感）
    static let probeImageCode = "K7Q"


    private struct CacheEntry {
        let report: ModelCapabilityReport
        let expiresAt: Date
    }

    private var cache: [String: CacheEntry] = [:]
    private var inflight: [String: Task<ModelCapabilityReport, Never>] = [:]
    private let lock = NSLock()

    private let supportedTTL: TimeInterval = 1800
    private let unknownTTL: TimeInterval = 120
    private let probeTimeoutCap: TimeInterval = 30

    private init() {}

    // MARK: - 缓存

    static func cacheKey(protocolType: ProviderProtocol,
                         baseURL: String,
                         model: String) -> String {
        let root = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(protocolType.rawValue)|\(root)|\(name)"
    }

    static func cacheKey(for config: ProviderConfig) -> String {
        cacheKey(protocolType: config.protocolType,
                 baseURL: config.baseURL,
                 model: config.model)
    }

    func cachedReport(protocolType: ProviderProtocol,
                      baseURL: String,
                      model: String) -> ModelCapabilityReport? {
        let key = Self.cacheKey(protocolType: protocolType, baseURL: baseURL, model: model)
        lock.lock(); defer { lock.unlock() }
        guard let entry = cache[key], Date() < entry.expiresAt else { return nil }
        return entry.report
    }

    func cachedReport(for config: ProviderConfig) -> ModelCapabilityReport? {
        cachedReport(protocolType: config.protocolType,
                     baseURL: config.baseURL,
                     model: config.model)
    }

    func clearCache() {
        lock.lock(); defer { lock.unlock() }
        cache.removeAll()
    }

    /// 取同一模型的在途任务；没有则原子地创建并登记（短锁，不跨 await）
    private func inFlightTask(for key: String,
                              make: () -> Task<ModelCapabilityReport, Never>)
        -> Task<ModelCapabilityReport, Never> {
        lock.lock(); defer { lock.unlock() }
        if let existing = inflight[key] { return existing }
        let task = make()
        inflight[key] = task
        return task
    }

    /// 探测结束：移除在途任务并写入缓存（短锁）
    private func finishProbe(_ report: ModelCapabilityReport, for key: String) {
        lock.lock(); defer { lock.unlock() }
        inflight[key] = nil
        let ttl = (report.images == .unknown || report.files == .unknown)
            ? unknownTTL : supportedTTL
        cache[key] = CacheEntry(report: report, expiresAt: Date().addingTimeInterval(ttl))
    }

    // MARK: - 探测入口

    func probe(config: ProviderConfig,
               apiKey: String?,
               force: Bool = false) async -> ModelCapabilityReport {
        await probe(protocolType: config.protocolType,
                    baseURL: config.baseURL,
                    model: config.model,
                    apiKey: apiKey,
                    timeout: config.timeout,
                    force: force)
    }

    func probe(protocolType: ProviderProtocol,
               baseURL: String,
               model: String,
               apiKey: String?,
               timeout: TimeInterval,
               force: Bool = false) async -> ModelCapabilityReport {
        let key = Self.cacheKey(protocolType: protocolType, baseURL: baseURL, model: model)
        if !force, let cached = cachedReport(protocolType: protocolType,
                                             baseURL: baseURL,
                                             model: model) {
            return cached
        }

        // 同一模型并发探测（设置窗口全量探测 + 聊天窗切换）只发一轮请求
        let task = inFlightTask(for: key) {
            Task<ModelCapabilityReport, Never> { [weak self] in
                guard let self else { return .unknown }
                return await self.runProbe(protocolType: protocolType,
                                           baseURL: baseURL,
                                           model: model,
                                           apiKey: apiKey,
                                           timeout: timeout,
                                           force: force)
            }
        }

        let report = await task.value
        finishProbe(report, for: key)

        // 通知聊天窗/设置窗刷新（探测可能来自后台任务）
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .ollamaFloatCapabilitiesChanged, object: nil)
        }
        return report
    }

    private func runProbe(protocolType: ProviderProtocol,
                          baseURL: String,
                          model: String,
                          apiKey: String?,
                          timeout: TimeInterval,
                          force: Bool) async -> ModelCapabilityReport {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return ModelCapabilityReport(images: .unknown, files: .unknown,
                                         note: "模型名称为空")
        }
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = (key?.isEmpty == false) ? key : nil
        switch protocolType {
        case .ollama:
            return await probeOllama(baseURL: baseURL, model: name,
                                     apiKey: normalizedKey, timeout: timeout,
                                     force: force)
        case .openAICompatible:
            return await probeOpenAI(baseURL: baseURL, model: name,
                                     apiKey: normalizedKey, timeout: timeout)
        }
    }

    // MARK: - Ollama

    private func probeOllama(baseURL: String,
                             model: String,
                             apiKey: String?,
                             timeout: TimeInterval,
                             force: Bool) async -> ModelCapabilityReport {
        let root = Self.normalizedRoot(baseURL)
        if let caps = await OllamaService.shared.modelCapabilities(
            baseURL: root, model: model, timeout: timeout, apiKey: apiKey, force: force
        ) {
            return Self.report(fromOllamaCapabilities: caps)
        }

        // 旧版 Ollama / 自定义 Ollama 没有 capabilities：用最小对话兜底
        let files = await ollamaChatProbe(root: root, model: model, apiKey: apiKey,
                                          imageBase64: nil, timeout: timeout)
        guard files == .supported else {
            return ModelCapabilityReport(images: .unknown, files: files,
                                         note: "服务未返回 capabilities，无法确认能力")
        }
        let images = await ollamaChatProbe(root: root, model: model, apiKey: apiKey,
                                           imageBase64: Self.probeImageBase64,
                                           timeout: timeout)
        return ModelCapabilityReport(images: images, files: files,
                                     note: "服务未返回 capabilities，已用最小对话探测")
    }

    /// 能否把 Ollama /api/show 的 capabilities 映射成两项能力（内部可见，便于测试）
    static func report(fromOllamaCapabilities caps: Set<String>?) -> ModelCapabilityReport {
        guard let caps else { return .unknown }
        let images: CapabilitySupport = caps.contains("vision") ? .supported : .unsupported
        // completion 表示这是生成式对话模型；embedding 等模型不能接收文件提取文本
        let files: CapabilitySupport = caps.contains("completion") ? .supported : .unsupported
        return ModelCapabilityReport(images: images, files: files)
    }

    private func ollamaChatProbe(root: String,
                                 model: String,
                                 apiKey: String?,
                                 imageBase64: String?,
                                 timeout: TimeInterval) async -> CapabilitySupport {
        guard let url = URL(string: root + "/api/chat") else { return .unknown }
        var message: [String: Any] = [
            "role": "user",
            "content": imageBase64 == nil
                ? "hi"
                : "This image contains a 3-character code. Reply with only the code, no explanation."
        ]
        if let imageBase64 {
            message["images"] = [imageBase64]
        }
        var body: [String: Any] = [
            "model": model,
            "messages": [message],
            "stream": false,
            "options": ["num_predict": imageBase64 == nil ? 1 : 640]
        ]
        var result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
        var support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
        if imageBase64 != nil, support == .supported {
            support = Self.verifyImageResponse(body: result.data)
        }
        // 无 HTTP 响应（超时/瞬时断网）时重试一次，避免把支持项误判成未确认
        if support == .unknown, result.status == nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
            result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
            support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
            if imageBase64 != nil, support == .supported {
                support = Self.verifyImageResponse(body: result.data)
            }
        }
        // 少数服务对 options 参数挑剔：去掉参数再试一次
        if support == .unsupported,
           let message = Self.errorMessage(in: result.data),
           Self.isParameterError(message) {
            body.removeValue(forKey: "options")
            result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
            support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
            if imageBase64 != nil, support == .supported {
                support = Self.verifyImageResponse(body: result.data)
            }
        }
        return support
    }

    // MARK: - OpenAI 兼容

    private func probeOpenAI(baseURL: String,
                             model: String,
                             apiKey: String?,
                             timeout: TimeInterval) async -> ModelCapabilityReport {
        let root = OpenAICompatibleService().v1Root(baseURL)
        let files = await openAIChatProbe(root: root, model: model, apiKey: apiKey,
                                          imageBase64: nil, timeout: timeout)
        var images: CapabilitySupport = .unknown
        if files == .supported {
            images = await openAIChatProbe(root: root, model: model, apiKey: apiKey,
                                           imageBase64: Self.probeImageBase64,
                                           timeout: timeout)
        }

        var note: String?
        if files == .unsupported {
            note = "模型不能完成对话请求"
        } else if files == .unknown {
            note = "连接或密钥异常，无法确认能力"
        } else if images == .unknown {
            note = "文件可用，图片能力未能确认"
        }
        return ModelCapabilityReport(images: images, files: files, note: note)
    }

    private func openAIChatProbe(root: String,
                                 model: String,
                                 apiKey: String?,
                                 imageBase64: String?,
                                 timeout: TimeInterval) async -> CapabilitySupport {
        guard let url = URL(string: root + "/chat/completions") else { return .unknown }
        let content: Any
        if let imageBase64 {
            content = [
                ["type": "text",
                 "text": "This image contains a 3-character code. Reply with only the code, no explanation."],
                ["type": "image_url",
                 "image_url": ["url": "data:image/png;base64,\(imageBase64)"]]
            ] as [[String: Any]]
        } else {
            content = "hi"
        }
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": content]],
            "stream": false,
            "max_tokens": imageBase64 == nil ? 8 : 640
        ]
        var result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
        var support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
        if imageBase64 != nil, support == .supported {
            support = Self.verifyImageResponse(body: result.data)
        }
        // 无 HTTP 响应（超时/瞬时断网）时重试一次，避免把支持项误判成未确认
        if support == .unknown, result.status == nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
            result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
            support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
            if imageBase64 != nil, support == .supported {
                support = Self.verifyImageResponse(body: result.data)
            }
        }
        // 新推理模型可能只接受 max_completion_tokens 或不允许该参数：去掉再试
        if support == .unsupported,
           let message = Self.errorMessage(in: result.data),
           Self.isParameterError(message) {
            body.removeValue(forKey: "max_tokens")
            result = await Self.sendJSON(url: url, body: body, apiKey: apiKey,
                                         timeout: min(timeout, probeTimeoutCap))
            support = Self.classifyProbe(status: result.status, body: result.data,
                                         isImage: imageBase64 != nil)
            if imageBase64 != nil, support == .supported {
                support = Self.verifyImageResponse(body: result.data)
            }
        }
        return support
    }

    // MARK: - HTTP / 解析（纯函数，便于单元测试）

    struct ProbeHTTPResult {
        let status: Int?
        let data: Data
    }

    private static func sendJSON(url: URL,
                                 body: [String: Any],
                                 apiKey: String?,
                                 timeout: TimeInterval) async -> ProbeHTTPResult {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = max(1, timeout)
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return ProbeHTTPResult(status: (response as? HTTPURLResponse)?.statusCode,
                                   data: data)
        } catch {
            return ProbeHTTPResult(status: nil, data: Data())
        }
    }

    /// 从错误响应里取 message（兼容 OpenAI `{"error":{"message":...}}`、
    /// Ollama `{"error":"..."}` 和常见 `{"detail":"..."}`）
    static func errorMessage(in data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let error = object["error"] as? String, !error.isEmpty { return error }
        if let error = object["error"] as? [String: Any] {
            if let message = error["message"] as? String, !message.isEmpty { return message }
            if let type = error["type"] as? String, !type.isEmpty { return type }
        }
        if let detail = object["detail"] as? String, !detail.isEmpty { return detail }
        if let message = object["message"] as? String, !message.isEmpty { return message }
        return nil
    }

    /// 图片挑战的响应判定：只有真正读出挑战代码才算支持视觉。
    /// 不能只看 HTTP 200——部分文本模型（如 deepseek-v4-pro）会接受图片请求但返回
    /// “Unsupported Image / cannot see image”，必须再检查内容。
    static func verifyImageResponse(body: Data) -> CapabilitySupport {
        guard !body.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return .unknown }

        var content = ""
        var reasoning = ""

        // OpenAI 兼容（非流式）：choices[0].message / delta
        if let choices = object["choices"] as? [[String: Any]],
           let first = choices.first {
            if let message = first["message"] as? [String: Any] {
                content = textValue(message["content"])
                reasoning = textValue(message["reasoning_content"])
            } else if let delta = first["delta"] as? [String: Any] {
                content = textValue(delta["content"])
                reasoning = textValue(delta["reasoning_content"])
            }
        }
        // Ollama 原生：message.content / message.thinking
        if let message = object["message"] as? [String: Any] {
            content += " " + textValue(message["content"])
            reasoning += " " + textValue(message["thinking"])
        }

        // 先看明确的“看不到图片”表述，再找代码：否则“我看不到，但猜是 K7Q”
        // 这种回复会被误判为支持视觉
        let lower = (content + "\n" + reasoning).lowercased()
        let negativeKeys = [
            "cannot see", "can't see", "can not see", "unable to see",
            "not able to see", "don't have access", "do not have access",
            "no access to the image", "unsupported image", "image unsupported",
            "image is not supported", "image not supported", "cannot view",
            "can't view", "unable to view", "no image provided",
            "无法查看图片", "无法看到图片", "看不到图片", "不支持图片"
        ]
        if negativeKeys.contains(where: { lower.contains($0) }) {
            return .unsupported
        }

        let normalizedContent = normalizeCode(content)
        let normalizedReasoning = normalizeCode(reasoning)
        if normalizedContent.contains(probeImageCode)
            || normalizedReasoning.contains(probeImageCode) {
            return .supported
        }

        // 返回了内容但没读出代码：可能是描述/拒绝，按不确定处理，避免误判
        return .unknown
    }

    private static func textValue(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let parts = value as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined(separator: " ")
        }
        if let part = value as? [String: Any], let text = part["text"] as? String {
            return text
        }
        return ""
    }

    private static func normalizeCode(_ text: String) -> String {
        text.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 根据 HTTP 状态 + 响应体判断探测结论（内部可见，便于测试）
    static func classifyProbe(status: Int?,
                              body: Data,
                              isImage: Bool) -> CapabilitySupport {
        guard let status else { return .unknown }
        let message = errorMessage(in: body) ?? ""
        let lower = message.lowercased()

        if (200...299).contains(status) {
            guard !message.isEmpty else { return .supported }
            // 200 但响应里带 error：图片明确的拒绝算不支持，其余按不确定
            if isImage && isImageRelated(lower) { return .unsupported }
            return .unknown
        }

        if status == 401 || status == 403 { return .unknown }
        if status == 404 || status == 408 || status == 429 { return .unknown }
        if status >= 500 { return .unknown }

        if status == 400 || status == 415 || status == 422 {
            if isAuthError(lower) { return .unknown }
            if isModelMissing(lower) { return .unknown }
            // 图片本身损坏/无法解码是载荷问题，不能据此判定模型不支持视觉
            if isImage && isImagePayloadError(lower) { return .unknown }
            // 图片探测遇到泛化的 400（没提图片/内容类型）时不轻易下结论
            if isImage && !isImageRelated(lower) && !message.isEmpty {
                return .unknown
            }
            return .unsupported
        }
        return .unknown
    }

    static func isAuthError(_ lower: String) -> Bool {
        let keys = ["api key", "apikey", "unauthorized", "authentication",
                    "invalid key", "permission", "forbidden",
                    "invalid token", "expired token", "access token"]
        return keys.contains { lower.contains($0) }
    }

    static func isModelMissing(_ lower: String) -> Bool {
        guard lower.contains("model") else { return false }
        let keys = ["not found", "not exist", "does not exist", "unknown model",
                    "no such model", "unsupported model"]
        return keys.contains { lower.contains($0) }
    }

    static func isImageRelated(_ lower: String) -> Bool {
        let keys = ["image", "vision", "multimodal", "modality", "content type",
                    "image_url", "media type"]
        return keys.contains { lower.contains($0) }
    }

    /// 图片载荷损坏（不是模型能力问题）
    static func isImagePayloadError(_ lower: String) -> Bool {
        let keys = ["corrupted", "truncated", "could not be decoded",
                    "cannot decode", "failed to decode", "invalid image data",
                    "invalid base64"]
        return keys.contains { lower.contains($0) }
    }

    static func isParameterError(_ message: String) -> Bool {
        let lower = message.lowercased()
        let keys = ["max_tokens", "max completion", "max_completion_tokens",
                    "temperature", "top_p", "unsupported parameter",
                    "unknown parameter", "unrecognized request argument",
                    "invalid parameter"]
        return keys.contains { lower.contains($0) }
    }

    private static func normalizedRoot(_ baseURL: String) -> String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

extension Notification.Name {
    /// 任一模型的能力探测结果更新（设置窗口自动探测 / 聊天窗后台探测）
    static let ollamaFloatCapabilitiesChanged = Notification.Name("ollamafloat.capabilitiesChanged")
}
