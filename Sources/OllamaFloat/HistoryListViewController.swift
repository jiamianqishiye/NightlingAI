import AppKit

/// 会话行：卡片背景 + 标题/时间 + 删除键（按需复用，避免会话多时一次创建全部视图）
private final class HistoryRowCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("HistoryRowCell")

    private let card = NSView()
    private let openArea = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let glass = NSVisualEffectView()
    private let deleteButton = NSButton()
    /// 打开 / 删除由列表在配置 cell 时注入，cell 自身不持有会话数据
    var onOpen: (() -> Void)?
    var onDelete: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor(red: 178/255, green: 112/255,
                                              blue: 246/255, alpha: 0.07).cgColor
        addSubview(card)

        // 左侧开放点击区：与删除键物理隔离，避免手势截走按钮点击
        openArea.addGestureRecognizer(
            NSClickGestureRecognizer(target: self, action: #selector(openTapped)))
        card.addSubview(openArea)

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        openArea.addSubview(titleLabel)

        timeLabel.font = .systemFont(ofSize: 11)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.lineBreakMode = .byTruncatingTail
        openArea.addSubview(timeLabel)

        // 淡红玻璃感删除键：系统材质模糊打底 + 半透明淡红染色 + 细描边
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 13
        glass.layer?.masksToBounds = true
        glass.layer?.backgroundColor = NSColor(red: 1.0, green: 0.42, blue: 0.40, alpha: 0.30).cgColor
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.30).cgColor
        card.addSubview(glass)

        deleteButton.isBordered = false
        deleteButton.focusRingType = .none
        deleteButton.toolTip = "删除该会话（不可恢复）"
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        deleteButton.attributedTitle = NSAttributedString(
            string: "删除",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                         .foregroundColor: NSColor(red: 0.82, green: 0.55, blue: 1.0, alpha: 1)])
        card.addSubview(deleteButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // 行高 64：卡片 58 + 上下各 3，行间自然留出缝隙
        let cardW = max(0, bounds.width - 16)
        let cardH = max(0, bounds.height - 6)
        card.frame = NSRect(x: 8, y: 3, width: cardW, height: cardH)

        let deleteW: CGFloat = 58
        let sideGap: CGFloat = 8
        openArea.frame = NSRect(x: 0, y: 0,
                                width: max(0, cardW - deleteW - sideGap * 2),
                                height: cardH)
        titleLabel.frame = NSRect(x: 12, y: max(0, cardH - 28),
                                  width: max(0, openArea.frame.width - 24), height: 18)
        timeLabel.frame = NSRect(x: 12, y: 10,
                                 width: max(0, openArea.frame.width - 24), height: 14)

        glass.frame = NSRect(x: cardW - deleteW - sideGap,
                             y: max(0, (cardH - 26) / 2),
                             width: deleteW, height: 26)
        deleteButton.frame = glass.frame
    }

    func configure(title: String, time: String) {
        titleLabel.stringValue = title
        timeLabel.stringValue = time
    }

    @objc private func openTapped() { onOpen?() }
    @objc private func deleteTapped() { onDelete?() }
}

/// 历史会话列表（NSPopover 内容）：顶部搜索 + 标题摘要 + 更新时间 + 打开 / 删除
final class HistoryListViewController: NSViewController, NSSearchFieldDelegate,
                                       NSTableViewDataSource, NSTableViewDelegate {
    /// 点击某行打开会话
    var onOpen: ((ChatSession) -> Void)?
    /// 确认删除后回调，由外部执行持久化并刷新
    var onDelete: ((ChatSession) -> Void)?

    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "暂无历史对话")
    private let searchField = NSSearchField()
    /// 全量会话（搜索过滤前）
    private var allSessions: [ChatSession] = []
    /// 当前过滤后的会话（按行索引取用）
    private var filteredSessions: [ChatSession] = []
    private let rowHeight: CGFloat = 64

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 440))

        // 顶部搜索框：按标题实时过滤
        searchField.frame = NSRect(x: 10, y: 402, width: 360, height: 28)
        searchField.placeholderString = "搜索标题或对话内容"
        searchField.font = .systemFont(ofSize: 12)
        searchField.delegate = self
        view.addSubview(searchField)

        scrollView.frame = NSRect(x: 0, y: 0, width: 380, height: 396)
        scrollView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // 覆盖式滚动条：不挤压行宽，卡片右侧留白与其他方向一致
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        tableView.headerView = nil
        tableView.rowHeight = rowHeight
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.usesAutomaticRowHeights = false
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
        column.width = 380
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        view.addSubview(scrollView)

        emptyLabel.frame = NSRect(x: 0, y: 160, width: 380, height: 24)
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)
    }

    /// 重新载入会话列表并刷新界面（保留当前搜索词）
    func reload(_ sessions: [ChatSession]) {
        allSessions = sessions
        applyFilter()
    }

    /// 按搜索词过滤：标题或任意一条消息内容命中都算（大小写不敏感，忽略首尾空白）
    static func filter(_ sessions: [ChatSession], query: String) -> [ChatSession] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sessions }
        return sessions.filter { session in
            session.title.lowercased().contains(q)
                || session.messages.contains { $0.content.lowercased().contains(q) }
        }
    }

    /// 按搜索词过滤并刷新表格
    private func applyFilter() {
        filteredSessions = Self.filter(allSessions, query: searchField.stringValue)

        tableView.reloadData()
        // 让表格高度随行数变化，滚动视图才能正确计算可滚动范围
        tableView.frame = NSRect(x: 0, y: 0,
                                 width: scrollView.contentSize.width,
                                 height: max(CGFloat(filteredSessions.count) * rowHeight, 1))
        if !filteredSessions.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        emptyLabel.stringValue = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "暂无历史对话"
            : "没有匹配的对话"
        emptyLabel.isHidden = !filteredSessions.isEmpty
    }

    /// 搜索框每敲一个字符实时过滤
    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredSessions.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredSessions.indices.contains(row) else { return nil }
        let session = filteredSessions[row]

        let cell = (tableView.makeView(withIdentifier: HistoryRowCell.identifier, owner: self)
                    as? HistoryRowCell) ?? {
            let cell = HistoryRowCell(frame: .zero)
            cell.identifier = HistoryRowCell.identifier
            return cell
        }()
        cell.configure(title: session.title,
                       time: "\(Self.formatTime(session.updatedAt)) · \(session.messages.count) 条")
        cell.onOpen = { [weak self] in self?.onOpen?(session) }
        cell.onDelete = { [weak self] in self?.confirmDelete(session) }
        return cell
    }

    /// 行本身不可选中：点击由左侧开放区手势处理，避免整行高亮
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    // MARK: - 删除

    private func confirmDelete(_ session: ChatSession) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "删除这条对话？"
        alert.informativeText = "「\(session.title)」将被永久删除，无法恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onDelete?(session)
    }

    private static func formatTime(_ date: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(date) {
            f.dateFormat = "今天 HH:mm"
        } else if cal.isDateInYesterday(date) {
            f.dateFormat = "昨天 HH:mm"
        } else {
            f.dateFormat = "yyyy/MM/dd HH:mm"
        }
        return f.string(from: date)
    }
}
