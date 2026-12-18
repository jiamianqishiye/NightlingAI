import Foundation

/// 消息附件：图片或文档。
/// 二进制内容存在 AttachmentStore（attachments/ 目录），这里只存元数据，
/// 避免把 base64 塞进 sessions.json 让文件膨胀。
struct ChatAttachment: Codable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case image   // 走视觉通道（Ollama images / OpenAI image_url）
        case file    // 本地提取文本后拼进正文
    }

    let id: UUID
    var kind: Kind
    /// 原始文件名（展示用）
    var fileName: String
    /// MIME 类型（image/png、application/pdf 等）
    var mimeType: String
    /// 磁盘上的存储文件名（attachments/ 目录内），读取二进制时用
    var storedName: String
    /// 文件类附件本地提取出的文本（发送时拼进正文，并留存便于回看）
    var extractedText: String?

    init(id: UUID = UUID(),
         kind: Kind,
         fileName: String,
         mimeType: String,
         storedName: String,
         extractedText: String? = nil) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.storedName = storedName
        self.extractedText = extractedText
    }
}

/// 发送时由附件二进制临时填充的图片负载，不写入 sessions.json
struct ChatImagePayload: Sendable, Equatable {
    let data: Data
    let mimeType: String
}

/// 一条对话消息，用于本地持久化与界面渲染
struct ChatMessage: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let role: Role
    let content: String
    /// 附件元数据（旧消息缺省为空数组）
    var attachments: [ChatAttachment]
    /// 仅本次发送使用：图片二进制（编码进请求体），不持久化
    var imagePayloads: [ChatImagePayload]

    enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    init(id: UUID = UUID(),
         role: Role,
         content: String,
         attachments: [ChatAttachment] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.attachments = attachments
        self.imagePayloads = []
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, content, attachments
    }

    /// 兼容旧 sessions.json：旧消息没有 attachments 字段时为空数组
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        attachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        imagePayloads = []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(content, forKey: .content)
        try c.encode(attachments, forKey: .attachments)
    }

    /// 图片附件数量（上下文估算用）
    var imageCount: Int { attachments.filter { $0.kind == .image }.count }

    /// 持久化比较时忽略临时负载，避免相同内容因 payload 不同被判为不等
    static func == (lhs: ChatMessage, rhs: ChatMessage) -> Bool {
        lhs.id == rhs.id && lhs.role == rhs.role
            && lhs.content == rhs.content && lhs.attachments == rhs.attachments
    }
}

/// 一个会话：标题 + 更新时间 + 消息列表
struct ChatSession: Codable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var messages: [ChatMessage]

    init(id: UUID = UUID(),
         title: String = "新对话",
         createdAt: Date = Date(),
         updatedAt: Date = Date(),
         messages: [ChatMessage] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }

    /// 用首条用户消息生成标题（限长、去换行）
    static func makeTitle(from messages: [ChatMessage]) -> String {
        guard let first = messages.first(where: { $0.role == .user }) else { return "新对话" }
        let oneLine = first.content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !oneLine.isEmpty else { return "新对话" }
        return oneLine.count > 24 ? String(oneLine.prefix(24)) + "…" : oneLine
    }
}
