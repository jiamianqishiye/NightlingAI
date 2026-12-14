import Foundation

/// OpenAI 兼容服务：/v1/chat/completions（SSE 流式）
/// 适配 DeepSeek、Moonshot、OpenAI、通义、本地 llama-server 等
final class OpenAICompatibleService: ChatServing, @unchecked Sendable {

    // MARK: - 线上协议模型

    /// OpenAI 多模态 content：纯文本或「文本 + 图片」分块数组
    private enum WireContent: Encodable {
        case text(String)
        case parts([WirePart])

        struct WirePart: Encodable {
            let type: String
            let text: String?
            let imageURL: ImageURL?

            struct ImageURL: Encodable {
                let url: String
            }

            enum CodingKeys: String, CodingKey {
                case type, text
                case imageURL = "image_url"
            }
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .text(let s):
                var c = encoder.singleValueContainer()
                try c.encode(s)
            case .parts(let parts):
                var c = encoder.singleValueContainer()
                try c.encode(parts)
            }
        }
    }

    private struct WireMessage: Encodable {
        let role: String
        let content: WireContent
    }

    private struct ChatRequest: Encodable {
        let model: String
        let messages: [WireMessage]
        let stream: Bool
        let temperature: Double
        let topP: Double
        let maxTokens: Int

        enum CodingKeys: String, CodingKey {
            case model, messages, stream, temperature
            case topP = "top_p"
            case maxTokens = "max_tokens"
        }
    }

    private struct SSEChunk: Decodable {
        let choices: [Choice]?
        let error: ErrorBody?

        struct Choice: Decodable {
            let delta: Delta?
        }
        struct Delta: Decodable {
            let content: String?
            let reasoningContent: String?

            enum CodingKeys: String, CodingKey {
                case content
                case reasoningContent = "reasoning_content"
            }
        }
        struct ErrorBody: Decodable {
            let message: String?
        }
    }

    private struct ModelsResponse: Decodable {
        let data: [ModelEntry]?
    }
    private struct ModelEntry: Decodable {
        let id: String
    }

    // MARK: - ChatServing

    /// 规范化 OpenAI 兼容根地址：兼容"填根路径"与"已带 /v1 版本段"两种写法，
    /// 避免双重拼接产生 /v1/v1/... 404
    /// - https://api.deepseek.com     → https://api.deepseek.com/v1
    /// - https://api.deepseek.com/v1  → https://api.deepseek.com/v1（不重复追加）
    /// 规范化 OpenAI 兼容根地址（内部可见，便于单元测试）
    func v1Root(_ baseURL: String) -> String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.range(of: #"/v\d+$"#, options: .regularExpression) != nil {
            return trimmed
        }
        return trimmed + "/v1"
    }

    func listModels(baseURL: String, apiKey: String?, timeout: TimeInterval) async throws -> [String] {
        guard let url = URL(string: v1Root(baseURL) + "/models") else { throw ModelServiceError.invalidURL }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        if let key = apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try checkStatus(response, data: data)
        guard let decoded = try? JSONDecoder().decode(ModelsResponse.self, from: data) else {
            throw ModelServiceError.decodeFailed
        }
        return (decoded.data ?? []).map(\.id).sorted()
    }

    func streamChat(
        baseURL: String,
        options: ChatCallOptions,
        messages: [ChatMessage],
        onChunk: @escaping (String, StreamChunkKind) -> Void
    ) async throws {
        guard let url = URL(string: v1Root(baseURL) + "/chat/completions") else {
            throw ModelServiceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = options.timeout
        if let key = options.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let wire = messages.map { msg -> WireMessage in
            guard !msg.imagePayloads.isEmpty else {
                return WireMessage(role: msg.role.rawValue, content: .text(msg.content))
            }
            var parts: [WireContent.WirePart] = []
            if !msg.content.isEmpty {
                parts.append(WireContent.WirePart(type: "text", text: msg.content, imageURL: nil))
            }
            for payload in msg.imagePayloads {
                let b64 = payload.data.base64EncodedString()
                parts.append(WireContent.WirePart(
                    type: "image_url",
                    text: nil,
                    imageURL: .init(url: "data:\(payload.mimeType);base64,\(b64)")))
            }
            return WireMessage(role: msg.role.rawValue, content: .parts(parts))
        }
        request.httpBody = try JSONEncoder().encode(
            ChatRequest(model: options.model, messages: wire, stream: true,
                        temperature: options.temperature, topP: options.topP,
                        maxTokens: options.maxTokens)
        )

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try checkStatus(response, data: nil)

        // SSE：每个事件以 data: 开头，空行分隔，[DONE] 结束
        // 按字节累积到换行再转 String，避免 UTF-8 中文被逐字节拆坏
        var lineData = Data()
        for try await byte in bytes {
            if Task.isCancelled { throw ModelServiceError.cancelled }
            if byte == 0x0A {
                if let line = String(data: lineData, encoding: .utf8) {
                    try handleSSELine(line, onChunk: onChunk)
                }
                lineData.removeAll(keepingCapacity: true)
            } else {
                lineData.append(byte)
            }
        }
        if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
            try handleSSELine(line, onChunk: onChunk)
        }
    }

    // MARK: - 内部

    private func checkStatus(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ModelServiceError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            var detail = ""
            if let data, let json = try? JSONDecoder().decode(SSEChunk.self, from: data) {
                detail = json.error?.message ?? ""
            }
            // 把请求路径带进错误信息，404 时可直接看出实际打到了哪个端点
            if let path = http.url?.path {
                detail = detail.isEmpty ? path : "\(detail)（请求：\(path)）"
            }
            throw ModelServiceError.badStatus(http.statusCode, detail)
        }
    }

    /// 解析单行 SSE（内部可见，便于单元测试）
    func handleSSELine(_ line: String, onChunk: (String, StreamChunkKind) -> Void) throws {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(SSEChunk.self, from: data) else { return }

        if let msg = chunk.error?.message, !msg.isEmpty {
            throw ModelServiceError.serverError(msg)
        }
        // reasoning_content（部分推理模型）当思考过程展示；正文优先
        if let reasoning = chunk.choices?.first?.delta?.reasoningContent, !reasoning.isEmpty {
            onChunk(reasoning, .thinking)
        }
        if let content = chunk.choices?.first?.delta?.content, !content.isEmpty {
            onChunk(content, .content)
        }
    }
}
