import Foundation
import Testing
@testable import OllamaFloat

/// 自定义配置持久化：写入/读取、进程内缓存
struct ProviderStoreTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatProviders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func 保存后可读回() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProviderStore(directory: dir)
        let config = ProviderConfig(name: "测试服务",
                                    baseURL: "https://api.example.com",
                                    model: "m1")

        #expect(store.saveAll([config]))
        let loaded = store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == "测试服务")
        #expect(loaded.first?.contextLength == 8192)
    }

    @Test func 读取结果来自进程内缓存() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProviderStore(directory: dir)
        #expect(store.saveAll([ProviderConfig(name: "第一版", baseURL: "https://a.example.com", model: "m")]))
        #expect(store.loadAll().first?.name == "第一版")

        // 绕过 store 直接改盘：缓存应仍然返回已加载的值，避免刷新过程中反复读盘
        let direct = ProviderStore(directory: dir)
        #expect(direct.loadAll().first?.name == "第一版")
        #expect(direct.saveAll([ProviderConfig(name: "第二版", baseURL: "https://b.example.com", model: "m")]))

        #expect(store.loadAll().first?.name == "第一版")
        #expect(direct.loadAll().first?.name == "第二版")
    }
}
