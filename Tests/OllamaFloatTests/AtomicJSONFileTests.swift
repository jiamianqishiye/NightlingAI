import Foundation
import Testing
@testable import OllamaFloat

/// 本地 JSON 存储的读取安全：损坏文件必须备份，不能用空数据覆盖原文件
struct AtomicJSONFileTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func 损坏文件被备份且返回nil() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sessions.json")
        try Data("{ this is not json".utf8).write(to: url)

        let loaded = AtomicJSONFile.load([ChatSession].self, from: url, what: "聊天记录")

        #expect(loaded == nil)
        // 原文件已移走（备份），不会在后续保存时被空数据覆盖
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.contains(".corrupt-") })
    }

    @Test func 文件不存在返回nil且不产生备份() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("missing.json")

        let loaded = AtomicJSONFile.load([ChatSession].self, from: url, what: "聊天记录")

        #expect(loaded == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.isEmpty)
    }

    @Test func 受限权限写入后文件为0600() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("secrets.json")
        #expect(AtomicJSONFile.write(["k": "v"], to: url, what: "API Key", permissions: 0o600))

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        // 覆盖写入后权限仍然保持
        #expect(AtomicJSONFile.write(["k": "v2"], to: url, what: "API Key", permissions: 0o600))
        let after = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(after[.posixPermissions] as? Int == 0o600)
    }

    @Test func 正常文件可读取() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sessions.json")
        let original = [ChatSession(title: "测试", messages: [
            ChatMessage(role: .user, content: "你好")
        ])]
        #expect(AtomicJSONFile.write(original, to: url, what: "聊天记录"))

        let loaded = AtomicJSONFile.load([ChatSession].self, from: url, what: "聊天记录")
        #expect(loaded?.count == 1)
        #expect(loaded?.first?.messages.first?.content == "你好")
    }
}
