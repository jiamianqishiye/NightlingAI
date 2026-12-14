import Foundation

/// 多会话历史持久化
/// 新格式：~/Library/Application Support/OllamaFloat/sessions.json  -> [ChatSession]
/// 旧格式：~/Library/Application Support/OllamaFloat/chat_history.json -> [ChatMessage]（自动迁移一次）
final class ChatHistoryStore {
    static let shared = ChatHistoryStore()

    private let sessionsURL: URL
    private let legacyURL: URL

    /// directory 仅用于测试注入；正常运行时使用 Application Support/OllamaFloat
    init(directory: URL? = nil) {
        let dir: URL
        if let directory = directory {
            dir = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = base.appendingPathComponent("OllamaFloat", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                NSLog("[OllamaFloat] 创建应用支持目录失败：\(error.localizedDescription)")
            }
        }
        self.sessionsURL = dir.appendingPathComponent("sessions.json")
        self.legacyURL = dir.appendingPathComponent("chat_history.json")
    }

    /// 读取所有会话，按更新时间倒序；首次运行自动迁移旧单会话数据。
    /// 若 sessions.json 损坏，会备份并暂停迁移，避免空数据覆盖旧记录。
    func loadSessions() -> [ChatSession] {
        if FileManager.default.fileExists(atPath: sessionsURL.path) {
            if let sessions = AtomicJSONFile.load([ChatSession].self, from: sessionsURL, what: "聊天记录") {
                return sessions.sorted { $0.updatedAt > $1.updatedAt }
            }
            return [] // 已备份损坏文件，不继续写空数据
        }

        // 迁移旧格式：把扁平消息列表包成一个会话
        if let messages = AtomicJSONFile.load([ChatMessage].self, from: legacyURL, what: "旧聊天记录"),
           !messages.isEmpty {
            let attrs = try? FileManager.default.attributesOfItem(atPath: legacyURL.path)
            let mtime = attrs?[.modificationDate] as? Date ?? Date()
            let session = ChatSession(title: ChatSession.makeTitle(from: messages),
                                      createdAt: mtime,
                                      updatedAt: mtime,
                                      messages: messages)
            let list = [session]
            _ = saveSessions(list)
            return list
        }
        return []
    }

    // 写盘移到串行后台队列：序列化/落盘不再卡主线程；只保留最新一份快照，
    // 连续保存时自动合并，避免每条消息都整份重写。
    private let ioQueue = DispatchQueue(label: "ollamafloat.history.save", qos: .utility)
    private let pendingLock = NSLock()
    private var pendingSnapshot: [ChatSession]?
    private var writeScheduled = false

    /// 保存全部会话（快照入队后立即返回）；失败会发通知（聊天窗状态栏提示）。
    /// 返回值表示是否成功入队，实际落盘结果以通知为准。
    @discardableResult
    func saveSessions(_ sessions: [ChatSession]) -> Bool {
        pendingLock.lock()
        pendingSnapshot = sessions
        let shouldSchedule = !writeScheduled
        if shouldSchedule { writeScheduled = true }
        pendingLock.unlock()
        if shouldSchedule {
            ioQueue.async { [weak self] in self?.drainPendingWrites() }
        }
        return true
    }

    /// 等待已排队的写入完成（退出应用前调用，避免最后一条丢失）
    func flush() {
        ioQueue.sync {}
    }

    private func drainPendingWrites() {
        while true {
            pendingLock.lock()
            guard let snapshot = pendingSnapshot else {
                writeScheduled = false
                pendingLock.unlock()
                return
            }
            pendingSnapshot = nil
            pendingLock.unlock()
            AtomicJSONFile.write(snapshot, to: sessionsURL, what: "聊天记录")
        }
    }

    var historyPath: String { sessionsURL.path }
}
