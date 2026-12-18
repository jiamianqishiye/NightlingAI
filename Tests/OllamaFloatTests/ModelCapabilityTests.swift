import Foundation
import Testing
@testable import OllamaFloat

/// 所有模型的能力探测：Ollama capabilities 映射、HTTP 结论分类、与用户开关的合并
struct ModelCapabilityTests {

    @Test func Ollama能力映射() {
        let both = ModelCapabilityProbe.report(fromOllamaCapabilities: ["completion", "vision"])
        #expect(both.images == .supported)
        #expect(both.files == .supported)

        let textOnly = ModelCapabilityProbe.report(fromOllamaCapabilities: ["completion", "thinking"])
        #expect(textOnly.images == .unsupported)
        #expect(textOnly.files == .supported)

        let embedding = ModelCapabilityProbe.report(fromOllamaCapabilities: ["embedding"])
        #expect(embedding.images == .unsupported)
        #expect(embedding.files == .unsupported)

        #expect(ModelCapabilityProbe.report(fromOllamaCapabilities: nil) == .unknown)
    }

    @Test func 探测结果与用户开关合并() {
        // 探测明确不支持：即使保存过 true 也关闭
        let denied = ModelCapabilityReport(images: .unsupported, files: .unsupported)
        let off = ModelCapabilityReport.effective(savedImages: true, savedFiles: true,
                                                  report: denied)
        #expect(!off.images)
        #expect(!off.files)

        // 探测支持：仍尊重用户开关（用户可以不启用）
        let allowed = ModelCapabilityReport(images: .supported, files: .supported)
        let userOff = ModelCapabilityReport.effective(savedImages: false, savedFiles: true,
                                                      report: allowed)
        #expect(!userOff.images)
        #expect(userOff.files)

        // 不确定 / 还没探测：保留旧行为
        let unknown = ModelCapabilityReport.unknown
        let fallback = ModelCapabilityReport.effective(savedImages: true, savedFiles: false,
                                                       report: unknown)
        #expect(fallback.images)
        #expect(!fallback.files)
        let nilReport = ModelCapabilityReport.effective(savedImages: true, savedFiles: true,
                                                        report: nil)
        #expect(nilReport.images)
        #expect(nilReport.files)
    }

