import Foundation
import Testing
@testable import OllamaFloat

/// 会话持久化：后台合并写入、读取排序、旧格式迁移
struct ChatHistoryStoreTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func session(_ title: String, minutesAgo: Double = 0) -> ChatSession {
        ChatSession(title: title,
                    createdAt: Date().addingTimeInterval(-minutesAgo * 60),
                    updatedAt: Date().addingTimeInterval(-minutesAgo * 60),
                    messages: [ChatMessage(role: .user, content: title)])
    }

    @Test func 保存后flush可读回() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatHistoryStore(directory: dir)

        store.saveSessions([session("第一条")])
        store.flush()

        let loaded = store.loadSessions()
        #expect(loaded.count == 1)
        #expect(loaded.first?.title == "第一条")
    }

    @Test func 连续保存只落盘最新快照() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatHistoryStore(directory: dir)

        store.saveSessions([session("旧")])
        store.saveSessions([session("新1"), session("新2", minutesAgo: 1)])
        store.flush()

        let loaded = store.loadSessions()
        #expect(loaded.count == 2)
        #expect(Set(loaded.map(\.title)) == ["新1", "新2"])
        // 按更新时间倒序：新1 更晚
        #expect(loaded.first?.title == "新1")
    }

    @Test func 旧单会话格式自动迁移() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatHistoryStore(directory: dir)

        let legacy = [ChatMessage(role: .user, content: "旧消息"),
                      ChatMessage(role: .assistant, content: "旧回复")]
        let legacyURL = dir.appendingPathComponent("chat_history.json")
        #expect(AtomicJSONFile.write(legacy, to: legacyURL, what: "旧聊天记录"))

        let loaded = store.loadSessions()
        #expect(loaded.count == 1)
        #expect(loaded.first?.messages.count == 2)
        store.flush()
        // 迁移完成后应生成新格式文件
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("sessions.json").path))
    }
}
