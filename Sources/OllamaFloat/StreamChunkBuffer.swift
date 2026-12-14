import Foundation

/// 流式 chunk 合并缓冲：原生侧先按 40ms 攒批，再一次性调用 JS，
/// 避免每个 token 都走一次 `evaluateJavaScript`。
/// 线程安全：发送回调在后台线程，UI 刷新在主线程，两侧都可能访问。
final class StreamChunkBuffer: @unchecked Sendable {

    struct Entry: Equatable {
        let generation: UInt64
        let text: String
        let kind: StreamChunkKind
    }

    private var entries: [Entry] = []
    private let lock = NSLock()
    /// 是否已经安排了一次延迟 flush；避免每个 chunk 都排一个定时器
    private var flushScheduled = false

    /// 追加一个 chunk。返回 true 表示调用方需要安排一次 flush；
    /// 已有待执行的 flush 时返回 false（内容会在那一次一起送走）。
    @discardableResult
    func append(_ text: String, kind: StreamChunkKind, generation: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        entries.append(Entry(generation: generation, text: text, kind: kind))
        guard !flushScheduled else { return false }
        flushScheduled = true
        return true
    }

    /// 取出全部缓冲并清空；同时允许下一轮重新安排 flush。
    func drain() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        let result = entries
        entries.removeAll(keepingCapacity: true)
        flushScheduled = false
        return result
    }

    /// 只保留当前请求代号的内容：停止/超时后迟到的旧响应直接丢弃
    static func valid(_ entries: [Entry], generation: UInt64) -> [Entry] {
        entries.filter { $0.generation == generation }
    }

    /// 转成 JS `queueChunks` 需要的 [[文本, 类型], ...]
    static func payload(_ entries: [Entry]) -> [[String]] {
        entries.map { entry in
            switch entry.kind {
            case .thinking: return [entry.text, "thinking"]
            case .content:  return [entry.text, "content"]
            }
        }
    }

    /// 这一批里是否包含正文（用于把「思考中…」切到「正在生成…」）
    static func hasContent(_ entries: [Entry]) -> Bool {
        entries.contains { $0.kind == .content }
    }
}
