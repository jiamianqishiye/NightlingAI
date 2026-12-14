import Foundation

/// 统一错误信息（所有服务实现共用，UI 只展示这个）
enum ModelServiceError: LocalizedError, Equatable {
    case invalidURL
    case badStatus(Int, String)
    case unauthorized
    case serverError(String)
    case decodeFailed
    case timeout
    case cancelled
    case custom(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "接口地址无效"
        case .badStatus(let code, let detail):
            let hint = detail.isEmpty ? "" : "：\(detail)"
            return "服务返回 HTTP \(code)\(hint)"
        case .unauthorized:
            return "认证失败（401），请检查 API Key 是否正确"
        case .serverError(let msg):
            return "模型服务错误：\(msg)"
        case .decodeFailed:
            return "服务响应格式无法解析"
        case .timeout:
            return "请求超时，请检查网络或服务状态"
        case .cancelled:
            return "请求已取消"
        case .custom(let msg):
            return msg
        }
    }
}

/// 统一调用参数：协议无关的公共部分
struct ChatCallOptions {
    let model: String
    let temperature: Double
    let topP: Double
    let maxTokens: Int
    let timeout: TimeInterval
    /// Ollama 专用：是否保留 thinking
    let think: Bool
    /// Ollama 专用：上下文长度（num_ctx）；nil = 不随请求发送，用 Ollama 服务端的默认值
    let numCtx: Int?
    /// 认证信息（OpenAI 兼容用 Bearer，Ollama 通常为空）
    let apiKey: String?

    init(model: String,
         temperature: Double = 0.7,
         topP: Double = 1.0,
         maxTokens: Int = 2048,
         timeout: TimeInterval = 60,
         think: Bool = false,
         numCtx: Int? = nil,
         apiKey: String? = nil) {
        self.model = model
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.timeout = timeout
        self.think = think
        self.numCtx = numCtx
        self.apiKey = apiKey
    }
}

/// 流式回调的内容类型
enum StreamChunkKind: Equatable {
    case content      // 正文
    case thinking    // 模型的推理过程
}

/// 所有模型服务实现必须遵循的协议
protocol ChatServing {
    /// 拉取可用模型名；不支持列举的服务返回配置中的单个模型
    func listModels(baseURL: String, apiKey: String?, timeout: TimeInterval) async throws -> [String]

    /// 流式对话：逐块回调正文。
    /// 回调第二个参数区分内容类型：.content=正文 / .thinking=模型的内心推理（深度模式才会有）
    func streamChat(
        baseURL: String,
        options: ChatCallOptions,
        messages: [ChatMessage],
        onChunk: @escaping (String, StreamChunkKind) -> Void
    ) async throws
}

/// 流式对话的回调类型定义见文件上方 StreamChunkKind
