import Foundation

/// 发送前的上下文处理：token 估算与历史裁剪。
/// 全部是纯函数，不碰界面和网络，便于单元测试。
enum ChatContext {

    /// 每条消息在对话模板里的固定开销（角色标记、换行等）
    static let perMessageOverhead = 6

    /// 每张图片附件的 token 估算（视觉模型按图计费，粗估 1000）
    static let perImageTokens = 1000

    /// 整个提示词的模板开销（think=false 时实测约 17 token，这里留余量）
    static let templateOverhead = 32

    /// 一次裁剪的结果
    struct FitResult: Equatable {
        /// 裁剪后要发送的消息
        let messages: [ChatMessage]
        /// 为了塞进预算，丢掉了最早的多少条
        let dropped: Int
    }

    /// 粗略估算一段文字的 token 数。
    /// 本机 qwen3 实测：中文约 1.6 字/token，英文约 4.7 字符/token；
    /// 这里故意估得偏高（按 0.75 token/字、3.5 字符/token），宁可早一点裁剪并提示，
    /// 也不要低估后让模型悄悄丢掉开头。
    static func estimatedTokens(_ text: String) -> Int {
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if isWide(scalar) { cjk += 1 } else { other += 1 }
        }
        let raw = Double(cjk) * 0.75 + Double(other) / 3.5
        return Int((raw * 1.1).rounded(.up))
    }

    /// 估算一组消息的 token 数（含每条消息的模板开销与图片附件）
    static func estimatedTokens(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) {
            $0 + estimatedTokens($1.content) + perMessageOverhead
                + $1.imageCount * perImageTokens
        }
    }

    /// 取最近 keep 条消息；若截断后以 AI 回复开头，再去掉这一条，
    /// 保证发给模型的历史以用户消息开头
    static func recent(_ messages: [ChatMessage], keep: Int) -> [ChatMessage] {
        guard messages.count > keep else { return messages }
        return dropLeadingAssistant(Array(messages.suffix(keep)))
    }

    /// 把历史裁到 token 预算内：从最早的消息开始丢，至少保留最后一条，
    /// 并保证剩下的以用户消息开头
    static func fit(_ messages: [ChatMessage], tokenBudget: Int) -> FitResult {
        var kept = messages
        while kept.count > 1 && estimatedTokens(kept) > tokenBudget {
            kept.removeFirst()
        }
        kept = dropLeadingAssistant(kept)
        return FitResult(messages: kept, dropped: messages.count - kept.count)
    }

    /// 发送历史可用的 token 预算 = 上下文长度 - 留给回复的 - 模板开销。
    /// 回复预留最多占上下文一半，避免 maxReplyTokens 等于/超过上下文时把历史预算挤成 1。
    /// 预算不可能是负数或零，最小给 1
    static func tokenBudget(contextLength: Int, maxReplyTokens: Int) -> Int {
        let reserve = min(maxReplyTokens, max(1, contextLength / 2))
        return max(1, contextLength - reserve - templateOverhead)
    }

    // MARK: - 内部

    /// 中日韩文字、全角符号、假名、谚文及扩展区字符，按"宽字符"计
    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F,       // 谚文字母
             0x2E80...0x303F,       // 部首、CJK 符号与标点
             0x3040...0x33FF,       // 假名、注音、兼容符号
             0x3400...0x4DBF,       // CJK 扩展 A
             0x4E00...0x9FFF,       // CJK 基本区
             0xAC00...0xD7A3,       // 谚文音节
             0xF900...0xFAFF,       // CJK 兼容表意
             0xFE30...0xFE4F,       // 竖排兼容形式
             0xFF00...0xFF60,       // 全角 ASCII、全角标点
             0xFFE0...0xFFE6,
             0x20000...0x3FFFD,     // 扩展 B 及以后、表情符号
             0x1F000...0x1FAFF:     // 表情符号
            return true
        default:
            return false
        }
    }

    /// 去掉开头的 AI 回复；若全是 AI 回复则原样返回
    private static func dropLeadingAssistant(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result = messages
        while result.count > 1, result.first?.role == .assistant {
            result.removeFirst()
        }
        return result
    }
}
