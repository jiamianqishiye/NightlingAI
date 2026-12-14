import AppKit
import Foundation

/// 附件限制：数量、单个文件体积、图片原始体积与压缩后的目标尺寸。
/// 集中放在一处，输入提取与选择面板共用同一套规则。
enum AttachmentLimits {
    /// 一次消息最多携带的附件数量
    static let maxCount = 6
    /// 非图片文件最大体积（10 MB）
    static let maxFileBytes = 10 * 1024 * 1024
    /// 图片原始文件最大体积（25 MB），超过则直接拒绝，避免解码超大图卡住界面
    static let maxRawImageBytes = 25 * 1024 * 1024
    /// 图片长边压缩上限（像素）
    static let maxImagePixel: CGFloat = 1920
    /// 压缩后图片体积上限（4 MB）
    static let maxEncodedImageBytes = 4 * 1024 * 1024

    static func readableSize(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        }
        if bytes >= 1024 {
            return String(format: "%.0f KB", Double(bytes) / 1024)
        }
        return "\(bytes) B"
    }
}

/// 附件能力判定：把「自定义配置开关」与「内置模型视觉探测」统一到一处，
/// 避免输入区、粘贴、拖拽各写一套过滤条件导致行为不一致。
enum AttachmentCapabilities {
    static func resolve(isCustom: Bool,
                        configImages: Bool,
                        configFiles: Bool,
                        builtinVision: Bool) -> (images: Bool, files: Bool) {
        if isCustom { return (configImages, configFiles) }
        // 内置 Ollama：文件恒关闭；图片只在模型确实支持 vision 时开启
        return (builtinVision, false)
    }
}

/// 图片处理：超过尺寸/体积上限时等比缩小并重新编码；历史消息使用缩略图。
/// 全部为纯函数，便于单元测试。
enum AttachmentImageProcessor {

    /// 发送前处理图片：小图原样返回（保持原始清晰度与格式），
    /// 超过长边或体积上限时等比缩小，PNG 保持 PNG、其他格式重新编码为 JPEG。
    static func process(data: Data, mimeType: String) -> (data: Data, mimeType: String)? {
        guard let image = NSImage(data: data) else { return nil }
        let source = pixelSize(of: image)
        guard source.width > 0, source.height > 0 else { return nil }

        let longSide = max(source.width, source.height)
        let needsResize = longSide > AttachmentLimits.maxImagePixel
        let needsReencode = data.count > AttachmentLimits.maxEncodedImageBytes
        if !needsResize && !needsReencode {
            return (data, mimeType)
        }

        var target = min(longSide, AttachmentLimits.maxImagePixel)
        while target >= 640 {
            let scale = target / longSide
            let size = NSSize(width: max(1, (source.width * scale).rounded()),
                              height: max(1, (source.height * scale).rounded()))
            if let encoded = encode(image, size: size, sourceMime: mimeType),
               encoded.data.count <= AttachmentLimits.maxEncodedImageBytes {
                return encoded
            }
            target *= 3.0 / 4.0
        }
        // 最后一档：640 长边，质量再降一点，确保不会无限循环
        let scale = min(1, 640 / longSide)
        let size = NSSize(width: max(1, (source.width * scale).rounded()),
                          height: max(1, (source.height * scale).rounded()))
        return encode(image, size: size, sourceMime: mimeType)
    }

    /// 历史消息缩略图：只缩不放；输出 PNG，保留透明度。
    static func thumbnail(data: Data, maxPixel: CGFloat) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        let source = pixelSize(of: image)
        guard source.width > 0, source.height > 0 else { return nil }
        let longSide = max(source.width, source.height)
        if longSide <= maxPixel { return data }

        let scale = maxPixel / longSide
        let size = NSSize(width: max(1, (source.width * scale).rounded()),
                          height: max(1, (source.height * scale).rounded()))
        guard let rep = render(image, size: size, fillWhite: false) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// 图片的实际像素尺寸（优先用 representation，避免 Retina 图片的 size 只有一半）
    static func pixelSize(of image: NSImage) -> NSSize {
        let candidates = image.representations.filter { $0.pixelsWide > 0 && $0.pixelsHigh > 0 }
        if let rep = candidates.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) {
            return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return image.size
    }

    private static func encode(_ image: NSImage,
                               size: NSSize,
                               sourceMime: String) -> (data: Data, mimeType: String)? {
        let usesPNG = sourceMime == "image/png"
        guard let rep = render(image, size: size, fillWhite: !usesPNG) else { return nil }

        if usesPNG, let png = rep.representation(using: .png, properties: [:]) {
            return (png, "image/png")
        }
        if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            return (jpeg, "image/jpeg")
        }
        if let png = rep.representation(using: .png, properties: [:]) {
            return (png, "image/png")
        }
        return nil
    }

    private static func render(_ image: NSImage, size: NSSize, fillWhite: Bool) -> NSBitmapImageRep? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: width,
                                         pixelsHigh: height,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: height)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        if fillWhite {
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
        }
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height),
                   from: .zero, operation: .sourceOver, fraction: 1)
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
