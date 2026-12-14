import Foundation

/// 附件二进制存储：~/Library/Application Support/OllamaFloat/attachments/
/// 只存二进制；文件名与 MIME 等元数据由 ChatAttachment 记录在 sessions.json，
/// 避免 base64 把会话文件撑大。
/// 历史消息用的缩略图缓存放在 attachments/thumbs/ 下，按需生成。
final class AttachmentStore {
    static let shared = AttachmentStore()

    private let directory: URL
    private let thumbsDirectory: URL
    private static let thumbsFolderName = "thumbs"

    /// directory 仅用于测试注入；正常运行时使用 Application Support/OllamaFloat/attachments
    init(directory: URL? = nil) {
        if let directory = directory {
            self.directory = directory.appendingPathComponent("attachments", isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.directory = base
                .appendingPathComponent("OllamaFloat", isDirectory: true)
                .appendingPathComponent("attachments", isDirectory: true)
        }
        self.thumbsDirectory = self.directory.appendingPathComponent(Self.thumbsFolderName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: self.thumbsDirectory, withIntermediateDirectories: true)
        } catch {
            NSLog("[OllamaFloat] 创建附件目录失败：\(error.localizedDescription)")
        }
    }

    var attachmentsPath: String { directory.path }

    /// 保存二进制，返回存储文件名（UUID + 原扩展名）；失败返回 nil
    @discardableResult
    func save(data: Data, fileExtension: String) -> String? {
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let name = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
        let url = directory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return name
        } catch {
            NSLog("[OllamaFloat] 附件保存失败：\(error.localizedDescription)")
            return nil
        }
    }

    func load(_ storedName: String) -> Data? {
        guard !storedName.isEmpty else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(storedName))
    }

    /// 历史渲染用缩略图：首次按需生成并缓存到 thumbs/，之后直接读缓存。
    /// 生成失败（文件损坏/格式不支持）时回退 nil，调用方可退回原图。
    func thumbnail(for storedName: String, maxPixel: CGFloat = 480) -> Data? {
        guard !storedName.isEmpty else { return nil }
        let cache = thumbsDirectory.appendingPathComponent(thumbnailName(storedName, maxPixel))
        if let data = try? Data(contentsOf: cache), !data.isEmpty { return data }

        guard let original = load(storedName),
              let thumb = AttachmentImageProcessor.thumbnail(data: original, maxPixel: maxPixel),
              !thumb.isEmpty else { return nil }
        try? thumb.write(to: cache, options: .atomic)
        return thumb
    }

    func delete(_ storedName: String) {
        guard !storedName.isEmpty else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(storedName))
        removeThumbnails(for: storedName)
    }

    /// 清理不在引用集合里的孤儿文件（会话被删/消息被丢弃时调用）。
    /// thumbs/ 目录本身保留，只清掉对应原文件已不存在的缩略图。
    func removeOrphans(keeping referenced: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where file != Self.thumbsFolderName {
            if !referenced.contains(file) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
            }
        }
        // 缩略图：文件名是「原存储名-<maxPixel>.png」，按前缀反查原文件是否仍被引用
        guard let thumbs = try? FileManager.default.contentsOfDirectory(atPath: thumbsDirectory.path) else { return }
        for thumb in thumbs {
            guard let base = originalName(fromThumbnail: thumb) else { continue }
            if !referenced.contains(base) {
                try? FileManager.default.removeItem(at: thumbsDirectory.appendingPathComponent(thumb))
            }
        }
    }

    /// 当前所有已存文件名（清理/测试用；不含 thumbs 目录）
    var storedNames: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0 != Self.thumbsFolderName }
    }

    /// 当前缓存的缩略图文件名（测试/清理用）
    var thumbnailNames: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: thumbsDirectory.path)) ?? []
    }

    // MARK: - 缩略图命名

    private func thumbnailName(_ storedName: String, _ maxPixel: CGFloat) -> String {
        "\(storedName)-\(Int(maxPixel)).png"
    }

    /// "UUID.png-480.png" → "UUID.png"
    private func originalName(fromThumbnail name: String) -> String? {
        guard let dash = name.lastIndex(of: "-") else { return nil }
        let base = String(name[..<dash])
        return base.isEmpty ? nil : base
    }

    private func removeThumbnails(for storedName: String) {
        guard let thumbs = try? FileManager.default.contentsOfDirectory(atPath: thumbsDirectory.path) else { return }
        let prefix = storedName + "-"
        for thumb in thumbs where thumb.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: thumbsDirectory.appendingPathComponent(thumb))
        }
    }
}
