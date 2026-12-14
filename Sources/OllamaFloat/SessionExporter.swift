import Foundation

/// 导出计划的纯数据描述：Markdown 文本 + 需要复制的附件映射。
struct SessionExportPlan {
    struct File {
        /// attachments/ 里的实际存储名
        let storedName: String
        /// 导出包里的文件名（带序号，避免重名）
        let exportName: String
    }

    let markdown: String
    let files: [File]
}

enum SessionExportError: LocalizedError {
    case emptySession
    case zipToolFailed(String)
    case zipToolMissing

    var errorDescription: String? {
        switch self {
        case .emptySession:
            return "当前会话还没有消息"
        case .zipToolFailed(let detail):
            return detail.isEmpty ? "打包 zip 失败" : "打包 zip 失败：\(detail)"
        case .zipToolMissing:
            return "系统缺少 /usr/bin/zip，无法打包附件"
        }
    }
}

/// 会话导出：Markdown（可选把附件一起打包成 zip）。
/// Markdown 与附件复制共用同一份计划，保证正文里的链接和实际文件名一致。
enum SessionExporter {

    // MARK: - 生成计划

    static func plan(for session: ChatSession,
                     includeAttachments: Bool,
                     exportedAt: Date = Date()) -> SessionExportPlan {
        var files: [SessionExportPlan.File] = []
        var sections: [String] = []

        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var header = "# \(title.isEmpty ? "会话" : title)\n\n"
        header += "- 导出时间：\(displayDate(exportedAt))\n"
        header += "- 消息数：\(session.messages.count)\n"
        sections.append(header)

        for message in session.messages {
            let role = message.role == .user ? "用户" : "助手"
            var text = "## \(role)\n\n"
            let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            text += content.isEmpty ? "（无正文）" : content

            if !message.attachments.isEmpty {
                text += "\n\n"
                for attachment in message.attachments {
                    if attachment.kind == .image {
                        if includeAttachments {
                            let exportName = uniqueExportName(for: attachment, index: files.count + 1)
                            files.append(.init(storedName: attachment.storedName, exportName: exportName))
                            text += "![\(escapeLinkText(attachment.fileName))](attachments/\(exportName))\n"
                        } else {
                            text += "🖼️ 图片：\(attachment.fileName)（未包含）\n"
                        }
                    } else {
                        if includeAttachments {
                            let exportName = uniqueExportName(for: attachment, index: files.count + 1)
                            files.append(.init(storedName: attachment.storedName, exportName: exportName))
                            text += "📄 文件：[\(escapeLinkText(attachment.fileName))](attachments/\(exportName))\n"
                        } else {
                            text += "📄 文件：\(attachment.fileName)（未包含）\n"
                        }
                    }
                }
            }
            sections.append(text)
        }

        return SessionExportPlan(markdown: sections.joined(separator: "\n\n---\n\n") + "\n",
                                 files: files)
    }

    // MARK: - 落盘

    /// includeAttachments=false：只写 Markdown 文件；
    /// true：临时目录里写 Markdown + attachments/，再打包成 zip 写到 url。
    static func write(session: ChatSession,
                      includeAttachments: Bool,
                      to url: URL,
                      store: AttachmentStore = .shared) throws {
        guard !session.messages.isEmpty else { throw SessionExportError.emptySession }
        let plan = plan(for: session, includeAttachments: includeAttachments)

        guard includeAttachments else {
            try plan.markdown.data(using: .utf8)?.write(to: url, options: .atomic)
            return
        }

        let fm = FileManager.default
        let temp = fm.temporaryDirectory
            .appendingPathComponent("OllamaFloatExport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let base = sanitizeFileName(session.title.isEmpty ? "会话" : session.title, fallback: "会话")
        let markdownURL = temp.appendingPathComponent(base + ".md")
        try plan.markdown.data(using: .utf8)?.write(to: markdownURL, options: .atomic)

        if !plan.files.isEmpty {
            let attachDir = temp.appendingPathComponent("attachments", isDirectory: true)
            try fm.createDirectory(at: attachDir, withIntermediateDirectories: true)
            for file in plan.files {
                guard let data = store.load(file.storedName) else { continue }
                try? data.write(to: attachDir.appendingPathComponent(file.exportName), options: .atomic)
            }
        }

        // 目标已存在时先移除，否则 zip 会往旧包里追加内容
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
        try runZip(from: temp, to: url)
    }

    // MARK: - 文件名

    /// 去掉路径分隔符、括号等会破坏 Markdown 链接的字符，限长；空标题用 fallback
    static func sanitizeFileName(_ raw: String, fallback: String = "会话") -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t()[]#%")
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.components(separatedBy: illegal).joined(separator: "-")
            .components(separatedBy: .whitespacesAndNewlines).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let limited = cleaned.count > 60 ? String(cleaned.prefix(60)) : cleaned
        return limited.isEmpty ? fallback : limited
    }

    /// 导出包内附件名：序号 + 原文件名，扩展名优先取实际存储名的扩展名
    private static func uniqueExportName(for attachment: ChatAttachment, index: Int) -> String {
        let storedExt = (attachment.storedName as NSString).pathExtension
        let originalExt = (attachment.fileName as NSString).pathExtension
        let ext = storedExt.isEmpty ? (originalExt.isEmpty ? "bin" : originalExt) : storedExt
        let rawBase = (attachment.fileName as NSString).deletingPathExtension
        let base = sanitizeFileName(rawBase.isEmpty ? "附件" : rawBase, fallback: "附件")
        return String(format: "%03d-%@.%@", index, base, ext)
    }

    private static func escapeLinkText(_ text: String) -> String {
        text.replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "[", with: "\\[")
    }

    private static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - zip

    private static func runZip(from directory: URL, to destination: URL) throws {
        let tool = URL(fileURLWithPath: "/usr/bin/zip")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            throw SessionExportError.zipToolMissing
        }
        let process = Process()
        process.executableURL = tool
        // -X：不写入 __MACOSX 等额外属性；-q：安静模式
        process.arguments = ["-r", "-q", "-X", destination.path, "."]
        process.currentDirectoryURL = directory
        let stderr = Pipe()
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw SessionExportError.zipToolFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw SessionExportError.zipToolFailed(detail)
        }
    }
}
