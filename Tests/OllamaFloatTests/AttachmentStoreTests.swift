import Foundation
import Testing
@testable import OllamaFloat

/// 附件存储与消息附件字段的兼容性/编码
struct AttachmentStoreTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatAttach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - AttachmentStore

    @Test func 保存后可按存储名读回() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentStore(directory: dir)

        let data = Data("hello-image".utf8)
        let name = try #require(store.save(data: data, fileExtension: "png"))
        #expect(name.hasSuffix(".png"))
        #expect(store.load(name) == data)
    }

    @Test func 删除后读不到() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentStore(directory: dir)

        let name = try #require(store.save(data: Data([1, 2, 3]), fileExtension: "jpg"))
        store.delete(name)
        #expect(store.load(name) == nil)
    }

    @Test func 孤儿清理只保留被引用的文件() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentStore(directory: dir)

        let keep = try #require(store.save(data: Data("keep".utf8), fileExtension: "txt"))
        let drop = try #require(store.save(data: Data("drop".utf8), fileExtension: "txt"))
        store.removeOrphans(keeping: [keep])

        #expect(store.load(keep) != nil)
        #expect(store.load(drop) == nil)
    }

    // MARK: - ChatMessage 兼容与编码

    @Test func 旧消息没有附件字段时按空数组解码() throws {
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111","role":"user","content":"旧消息"}]
        """
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(json.utf8))
        #expect(messages.count == 1)
        #expect(messages.first?.attachments.isEmpty == true)
    }

    @Test func 附件随消息往返编码() throws {
        let attachment = ChatAttachment(kind: .image,
                                        fileName: "shot.png",
                                        mimeType: "image/png",
                                        storedName: "abc.png")
        let message = ChatMessage(role: .user, content: "看图", attachments: [attachment])
        // 临时负载不应被持久化
        var withPayload = message
        withPayload.imagePayloads = [ChatImagePayload(data: Data([0xFF]), mimeType: "image/png")]

        let data = try JSONEncoder().encode([withPayload])
        let raw = String(data: data, encoding: .utf8) ?? ""
        #expect(raw.contains("\"attachments\""))
        #expect(!raw.contains("imagePayloads"))

        let decoded = try JSONDecoder().decode([ChatMessage].self, from: data)
        #expect(decoded.first?.attachments == [attachment])
        #expect(decoded.first?.imagePayloads.isEmpty == true)
    }

    @Test func 消息相等性忽略临时图片负载() {
        let a = ChatMessage(role: .user, content: "x")
        var b = a
        b.imagePayloads = [ChatImagePayload(data: Data([1]), mimeType: "image/png")]
        #expect(a == b)
    }

    // MARK: - 上下文估算计入图片

    @Test func 图片附件增加token估算() {
        let plain = ChatMessage(role: .user, content: "hi")
        let withImage = ChatMessage(role: .user, content: "hi",
                                    attachments: [ChatAttachment(kind: .image, fileName: "a.png",
                                                                mimeType: "image/png", storedName: "a.png")])
        #expect(ChatContext.estimatedTokens([withImage]) - ChatContext.estimatedTokens([plain])
                == ChatContext.perImageTokens)
    }
}
