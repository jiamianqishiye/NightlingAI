import Foundation

/// 认证信息专用存储：API Key 存本地文件
/// （~/Library/Application Support/OllamaFloat/secrets.json，权限收紧 0600）。
/// 不使用 Keychain——本应用为无签名的本地编译产物，每次重新编译后
/// 读取 Keychain 都会触发系统"要使用存储在钥匙串中的机密信息"弹窗。
/// 类名保留 KeychainStore 是为了不改调用点。
final class KeychainStore {
    static let shared = KeychainStore()

    private let fileURL: URL
    private var cache: [String: String]
    /// 密钥缓存会被主线程（配置页）与后台流式请求同时读取，统一加锁避免字典并发读写
    private let lock = NSLock()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("OllamaFloat", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            NSLog("[OllamaFloat] 创建应用支持目录失败：\(error.localizedDescription)")
        }
        self.fileURL = dir.appendingPathComponent("secrets.json")
        if let map = AtomicJSONFile.load([String: String].self, from: fileURL, what: "API Key") {
            cache = map
        } else {
            // 文件不存在时是正常首次运行；损坏文件已在 load() 中备份并通知
            cache = [:]
        }
    }

    /// 写盘；失败会发通知（聊天窗状态栏提示）并返回 false
    @discardableResult
    private func persist() -> Bool {
        AtomicJSONFile.write(cache, to: fileURL, what: "API Key", permissions: 0o600)
    }

    /// 写入或更新密钥；写盘失败时抛错，避免 UI 误报“已保存”
    func set(_ value: String, for account: String) throws {
        lock.lock(); defer { lock.unlock() }
        let old = cache[account]
        cache[account] = value
        if !persist() {
            if let old = old { cache[account] = old } else { cache.removeValue(forKey: account) }
            throw ModelServiceError.custom("API Key 保存失败，请检查磁盘空间和权限")
        }
    }

    /// 读取密钥；不存在返回 nil
    func get(for account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return cache[account]
    }

    /// 删除密钥；写盘失败时抛错，避免残留敏感信息
    func delete(for account: String) throws {
        lock.lock(); defer { lock.unlock() }
        let old = cache[account]
        cache.removeValue(forKey: account)
        if !persist() {
            if let old = old { cache[account] = old }
            throw ModelServiceError.custom("API Key 删除失败，请检查磁盘空间和权限")
        }
    }
}
