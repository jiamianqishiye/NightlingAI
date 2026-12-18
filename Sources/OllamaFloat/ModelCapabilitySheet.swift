import AppKit

/// 一个服务（配置）下所有子模型的能力面板。
///
/// 同一服务可以有多个模型（例如 LongCat-2.5-Preview / LongCat-2.5 / LongCat-2.0），
/// 图片、文件能力必须按模型分别确认：
/// - 只有探测明确支持的能力才显示勾选框并允许勾选
/// - 探测明确不支持强制关闭（不显示勾选框）
/// - 探测未确认（unknown）保留原有值但不可修改
final class ModelCapabilitySheetController: NSWindowController,
                                            NSTableViewDataSource,
                                            NSTableViewDelegate {

    private struct Row {
        let model: String
        let isDefault: Bool
        var report: ModelCapabilityReport?
        var isProbing: Bool
        var supportsImages: Bool
        var supportsFiles: Bool
    }

    private let tableView = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let probeButton = NSButton(title: "重新探测", target: nil, action: nil)
    private let doneButton = NSButton(title: "完成", target: nil, action: nil)
    private let config: ProviderConfig
    private let apiKey: String?
    private var rows: [Row] = []
    private var probeToken = UUID()
    /// 每探测完一个模型就回调外层，用于即时刷新列表徽标
    var onReport: ((String, ModelCapabilityReport) -> Void)?
    private let onCommit: ([String: ModelCapabilityPrefs]) -> Void

    init(config: ProviderConfig,
         models: [String],
         reports: [String: ModelCapabilityReport],
         prefs: [String: ModelCapabilityPrefs],
         apiKey: String?,
         onReport: ((String, ModelCapabilityReport) -> Void)? = nil,
         onCommit: @escaping ([String: ModelCapabilityPrefs]) -> Void) {
        self.config = config
        self.apiKey = apiKey
        self.onReport = onReport
        self.onCommit = onCommit

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 430),
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.title = "子模型能力 · \(config.name)"
        // sheet 期间用底部「取消 / 完成」收尾，隐藏标题栏关闭按钮避免留下未结束的 sheet
        window.standardWindowButton(.closeButton)?.isHidden = true
        super.init(window: window)

        // 默认模型永远排第一，其余按接口返回顺序，去重
        let defaultName = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        var ordered: [String] = []
        for raw in [defaultName] + models {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            ordered.append(name)
        }
        rows = ordered.map { name in
            let prefs = prefs[name] ?? config.capabilityPrefs(for: name)
            return Row(model: name,
                       isDefault: name == defaultName,
                       report: reports[name],
                       isProbing: false,
                       supportsImages: prefs.supportsImages,
                       supportsFiles: prefs.supportsFiles)
        }
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 以 sheet 形式挂在设置窗口上，打开后自动补齐没有探测结果的模型
    func present(asSheetFor parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window)
        startProbing(force: false)
        updateStatus()
    }

    // MARK: - UI

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 84, width: 600, height: 320))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]

        tableView.headerView = NSTableHeaderView()
        tableView.rowHeight = 28
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsEmptySelection = true
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self

        func addColumn(_ id: String, title: String, width: CGFloat) {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = 50
            tableView.addTableColumn(column)
        }
        addColumn("model", title: "模型", width: 286)
        addColumn("images", title: "图片", width: 72)
        addColumn("files", title: "文件", width: 72)
        addColumn("state", title: "探测结果", width: 160)

        scroll.documentView = tableView
        content.addSubview(scroll)

        statusLabel.frame = NSRect(x: 20, y: 24, width: 320, height: 34)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        content.addSubview(statusLabel)

        probeButton.frame = NSRect(x: 350, y: 14, width: 90, height: 28)
        probeButton.bezelStyle = .rounded
        probeButton.toolTip = "重新探测该服务所有子模型的图片/文件能力（会覆盖缓存）"
        probeButton.target = self
        probeButton.action = #selector(reprobe)
        content.addSubview(probeButton)

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelSheet))
        cancel.frame = NSRect(x: 448, y: 14, width: 80, height: 28)
        cancel.bezelStyle = .rounded
        cancel.toolTip = "放弃本次修改并关闭"
        cancel.keyEquivalent = "\u{1b}"
        content.addSubview(cancel)

        doneButton.frame = NSRect(x: 536, y: 14, width: 80, height: 28)
        doneButton.bezelStyle = .rounded
        doneButton.toolTip = "保存勾选的子模型能力并关闭"
        doneButton.target = self
        doneButton.action = #selector(commit)
        doneButton.keyEquivalent = "\r"
        content.addSubview(doneButton)
    }

    private func updateStatus() {
        let probing = rows.filter(\.isProbing).count
        if probing > 0 {
            statusLabel.stringValue = "正在探测 \(probing) 个模型…"
            probeButton.title = "探测中…"
            probeButton.isEnabled = false
            // 探测未完成时不允许提交，避免把旧值当成本次结论写入
            doneButton.isEnabled = false
        } else {
            statusLabel.stringValue = "共 \(rows.count) 个子模型。只有探测确认支持的能力才能勾选；未确认的保留原设置。"
            probeButton.title = "重新探测"
            probeButton.isEnabled = true
            doneButton.isEnabled = true
        }
    }

    private func closeSheet() {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.orderOut(nil)
        }
    }

    // MARK: - 探测

    @objc private func reprobe() {
        startProbing(force: true)
        updateStatus()
    }

    private func startProbing(force: Bool) {
        let targets = force ? rows.map(\.model) : rows.filter { $0.report == nil }.map(\.model)
        guard !targets.isEmpty else { return }

        let token = UUID()
        probeToken = token
        for index in rows.indices where targets.contains(rows[index].model) {
            rows[index].isProbing = true
        }
        probeButton.isEnabled = false
        tableView.reloadData()
        updateStatus()

        let protocolType = config.protocolType
        let baseURL = config.baseURL
        let timeout = config.timeout
        let apiKey = self.apiKey

        Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: (String, ModelCapabilityReport).self) { group in
                // 最多 3 个并发，避免对一个服务同时发太多请求
                let limit = 3
                var next = 0
                while next < min(limit, targets.count) {
                    let model = targets[next]
                    next += 1
                    group.addTask {
                        (model, await ModelCapabilityProbe.shared.probe(
                            protocolType: protocolType,
                            baseURL: baseURL,
                            model: model,
                            apiKey: apiKey,
                            timeout: timeout,
                            force: force))
                    }
                }

                for await (model, report) in group {
                    await MainActor.run {
                        guard token == self.probeToken,
                              let index = self.rows.firstIndex(where: { $0.model == model })
                        else { return }
                        self.rows[index].report = report
                        self.rows[index].isProbing = false
                        // 明确不支持的能力立即强制关闭，避免残留旧的 true
                        if report.images == .unsupported { self.rows[index].supportsImages = false }
                        if report.files == .unsupported { self.rows[index].supportsFiles = false }
                        self.tableView.reloadData()
                        self.updateStatus()
                        self.onReport?(model, report)
                    }
                    if next < targets.count {
                        let nextModel = targets[next]
                        next += 1
                        group.addTask {
                            (nextModel, await ModelCapabilityProbe.shared.probe(
                                protocolType: protocolType,
                                baseURL: baseURL,
                                model: nextModel,
                                apiKey: apiKey,
                                timeout: timeout,
                                force: force))
                        }
                    }
                }
            }
            await MainActor.run {
                guard token == self.probeToken else { return }
                for index in self.rows.indices { self.rows[index].isProbing = false }
                self.probeButton.isEnabled = true
                self.tableView.reloadData()
                self.updateStatus()
            }
        }
    }

    // MARK: - 勾选与提交

    @objc private func toggleCapability(_ sender: NSButton) {
        let index = sender.tag / 2
        guard index >= 0, index < rows.count else { return }
        let isImages = sender.tag % 2 == 0
        if isImages {
            rows[index].supportsImages = sender.state == .on
        } else {
            rows[index].supportsFiles = sender.state == .on
        }
    }

    /// 仅「明确不支持」强制关闭；unknown 必须保留原值，避免网络/密钥异常误伤用户设置
    @objc func commit() {
        var result: [String: ModelCapabilityPrefs] = [:]
        for row in rows {
            var prefs = ModelCapabilityPrefs(supportsImages: row.supportsImages,
                                             supportsFiles: row.supportsFiles)
            if let report = row.report {
                if report.images == .unsupported { prefs.supportsImages = false }
                if report.files == .unsupported { prefs.supportsFiles = false }
            }
            result[row.model] = prefs
        }
        closeSheet()
        onCommit(result)
    }

    @objc private func cancelSheet() {
        probeToken = UUID()   // 丢弃在途结果
        closeSheet()
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let column = tableColumn else { return nil }
        let item = rows[row]
        let cell = NSTableCellView()

        switch column.identifier.rawValue {
        case "model":
            let text = NSTextField(labelWithString: item.isDefault ? "\(item.model)（默认）" : item.model)
            text.font = .systemFont(ofSize: 12)
            text.lineBreakMode = .byTruncatingMiddle
            text.toolTip = item.model
            cell.addSubview(text)
            cell.textField = text
            text.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])

        case "images", "files":
            let isImages = column.identifier.rawValue == "images"
            let supported = isImages
                ? item.report?.images == .supported
                : item.report?.files == .supported
            // 未支持 / 未确认都不显示勾选框，从界面上就不能误选
            guard supported else { break }
            let check = NSButton(checkboxWithTitle: "", target: self,
                                 action: #selector(toggleCapability(_:)))
            check.state = (isImages ? item.supportsImages : item.supportsFiles) ? .on : .off
            check.tag = row * 2 + (isImages ? 0 : 1)
            check.isEnabled = !item.isProbing
            check.toolTip = isImages ? "允许该模型接收图片" : "允许该模型接收文件"
            cell.addSubview(check)
            check.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                check.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                check.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])

        default:
            let text = NSTextField(labelWithString: stateText(for: item))
            text.font = .systemFont(ofSize: 11)
            text.textColor = item.isProbing ? .secondaryLabelColor : .labelColor
            text.lineBreakMode = .byTruncatingTail
            text.toolTip = stateText(for: item)
            cell.addSubview(text)
            cell.textField = text
            text.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        return cell
    }

    private func stateText(for item: Row) -> String {
        if item.isProbing { return "探测中…" }
        guard let report = item.report else { return "未探测" }

        var parts: [String] = []
        if report.images == .supported { parts.append("图片 ✓") }
        if report.files == .supported { parts.append("文件 ✓") }
        if report.images == .unknown { parts.append("图片未确认") }
        if report.files == .unknown { parts.append("文件未确认") }
        if parts.isEmpty { parts.append("无图片/文件能力") }
        if let note = report.note, !note.isEmpty,
           report.images == .unknown || report.files == .unknown {
            parts.append(note)
        }
        return parts.joined(separator: " · ")
    }
}
