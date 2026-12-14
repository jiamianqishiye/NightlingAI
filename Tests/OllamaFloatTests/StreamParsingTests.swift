import Foundation
import Testing
@testable import OllamaFloat

/// 流式协议解析：OpenAI SSE、Ollama NDJSON、地址规范化
struct StreamParsingTests {

    // MARK: - OpenAI 兼容 SSE

    @Test func SSE正文与推理分开解析() throws {
        let service = OpenAICompatibleService()
        var events: [(String, StreamChunkKind)] = []
        try service.handleSSELine(#"data: {"choices":[{"delta":{"content":"你好"}}]}"#) {
            events.append(($0, $1))
        }
        try service.handleSSELine(#"data: {"choices":[{"delta":{"reasoning_content":"先想一下"}}]}"#) {
            events.append(($0, $1))
        }
        #expect(events.map { $0.0 } == ["你好", "先想一下"])
        #expect(events.map { $0.1 } == [.content, .thinking])
    }

    @Test func SSE忽略空行注释与DONE() throws {
        let service = OpenAICompatibleService()
        var count = 0
        for line in ["", ": ping", "data: [DONE]", "event: message", "   "] {
            try service.handleSSELine(line) { _, _ in count += 1 }
        }
        #expect(count == 0)
    }

    @Test func SSE非法JSON被忽略() throws {
        let service = OpenAICompatibleService()
        var count = 0
        try service.handleSSELine("data: {不是合法 json}") { _, _ in count += 1 }
        #expect(count == 0)
    }

    @Test func SSE服务端错误抛出() {
        let service = OpenAICompatibleService()
        #expect(throws: ModelServiceError.serverError("余额不足")) {
            try service.handleSSELine(#"data: {"error":{"message":"余额不足"}}"#) { _, _ in }
        }
    }

    @Test func 兼容地址自动补v1且不重复() {
        let service = OpenAICompatibleService()
        #expect(service.v1Root("https://api.deepseek.com") == "https://api.deepseek.com/v1")
        #expect(service.v1Root("https://api.deepseek.com/") == "https://api.deepseek.com/v1")
        #expect(service.v1Root("https://api.deepseek.com/v1") == "https://api.deepseek.com/v1")
        #expect(service.v1Root("https://example.com/api/v2/") == "https://example.com/api/v2")
        #expect(service.v1Root("  http://localhost:8080  ") == "http://localhost:8080/v1")
    }

    // MARK: - Ollama NDJSON

    @Test func NDJSON解析思考与正文分行回调() throws {
        let service = OllamaService()
        var events: [(String, StreamChunkKind)] = []
        let content = #"{"message":{"role":"assistant","content":"正文","thinking":"推理"},"done":false}"#
        try service.handleLine(Data(content.utf8)) { events.append(($0, $1)) }
        // thinking 先回调，正文随后
        #expect(events.map { $0.0 } == ["推理", "正文"])
        #expect(events.map { $0.1 } == [.thinking, .content])
    }

    @Test func NDJSON结束包与空内容不回调() throws {
        let service = OllamaService()
        var count = 0
        for line in [#"{"done":true}"#, #"{"message":{"role":"assistant","content":""}}"#, ""] {
            try service.handleLine(Data(line.utf8)) { _, _ in count += 1 }
        }
        #expect(count == 0)
    }

    @Test func NDJSON非法行被忽略() throws {
        let service = OllamaService()
        var count = 0
        try service.handleLine(Data("不是 json".utf8)) { _, _ in count += 1 }
        #expect(count == 0)
    }

    @Test func NDJSON错误行抛出() {
        let service = OllamaService()
        #expect(throws: ModelServiceError.serverError("模型未加载")) {
            try service.handleLine(Data(#"{"error":"模型未加载"}"#.utf8)) { _, _ in }
        }
    }
}
