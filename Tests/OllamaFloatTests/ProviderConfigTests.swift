import Foundation
import Testing
@testable import OllamaFloat

/// ProviderConfig 的向后兼容与校验行为
struct ProviderConfigTests {

    /// 旧版 providers.json 没有 contextLength：必须能解码，并回填默认 8192
    @Test func 旧配置缺省上下文长度仍可解码() throws {
        let id = UUID()
        let json = """
        [{
          "id": "\(id.uuidString)",
          "name": "旧配置",
          "protocolType": "openAICompatible",
          "baseURL": "https://api.example.com/v1",
          "model": "gpt-4o-mini",
          "temperature": 0.5,
          "topP": 0.9,
          "maxTokens": 1024,
          "timeout": 30,
          "enabled": true
        }]
        """
        let configs = try JSONDecoder().decode([ProviderConfig].self, from: Data(json.utf8))
        #expect(configs.count == 1)
        #expect(configs[0].contextLength == 8192)
        #expect(configs[0].maxTokens == 1024)
        #expect(configs[0].enabled)
    }

    /// 新的 contextLength 能正常往返编码/解码
    @Test func 上下文长度可往返编码() throws {
        let original = ProviderConfig(name: "测试", baseURL: "https://api.example.com",
                                      model: "m", contextLength: 32768)
        let data = try JSONEncoder().encode([original])
        let decoded = try JSONDecoder().decode([ProviderConfig].self, from: data)
        #expect(decoded[0].contextLength == 32768)
    }

    /// 旧版 providers.json 没有图片/文件能力字段：必须能解码，并回填关闭（显式开启才提供附件入口）
    @Test func 旧配置缺省附件能力关闭() throws {
        let id = UUID()
        let json = """
        [{
          "id": "\(id.uuidString)",
          "name": "旧配置",
          "protocolType": "openAICompatible",
          "baseURL": "https://api.example.com/v1",
          "model": "gpt-4o-mini",
          "temperature": 0.5,
          "topP": 0.9,
          "maxTokens": 1024,
          "contextLength": 8192,
          "timeout": 30,
          "enabled": true
        }]
        """
        let configs = try JSONDecoder().decode([ProviderConfig].self, from: Data(json.utf8))
        #expect(configs.count == 1)
        #expect(!configs[0].supportsImages)
        #expect(!configs[0].supportsFiles)
    }

    /// 早期的合并开关「图片/文件附件」迁移为图片能力，不自动打开文件能力
    @Test func 旧合并附件开关迁移为图片能力() throws {
        let id = UUID()
        let json = """
        [{
          "id": "\(id.uuidString)",
          "name": "旧配置",
          "protocolType": "openAICompatible",
          "baseURL": "https://api.example.com/v1",
          "model": "m",
          "temperature": 0.7,
          "topP": 1.0,
          "maxTokens": 2048,
          "contextLength": 8192,
          "timeout": 60,
          "enabled": true,
          "supportsAttachments": true
        }]
        """
        let configs = try JSONDecoder().decode([ProviderConfig].self, from: Data(json.utf8))
        #expect(configs[0].supportsImages)
        #expect(!configs[0].supportsFiles)
    }

    /// 图片 / 文件能力独立往返编码：只支持图片的配置不会带上文件
    @Test func 附件能力可独立往返编码() throws {
        let original = ProviderConfig(name: "多模态", baseURL: "https://api.example.com",
                                      model: "m", supportsImages: true, supportsFiles: false)
        let data = try JSONEncoder().encode([original])
        let decoded = try JSONDecoder().decode([ProviderConfig].self, from: data)
        #expect(decoded[0].supportsImages)
        #expect(!decoded[0].supportsFiles)

        let both = ProviderConfig(name: "全支持", baseURL: "https://api.example.com",
                                  model: "m", supportsImages: true, supportsFiles: true)
        let roundtripped = try JSONDecoder().decode(
            [ProviderConfig].self, from: JSONEncoder().encode([both]))
        #expect(roundtripped[0].supportsImages)
        #expect(roundtripped[0].supportsFiles)
    }

    /// 上下文长度越界时拒绝保存，避免预算被算成异常值
    @Test func 上下文长度越界被拒绝() {
        func make(_ length: Int) -> ProviderConfig {
            ProviderConfig(name: "测试", baseURL: "https://api.example.com",
                           model: "m", contextLength: length)
        }
        #expect(throws: ConfigValidationError.self) { try ConfigValidator.validate(make(1023)) }
        #expect(throws: ConfigValidationError.self) { try ConfigValidator.validate(make(1_000_001)) }
        #expect(throws: Never.self) { try ConfigValidator.validate(make(1024)) }
    }
}
