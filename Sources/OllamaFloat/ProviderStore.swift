import Foundation

/// 自定义模型配置的本地持久化：~/Library/Application Support/OllamaFloat/providers.json
/// 只存配置元数据，API Key 在同目录 secrets.json（仅当前用户可读写）
final class ProviderStore {
    static let shared = ProviderStore()

    private let fileURL: URL
    private enum Key {
        static let configs = "ollamafloat.providers"
        static let activeID = "ollamafloat.activeProviderID"
    }
    private let defaults = UserDefaults.standard
    /// 进程内缓存：一次刷新会多次调用 activeConfig()/loadAll()，避免重复读盘
    private var cache: [ProviderConfig]?
    private let lock = NSLock()

    /// directory 仅用于测试注入；正常运行时使用 Application Support/OllamaFloat
    init(directory: URL? = nil) {
        if let directory = directory {
            self.fileURL = directory.appendingPathComponent("providers.json")
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = base.appendingPathComponent("OllamaFloat", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                NSLog("[OllamaFloat] 创建应用支持目录失败：\(error.localizedDescription)")
            }
            self.fileURL = dir.appendingPathComponent("providers.json")
        }
    }

    /// 读取全部配置；文件不存在返回空数组；损坏时备份并通知（不覆盖原文件）
    func loadAll() -> [ProviderConfig] {
        lock.lock(); defer { lock.unlock() }
        if let cache = cache { return cache }
        let list = AtomicJSONFile.load([ProviderConfig].self, from: fileURL, what: "模型配置") ?? []
        cache = list
        return list
    }

    /// 写入全部配置；失败会发通知（聊天窗状态栏提示）并返回 false
    @discardableResult
    func saveAll(_ configs: [ProviderConfig]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ok = AtomicJSONFile.write(configs, to: fileURL, what: "模型配置")
        if ok { cache = configs }
        return ok
    }

    /// 当前启用的配置 ID；nil 表示使用内置 Ollama（兼容旧行为）
    var activeID: UUID? {
        get {
            guard let raw = defaults.string(forKey: Key.activeID), !raw.isEmpty else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            if let id = newValue {
                defaults.set(id.uuidString, forKey: Key.activeID)
            } else {
                defaults.removeObject(forKey: Key.activeID)
            }
        }
    }

    /// 当前配置（nil = 内置 Ollama）
    func activeConfig() -> ProviderConfig? {
        guard let id = activeID else { return nil }
        return loadAll().first { $0.id == id && $0.enabled }
    }

    /// 旧配置兼容：兼容早期用 UserDefaults 存 baseURL/model 的版本
    var legacyBaseURL: String { Settings.shared.baseURL }
    var legacyModel: String { Settings.shared.model }

    var configPath: String { fileURL.path }
}
