import Foundation
import Testing
@testable import OllamaFloat

/// 流式 chunk 合并缓冲：合并、清空、按请求代号过滤
struct StreamChunkBufferTests {

    @Test func 首次追加安排刷新后续合并() {
        let buffer = StreamChunkBuffer()
        #expect(buffer.append("你", kind: .content, generation: 1))
        // 已有待执行的刷新：不再重复安排
        #expect(!buffer.append("好", kind: .content, generation: 1))
        #expect(buffer.drain().map { $0.text } == ["你", "好"])
    }

    @Test func 清空后可重新安排刷新() {
        let buffer = StreamChunkBuffer()
        #expect(buffer.append("a", kind: .content, generation: 1))
        _ = buffer.drain()
        #expect(buffer.append("b", kind: .content, generation: 1))
        #expect(buffer.drain().map { $0.text } == ["b"])
    }

    @Test func 旧请求代号的内容被丢弃() {
        let buffer = StreamChunkBuffer()
        buffer.append("旧", kind: .content, generation: 1)
        buffer.append("思考", kind: .thinking, generation: 2)
        buffer.append("新", kind: .content, generation: 2)

        let entries = buffer.drain()
        let valid = StreamChunkBuffer.valid(entries, generation: 2)
        #expect(valid.map { $0.text } == ["思考", "新"])
    }

    @Test func 载荷类型与内容顺序保持() {
        let entries = [
            StreamChunkBuffer.Entry(generation: 1, text: "想", kind: .thinking),
            StreamChunkBuffer.Entry(generation: 1, text: "答", kind: .content)
        ]
        #expect(StreamChunkBuffer.payload(entries) == [["想", "thinking"], ["答", "content"]])
        #expect(StreamChunkBuffer.hasContent(entries))
        #expect(!StreamChunkBuffer.hasContent([entries[0]]))
    }
}
