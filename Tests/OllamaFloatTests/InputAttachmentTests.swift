import AppKit
import Foundation
import Testing
@testable import OllamaFloat

/// 附件提取（剪贴板截图 / 拖入文件）与「内置服务屏蔽」规则
struct InputAttachmentTests {

    /// 1x1 PNG，避免在测试进程里构造 NSImage
    private static let pngData = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(rawValue: "ollamafloat-test-\(UUID().uuidString)"))
    }

    private func makeTextFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatDrop-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        return url
    }

    // MARK: - 剪贴板图片（截图）

    @Test func 开启图片能力时提取剪贴板截图() throws {
        let pb = makePasteboard()
        pb.clearContents()
        #expect(pb.setData(Self.pngData, forType: .png))

        let got = AttachmentExtractor.attachments(from: pb, supportsImages: true, supportsFiles: false)
        #expect(got.count == 1)
        #expect(got.first?.kind == .image)
        #expect(got.first?.mimeType == "image/png")
    }

    @Test func 关闭图片能力时屏蔽剪贴板截图() throws {
        let pb = makePasteboard()
        pb.clearContents()
        #expect(pb.setData(Self.pngData, forType: .png))

        let got = AttachmentExtractor.attachments(from: pb, supportsImages: false, supportsFiles: false)
        #expect(got.isEmpty)
    }

    // MARK: - 文件

    @Test func 开启文件能力时提取拖入文件() throws {
        let url = try makeTextFile()
        defer { try? FileManager.default.removeItem(at: url) }

        let pb = makePasteboard()
        pb.clearContents()
        #expect(pb.writeObjects([url as NSPasteboardWriting]))

        let got = AttachmentExtractor.attachments(from: pb, supportsImages: false, supportsFiles: true)
        #expect(got.count == 1)
        #expect(got.first?.kind == .file)
        #expect(got.first?.data == Data("hello".utf8))
    }

    @Test func 关闭文件能力时屏蔽拖入文件() throws {
        let url = try makeTextFile()
        defer { try? FileManager.default.removeItem(at: url) }

        let pb = makePasteboard()
        pb.clearContents()
        #expect(pb.writeObjects([url as NSPasteboardWriting]))

        let got = AttachmentExtractor.attachments(from: pb, supportsImages: false, supportsFiles: false)
        #expect(got.isEmpty)
    }

    // MARK: - 图片文件按扩展名识别

    @Test func 图片文件按扩展名识别为图片() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatDrop-\(UUID().uuidString).png")
        try Self.pngData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let pb = makePasteboard()
        pb.clearContents()
        #expect(pb.writeObjects([url as NSPasteboardWriting]))

        let got = AttachmentExtractor.attachments(from: pb, supportsImages: true, supportsFiles: true)
        #expect(got.count == 1)
        #expect(got.first?.kind == .image)
    }
}