    @Test func HTTP结论分类() throws {
        let ok = Data(#"{"choices":[{"message":{"content":"hi"}}]}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 200, body: ok, isImage: false) == .supported)
        #expect(ModelCapabilityProbe.classifyProbe(status: 200, body: ok, isImage: true) == .supported)

        // 密钥 / 网络问题不确定，不能据此关闭用户能力
        #expect(ModelCapabilityProbe.classifyProbe(status: 401, body: Data(), isImage: true) == .unknown)
        #expect(ModelCapabilityProbe.classifyProbe(status: 429, body: Data(), isImage: true) == .unknown)
        #expect(ModelCapabilityProbe.classifyProbe(status: 500, body: Data(), isImage: true) == .unknown)
        #expect(ModelCapabilityProbe.classifyProbe(status: nil, body: Data(), isImage: true) == .unknown)

        let auth = Data(#"{"error":{"message":"invalid api key"}}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: auth, isImage: true) == .unknown)
        let missing = Data(#"{"error":{"message":"model not found"}}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: missing, isImage: false) == .unknown)

        // 明确拒绝图片 → 不支持
        let noImage = Data(#"{"error":{"message":"image_url is only supported by vision models"}}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: noImage, isImage: true) == .unsupported)
        // 泛化的图片 400 不下结论
        let vague = Data(#"{"error":{"message":"invalid request"}}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: vague, isImage: true) == .unknown)
        // 图片载荷损坏是客户端问题，不能据此判定模型不支持视觉
        let brokenImage = Data(#"{"error":{"message":"You have uploaded an invalid image. The image data is corrupted or truncated and could not be decoded."}}"#.utf8)
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: brokenImage, isImage: true) == .unknown)
        // 文本探测的普通 400 → 不支持对话
        #expect(ModelCapabilityProbe.classifyProbe(status: 400, body: vague, isImage: false) == .unsupported)
    }

    @Test func 图片挑战必须读出代码() throws {
        let openAI = Data(#"{"choices":[{"message":{"content":"k7Q"}}]}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: openAI) == .supported)

        let sentence = Data(#"{"choices":[{"message":{"content":"The code is K-7-Q."}}]}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: sentence) == .supported)

        let ollama = Data(#"{"message":{"content":"K7Q"}}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: ollama) == .supported)

        // 文本模型接受图片却看不到：reasoning 明确说不支持
        let blind = Data(#"{"choices":[{"message":{"content":"","reasoning_content":"image unsupported. We cannot see image."}}]}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: blind) == .unsupported)

        // 明确说看不到、只是猜中代码：仍不能判定支持视觉
        let guess = Data(#"{"choices":[{"message":{"content":"","reasoning_content":"I cannot see the image; if forced I would guess K7Q."}}]}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: guess) == .unsupported)

        // 有回复但没读出代码：不确定，不能据此放行
        let vague = Data(#"{"choices":[{"message":{"content":"I see a picture."}}]}"#.utf8)
        #expect(ModelCapabilityProbe.verifyImageResponse(body: vague) == .unknown)

        #expect(ModelCapabilityProbe.verifyImageResponse(body: Data()) == .unknown)
    }

    @Test func 解析错误信息() throws {
        let openAI = Data(#"{"error":{"message":"bad image"}}"#.utf8)
        #expect(ModelCapabilityProbe.errorMessage(in: openAI) == "bad image")
        let ollama = Data(#"{"error":"model does not support images"}"#.utf8)
        #expect(ModelCapabilityProbe.errorMessage(in: ollama) == "model does not support images")
        let detail = Data(#"{"detail":"not found"}"#.utf8)
        #expect(ModelCapabilityProbe.errorMessage(in: detail) == "not found")
        #expect(ModelCapabilityProbe.errorMessage(in: Data()) == nil)
    }

    @Test func 参数错误可重试() {
        #expect(ModelCapabilityProbe.isParameterError("Unsupported parameter: max_tokens"))
        #expect(ModelCapabilityProbe.isParameterError("max_completion_tokens is required"))
        #expect(!ModelCapabilityProbe.isParameterError("model not found"))
    }

    @Test func 缓存键规范化() {
        let a = ModelCapabilityProbe.cacheKey(protocolType: .openAICompatible,
                                              baseURL: "https://api.example.com/v1/",
                                              model: " model ")
        let b = ModelCapabilityProbe.cacheKey(protocolType: .openAICompatible,
                                              baseURL: "https://api.example.com/v1",
                                              model: "model")
        #expect(a == b)
        let local = ModelCapabilityProbe.cacheKey(protocolType: .ollama,
                                                  baseURL: "http://127.0.0.1:11434",
                                                  model: "qwen3:4b")
        #expect(local.hasPrefix("ollama|http://127.0.0.1:11434|"))
    }

    @Test func 探测图片是完整PNG() throws {
        let data = try #require(Data(base64Encoded: ModelCapabilityProbe.probeImageBase64))
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        #expect(Array(data.prefix(8)) == pngMagic)

        // 逐块遍历，确保没有截断（旧探测图少了 IDAT 尾部与 IEND，
        // 但只检查 magic / 体积的测试发现不了，最终被服务端判为损坏图片）
        var cursor = 8
        var chunks: [(type: String, length: Int)] = []
        while cursor + 12 <= data.count {
            let length = data[cursor..<(cursor + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard cursor + 12 + length <= data.count else { break }
            let type = String(data: Data(data[(cursor + 4)..<(cursor + 8)]),
                              encoding: .ascii) ?? "?"
            chunks.append((type, length))
            cursor += 12 + length
        }
        #expect(cursor == data.count)
        #expect(chunks.map(\.type) == ["IHDR", "IDAT", "IEND"])
        #expect(chunks.last?.length == 0)
        #expect(data.count < 700)

        // IHDR：256×128，8 位 RGB
        if let ihdr = chunks.first, ihdr.type == "IHDR", ihdr.length == 13 {
            let width = data[16..<20].reduce(0) { ($0 << 8) | Int($1) }
            let height = data[20..<24].reduce(0) { ($0 << 8) | Int($1) }
            #expect(width == 256)
            #expect(height == 128)
            #expect(data[24] == 8)
            #expect(data[25] == 2)
        } else {
            Issue.record("缺少 IHDR")
        }
    }
}
