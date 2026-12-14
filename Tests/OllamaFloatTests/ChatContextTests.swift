import Testing
@testable import OllamaFloat

/// ChatContext 纯函数的行为测试（token 估算按本机实测标定，断言只卡区间不卡精确值）
struct ChatContextTests {

    private func msg(_ role: ChatMessage.Role, _ text: String) -> ChatMessage {
        ChatMessage(role: role, content: text)
    }

    // MARK: - token 估算

    @Test func 中文按宽字符偏高估算() {
        // 100 个汉字：约 0.75 token/字 × 1.1 余量 ≈ 83
        let tokens = ChatContext.estimatedTokens(String(repeating: "聊", count: 100))
        #expect(tokens >= 75 && tokens <= 95)
    }

    @Test func 英文按字符估算() {
        // 350 个 ASCII 字符：约 3.5 字符/token → 约 100（含 1.1 余量）
        let tokens = ChatContext.estimatedTokens(String(repeating: "a", count: 350))
        #expect(tokens >= 95 && tokens <= 120)
    }

    @Test func 空字符串估算为零() {
        #expect(ChatContext.estimatedTokens("") == 0)
    }

    @Test func 混合文本在中文英文之间() {
        let mixed = String(repeating: "聊天chat", count: 50)   // 100 汉字 + 200 ASCII
        let tokens = ChatContext.estimatedTokens(mixed)
        #expect(tokens >= 100 && tokens <= 200)
    }

    // MARK: - recent（快速模式截断）

    @Test func 消息数不足时原样返回() {
        let m = [msg(.user, "一"), msg(.assistant, "二")]
        #expect(ChatContext.recent(m, keep: 8).map(\.content) == m.map(\.content))
    }

    @Test func 超出时保留最近N条() {
        let m = (0..<20).map { $0 % 2 == 0 ? msg(.user, "\($0)") : msg(.assistant, "\($0)") }
        let kept = ChatContext.recent(m, keep: 4)
        #expect(kept.count == 4)
        #expect(kept.last?.content == "19")
        #expect(kept.first?.content == "16")
    }

    @Test func 截断后以回复开头时再去掉一条() {
        let m = (0..<20).map { $0 % 2 == 0 ? msg(.user, "\($0)") : msg(.assistant, "\($0)") }
        // suffix(5) = [15(a),16(u),17(a),18(u),19(a)]，开头是回复 → 去掉 15
        let kept = ChatContext.recent(m, keep: 5)
        #expect(kept.count == 4)
        #expect(kept.first?.role == .user)
    }

    // MARK: - fit（正常/深度模式按预算裁剪）

    @Test func 预算充足时一条不丢() {
        let m = [msg(.user, "短"), msg(.assistant, "也短")]
        let fit = ChatContext.fit(m, tokenBudget: 1000)
        #expect(fit.dropped == 0)
        #expect(fit.messages.count == 2)
    }

    @Test func 超预算时从最早开始丢并报出条数() {
        let m = (0..<10).map { msg($0 % 2 == 0 ? .user : .assistant, String(repeating: "长", count: 100)) }
        // 每条约 83+6 ≈ 89 token，10 条 ≈ 890 > 200
        let fit = ChatContext.fit(m, tokenBudget: 200)
        #expect(fit.dropped > 0)
        #expect(fit.messages.count >= 1)
        #expect(fit.messages.first?.role == .user)
        // 保留下来的部分要塞进预算（最后一条单独超预算的情况除外）
        #expect(ChatContext.estimatedTokens(fit.messages) <= max(200, 89 + ChatContext.perMessageOverhead))
    }

    @Test func 单条超预算时至少保留最后一条() {
        let m = [msg(.user, String(repeating: "长", count: 500))]
        let fit = ChatContext.fit(m, tokenBudget: 10)
        #expect(fit.messages.count == 1)
        #expect(fit.dropped == 0)
    }

    @Test func 全是回复时不会裁成空() {
        let m = [msg(.assistant, "一"), msg(.assistant, "二")]
        let fit = ChatContext.fit(m, tokenBudget: 5)
        #expect(!fit.messages.isEmpty)
    }

    // MARK: - 预算计算

    @Test func 预算_上下文减回复预留() {
        #expect(ChatContext.tokenBudget(contextLength: 8192, maxReplyTokens: 2048)
                == 8192 - 2048 - 32)
        // 回复预留大于上下文时不能算出负数
        #expect(ChatContext.tokenBudget(contextLength: 4096, maxReplyTokens: 8000) >= 1)
    }

    @Test func 预算_回复预留不超过上下文一半() {
        // 4096 上下文 + 4096 回复：回复预留被压到 2048，历史预算仍保留一半
        #expect(ChatContext.tokenBudget(contextLength: 4096, maxReplyTokens: 4096)
                == 4096 - 2048 - 32)
    }

    // MARK: - 模式循环与档位

    @Test func 思考模式五态循环() {
        #expect(ThinkMode.fast2.next == .fast4)
        #expect(ThinkMode.fast4.next == .fast8)
        #expect(ThinkMode.fast8.next == .normal)
        #expect(ThinkMode.normal.next == .deep)
        #expect(ThinkMode.deep.next == .fast2)
    }

    @Test func 快速档位映射() {
        #expect(ThinkMode.fast2.fastContextLimit == 2)
        #expect(ThinkMode.fast4.fastContextLimit == 4)
        #expect(ThinkMode.fast8.fastContextLimit == 8)
        #expect(ThinkMode.normal.fastContextLimit == nil)
        #expect(ThinkMode.deep.fastContextLimit == nil)
        #expect(ThinkMode.fast8.isFast)
        #expect(ThinkMode.deep.isDeep)
        #expect(!ThinkMode.normal.isDeep)
    }

    @Test func 旧思考模式设置迁移() {
        // 旧三档 "fast" → fast8；不认识的值 → normal
        #expect(ThinkMode(stored: "fast", legacyDeepThink: false) == .fast8)
        #expect(ThinkMode(stored: "旧值", legacyDeepThink: false) == .normal)
        // 没有 thinkMode 记录时沿用旧 deepThink 布尔
        #expect(ThinkMode(stored: nil, legacyDeepThink: true) == .deep)
        #expect(ThinkMode(stored: "", legacyDeepThink: false) == .normal)
    }

    @Test func 模型来源兼容未知值() {
        #expect(ModelSource(stored: "custom") == .custom)
        #expect(ModelSource(stored: "local") == .local)
        // 空值/损坏值一律回落到本地，避免误发到自定义服务
        #expect(ModelSource(stored: nil) == .local)
        #expect(ModelSource(stored: "cloud") == .local)
    }
}
