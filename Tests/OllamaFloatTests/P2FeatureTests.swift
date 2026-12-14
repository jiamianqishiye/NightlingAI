import AppKit
import Foundation
import Testing
@testable import OllamaFloat

/// P2：图片压缩/缩略图、多图粘贴、附件限制提示、会话导出、内置视觉能力解析
struct P2FeatureTests {

    // MARK: - 测试素材

    private func makePNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: width,
                                   pixelsHigh: height,
                                   bitsPerSample: 8,
                                   samplesPerPixel: 4,
                                   hasAlpha: true,
                                   isPlanar: false,
                                   colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0,
                                   bitsPerPixel: 0)!
        // 简单填一块颜色，避免全透明图被编码器当成空数据
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            NSColor.systemPurple.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OllamaFloatP2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestPasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(rawValue: "ollamafloat-p2-\(UUID().uuidString)"))
    }

    // MARK: - 图片处理

    @Test func 小图原样保留不重新编码() throws {
        let png = makePNG(width: 100, height: 60)
        let processed = try #require(AttachmentImageProcessor.process(data: png, mimeType: "image/png"))
        #expect(processed.mimeType == "image/png")
        #expect(processed.data == png)
    }

    @Test func 超大图片按长边压缩到上限() throws {
        let png = makePNG(width: 2400, height: 1200)
        let processed = try #require(AttachmentImageProcessor.process(data: png, mimeType: "image/png"))
        let image = try #require(NSImage(data: processed.data))
        let size = AttachmentImageProcessor.pixelSize(of: image)
        #expect(max(size.width, size.height) <= AttachmentLimits.maxImagePixel + 1)
        #expect(processed.data.count <= AttachmentLimits.maxEncodedImageBytes)
    }

    @Test func 缩略图按上限缩小且不放大() throws {
        let large = makePNG(width: 1000, height: 500)
        let thumb = try #require(AttachmentImageProcessor.thumbnail(data: large, maxPixel: 480))
        let thumbImage = try #require(NSImage(data: thumb))
        let thumbSize = AttachmentImageProcessor.pixelSize(of: thumbImage)
        #expect(max(thumbSize.width, thumbSize.height) <= 480)

        let small = makePNG(width: 100, height: 50)
        let untouched = try #require(AttachmentImageProcessor.thumbnail(data: small, maxPixel: 480))
        #expect(untouched == small)
    }

    // MARK: - 多图粘贴 / 能力屏蔽

    @Test func 剪贴板多张图片全部提取() throws {
        let pb = makeTestPasteboard()
        pb.clearContents()
        let png = makePNG(width: 40, height: 40)
        let first = NSPasteboardItem()
        first.setData(png, forType: .png)
        let second = NSPasteboardItem()
        second.setData(png, forType: .png)
        #expect(pb.writeObjects([first, second]))

        let result = AttachmentExtractor.extract(from: pb, supportsImages: true, supportsFiles: false)
        #expect(result.attachments.count == 2)
        #expect(result.attachments.allSatisfy { $0.kind == .image })
    }

    @Test func 未开启图片能力时给出提示且不采纳() throws {
        let pb = makeTestPasteboard()
        pb.clearContents()
        #expect(pb.setData(makePNG(width: 20, height: 20), forType: .png))

        let result = AttachmentExtractor.extract(from: pb, supportsImages: false, supportsFiles: false)
        #expect(result.attachments.isEmpty)
        #expect(!result.notices.isEmpty)
    }

    // MARK: - 缩略图缓存与孤儿清理

    @Test func 缩略图缓存随原附件一起清理() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentStore(directory: dir)

        let png = makePNG(width: 600, height: 300)
        let name = try #require(store.save(data: png, fileExtension: "png"))
        #expect(store.thumbnail(for: name, maxPixel: 240) != nil)
        #expect(store.thumbnailNames.count == 1)

        // 原文件仍被引用：缩略图保留
        store.removeOrphans(keeping: [name])
        #expect(store.thumbnailNames.count == 1)
        #expect(store.storedNames.contains(name))

        // 原文件不再被引用：原图与缩略图都清掉
        store.removeOrphans(keeping: [])
        #expect(store.thumbnailNames.isEmpty)
        #expect(store.storedNames.isEmpty)
    }

    // MARK: - 会话导出

    @Test func 导出计划包含正文与附件链接() throws {
        let attachment = ChatAttachment(kind: .image, fileName: "shot.png",
                                        mimeType: "image/png", storedName: "ABC.png")
        let file = ChatAttachment(kind: .file, fileName: "笔记.txt",
                                  mimeType: "text/plain", storedName: "DEF.txt")
        let session = ChatSession(title: "测试/会话",
                                  messages: [
                                    ChatMessage(role: .user, content: "看一下",
                                                attachments: [attachment, file]),
                                    ChatMessage(role: .assistant, content: "好的")
                                  ])
        let plan = SessionExporter.plan(for: session, includeAttachments: true)
        #expect(plan.markdown.contains("## 用户"))
        #expect(plan.markdown.contains("## 助手"))
        #expect(plan.markdown.contains("attachments/001-shot.png"))
        #expect(plan.markdown.contains("attachments/002-笔记.txt"))
        #expect(plan.files.count == 2)
        #expect(plan.files.first?.storedName == "ABC.png")
    }

    @Test func 仅Markdown时注明附件未包含() throws {
        let attachment = ChatAttachment(kind: .image, fileName: "shot.png",
                                        mimeType: "image/png", storedName: "ABC.png")
        let session = ChatSession(title: "s", messages: [
            ChatMessage(role: .user, content: "x", attachments: [attachment])
        ])
        let plan = SessionExporter.plan(for: session, includeAttachments: false)
        #expect(plan.files.isEmpty)
        #expect(plan.markdown.contains("未包含"))
        #expect(!plan.markdown.contains("attachments/"))
    }

    @Test func 导出文件名去掉非法字符() {
        #expect(SessionExporter.sanitizeFileName("a/b:c?d") == "a-b-c-d")
        #expect(SessionExporter.sanitizeFileName("   ") == "会话")
        #expect(SessionExporter.sanitizeFileName("正常标题") == "正常标题")
    }

    @Test func 导出zip包含Markdown与附件() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AttachmentStore(directory: dir)

        let png = makePNG(width: 30, height: 30)
        let stored = try #require(store.save(data: png, fileExtension: "png"))
        let attachment = ChatAttachment(kind: .image, fileName: "shot.png",
                                        mimeType: "image/png", storedName: stored)
        let session = ChatSession(title: "导出测试", messages: [
            ChatMessage(role: .user, content: "看图", attachments: [attachment])
        ])
        let zipURL = dir.appendingPathComponent("export.zip")
        try SessionExporter.write(session: session, includeAttachments: true,
                                  to: zipURL, store: store)

        let data = try Data(contentsOf: zipURL)
        #expect(data.count > 0)
        // zip 魔数 PK\x03\x04
        #expect(Array(data.prefix(4)) == [0x50, 0x4B, 0x03, 0x04])
    }

    @Test func 导出Markdown落盘可读() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ChatSession(title: "md", messages: [
            ChatMessage(role: .user, content: "你好"),
            ChatMessage(role: .assistant, content: "你好呀")
        ])
        let url = dir.appendingPathComponent("out.md")
        try SessionExporter.write(session: session, includeAttachments: false,
                                  to: url, store: AttachmentStore(directory: dir))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("# md"))
        #expect(text.contains("你好呀"))
    }

    // MARK: - 内置 Ollama capabilities

    @Test func 自定义服务按两个开关独立开启() {
        let both = AttachmentCapabilities.resolve(isCustom: true, configImages: true,
                                                  configFiles: false, builtinVision: false)
        #expect(both.images)
        #expect(!both.files)

        let filesOnly = AttachmentCapabilities.resolve(isCustom: true, configImages: false,
                                                       configFiles: true, builtinVision: false)
        #expect(!filesOnly.images)
        #expect(filesOnly.files)
    }

    @Test func 内置Ollama只有视觉模型开图片且文件恒关() {
        let vision = AttachmentCapabilities.resolve(isCustom: false, configImages: true,
                                                    configFiles: true, builtinVision: true)
        #expect(vision.images)
        #expect(!vision.files)

        let plain = AttachmentCapabilities.resolve(isCustom: false, configImages: true,
                                                   configFiles: true, builtinVision: false)
        #expect(!plain.images)
        #expect(!plain.files)
    }

    @Test func 解析show接口的视觉能力() throws {
        let json = #"{"capabilities":["completion","vision"]}"#
        let caps = try #require(OllamaService.parseCapabilities(Data(json.utf8)))
        #expect(caps.contains("vision"))
        #expect(caps.contains("completion"))
        #expect(!caps.contains("thinking"))
    }

    @Test func 旧版没有capabilities字段时返回nil() {
        let json = #"{"details":{"family":"llama"}}"#
        #expect(OllamaService.parseCapabilities(Data(json.utf8)) == nil)
    }
}
