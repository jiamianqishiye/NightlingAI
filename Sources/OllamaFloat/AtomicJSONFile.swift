import Foundation

extension Notification.Name {
    /// 任一本地存储（聊天历史 / 模型配置 / 密钥）写盘失败时发出。
    /// userInfo: "what"（什么数据，如"聊天记录"）、"error"（失败原因）
    static let ollamaFloatSaveFailed = Notification.Name("ollamafloat.saveFailed")
}

/// 本地 JSON 文件的原子写入/读取辅助。
/// 之前三处存储都是 `try?` 静默失败：磁盘满或权限出问题时，用户完全不知道没存上
enum AtomicJSONFile {
    /// 把可编码对象写成 JSON 文件（先写临时文件再替换，避免写一半断电留下坏文件）。
    /// 成功返回 true；失败时发出 ollamaFloatSaveFailed 通知并返回 false
    @discardableResult
    static func write<T: Encodable>(_ value: T,
                                    to url: URL,
                                    what: String,
                                    permissions: Int? = nil) -> Bool {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            NSLog("[OllamaFloat] \(what)编码失败：\(error.localizedDescription)")
            post(what: what, error: error.localizedDescription)
            return false
        }
        do {
            if let permissions = permissions {
                // 先写临时文件并收紧权限，再原子替换：避免 secrets.json 出现"先可读、后 chmod"的窗口
                let tmp = url.deletingLastPathComponent()
                    .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try data.write(to: tmp, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: permissions],
                                                      ofItemAtPath: tmp.path)
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: url)
                }
            } else {
                try data.write(to: url, options: .atomic)
            }
            return true
        } catch {
            NSLog("[OllamaFloat] \(what)写入失败（\(url.path)）：\(error.localizedDescription)")
            post(what: what, error: error.localizedDescription)
            return false
        }
    }

    /// 读取 JSON 文件：不存在返回 nil；损坏/不可读时备份原文件并通知，返回 nil（避免后续空数据覆盖原文件）。
    static func load<T: Decodable>(_ type: T.Type, from url: URL, what: String) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            backupCorruptedFile(url: url, what: what)
            NSLog("[OllamaFloat] \(what)读取失败（\(url.path)）：\(error.localizedDescription)")
            post(what: what, error: "已备份损坏文件：\(error.localizedDescription)")
            return nil
        }
    }

    /// 备份损坏文件，避免被后续保存直接覆盖。
    private static func backupCorruptedFile(url: URL, what: String) {
        let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
        } catch {
            NSLog("[OllamaFloat] \(what)损坏文件备份失败：\(error.localizedDescription)")
        }
    }

    private static func post(what: String, error: String) {
        NotificationCenter.default.post(
            name: .ollamaFloatSaveFailed, object: nil,
            userInfo: ["what": what, "error": error]
        )
    }
}
