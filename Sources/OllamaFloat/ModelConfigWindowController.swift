import AppKit

/// 列表：点击已选中的行不会触发选中变化事件，子类捕获该点击用于"收回详情"
private final class ToggleTableView: NSTableView {
    var onReselect: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if row >= 0, row == selectedRow {
            onReselect?()
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// 右侧详情容器：空白区域不拦截鼠标事件（点击穿透），避免全尺寸容器挡住左侧列表
private final class DetailContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for sub in subviews.reversed() {
            if let hit = sub.hitTest(local) { return hit }
        }
        return nil
    }
}

/// 统一模型配置窗口：管理多个自定义模型接入（名称/地址/密钥/参数）
final class ModelConfigWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {

    private let store = ProviderStore.shared
    private let keychain = KeychainStore.shared
    private let router = ModelServiceRouter.shared

    private var configs: [ProviderConfig] = []
    private var selectedID: UUID?

    /// 右侧详情面板：默认隐藏，选中列表项后带过渡效果显示
    private let detailContainer = DetailContainerView()
    /// 宽度自适应：列表态窄窗，选中配置后展开全宽
    private let compactWidth: CGFloat = 300
    private let expandedWidth: CGFloat = 880

    private let tableView = ToggleTableView()
    private let nameField = NSTextField()
    private let protocolPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let urlField = NSTextField()
    private let modelField = NSTextField()
    private let keyField = NSSecureTextField()
    /// 已保存 Key 的常驻状态标签（脱敏显示，点小眼睛看明文）。
    /// Key 不再预填进输入框——预填的安全字段在获得焦点时会被系统"密码自动填充"清空。
    private let keyStateLabel = NSTextField(labelWithString: "")
    private var currentSavedKey: String?
    private var savedKeyRevealed = false
    /// API Key 明文/圆点切换（小眼睛）
    private let eyeButton = NSButton(frame: .zero)
    private let tempField = NSTextField()
    private let topPField = NSTextField()
    private let maxTokensField = NSTextField()
    private let contextLengthField = NSTextField()
    private let timeoutField = NSTextField()
    private let enabledCheck = NSButton(checkboxWithTitle: "启用此配置（停用后不出现在模型下拉框）",
                                        target: nil, action: nil)
    /// 一个服务可以有多个子模型（如 LongCat-2.5-Preview / LongCat-2.5 / LongCat-2.0）。
    /// 能力必须按模型探测、按模型勾选：只有探测明确支持的项才出现勾选框。
    private let capabilityButton = NSButton(title: "探测全部", target: nil, action: nil)
    private let manageButton = NSButton(title: "子模型能力…", target: nil, action: nil)
    private let capabilityStatusLabel = NSTextField(labelWithString: "")
    /// 当前表单（选中配置或新建草稿）的按模型能力偏好
    private var formCapabilityPrefs: [String: ModelCapabilityPrefs] = [:]
    /// 每个配置的子模型探测摘要：模型列表 + 各模型结论
    private var capabilitySummaries: [UUID: ConfigCapabilitySummary] = [:]
    /// 每个配置当前探测任务的令牌；输入变化或重新探测时旧结果直接丢弃
    private var capabilityProbeTokens: [UUID: UUID] = [:]
    /// 新建配置的稳定草稿 id：探测与保存必须用同一个 id
    private var draftID = UUID()
    /// 能力行在详情面板里的 y 坐标
    private var capabilityRowY: CGFloat = 0
    /// 子模型能力面板（sheet），需要强引用
    private var modelSheet: ModelCapabilitySheetController?

    /// 一次「拉模型列表 + 逐模型探测」的结果快照
    private struct ConfigCapabilitySummary {
        var models: [String]
        var reports: [String: ModelCapabilityReport]
        var error: String?
        var isProbing: Bool
    }
    private let hintLabel = NSTextField(labelWithString: "不配置时默认使用内置 Ollama")
    private let statusLabel = NSTextField(labelWithString: "")
    private let useButton = NSButton(title: "设为当前", target: nil, action: nil)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "模型配置"
        window.center()
        window.hidesOnDeactivate = false
        window.level = .floating
        super.init(window: window)
        buildUI()
        loadConfigs()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // 打开窗口只显示左侧 API 列表，点选列表项后右侧详情才出现
        selectedID = nil
        loadConfigs(selectFirst: false)
        // 打开设置即后台探测全部已保存模型，列表里直接标出图片/文件能力
        probeAllConfigsInBackground()
    }

    // MARK: - UI 构建

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        // 右侧详情容器：默认隐藏，点击左侧列表项后展示
        detailContainer.frame = content.bounds
        detailContainer.wantsLayer = true
        detailContainer.autoresizingMask = [.width, .height]
        detailContainer.isHidden = true
        content.addSubview(detailContainer)

        // 左侧列表
        let scroll = NSScrollView(frame: NSRect(x: 16, y: 70, width: 240, height: 430))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.width = 238
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onReselect = { [weak self] in self?.toggleDetail() }
        scroll.documentView = tableView
        content.addSubview(scroll)

        let addButton = NSButton(title: "+", target: self, action: #selector(addConfig))
        addButton.frame = NSRect(x: 16, y: 28, width: 40, height: 30)
        addButton.toolTip = "新增一个服务配置"
        content.addSubview(addButton)

        let removeButton = NSButton(title: "−", target: self, action: #selector(removeConfig))
        removeButton.frame = NSRect(x: 62, y: 28, width: 40, height: 30)
        removeButton.toolTip = "删除当前选中的服务配置"
        content.addSubview(removeButton)

        let hint = hintLabel
        hint.frame = NSRect(x: 112, y: 34, width: 300, height: 20)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        content.addSubview(hint)

        // 右侧表单（两列：标签 + 输入）
        // 宽度按内容区动态计算，保证任何控件右边界都留在窗口内（右侧留 24 边距）
        let formX: CGFloat = 272
        var y: CGFloat = 470
        let labelW: CGFloat = 76
        let fieldX = formX + labelW + 8
        let fieldW: CGFloat = content.bounds.width - fieldX - 24
        let rowH: CGFloat = 30

        func addLabel(_ text: String, at yPos: CGFloat) {
            let label = NSTextField(labelWithString: text)
            label.frame = NSRect(x: formX, y: yPos + 6, width: labelW, height: 18)
            label.font = .systemFont(ofSize: 12)
            label.alignment = .right
            detailContainer.addSubview(label)
        }
        func addField(_ field: NSTextField, at yPos: CGFloat, width: CGFloat = fieldW) {
            field.frame = NSRect(x: formX + labelW + 8, y: yPos, width: width, height: 23)
            field.font = .systemFont(ofSize: 12)
            detailContainer.addSubview(field)
        }

        addLabel("名称", at: y)
        addField(nameField, at: y); y -= rowH

        addLabel("协议", at: y)
        protocolPopup.frame = NSRect(x: formX + labelW + 8, y: y, width: 200, height: 23)
        protocolPopup.toolTip = "选择接口协议：OpenAI 兼容或 Ollama"
        protocolPopup.addItems(withTitles: ProviderProtocol.allCases.map(\.displayName))
        protocolPopup.target = self
        protocolPopup.action = #selector(capabilityInputChanged)
        detailContainer.addSubview(protocolPopup); y -= rowH

        addLabel("接口地址", at: y)
        urlField.placeholderString = "https://api.example.com/v1"
        addField(urlField, at: y); y -= rowH

        addLabel("模型名称", at: y)
        modelField.placeholderString = "model-id"
        addField(modelField, at: y); y -= rowH

        addLabel("API Key", at: y)
        keyField.placeholderString = "输入密钥后点「保存」"
        addField(keyField, at: y)
        // 小眼睛：点击切换明文/圆点，放输入框右侧（字段收窄 30 腾位）
        keyField.frame.size.width -= 30
        eyeButton.frame = NSRect(x: keyField.frame.maxX + 6, y: y + 2, width: 24, height: 20)
        eyeButton.isBordered = false
        eyeButton.imagePosition = .imageOnly
        eyeButton.image = NSImage(systemSymbolName: "eye.slash",
                                  accessibilityDescription: "显示 API Key")
        eyeButton.toolTip = "显示 / 隐藏 API Key"
        eyeButton.target = self
        eyeButton.action = #selector(toggleKeyVisibility)
        detailContainer.addSubview(eyeButton)
        y -= rowH

        // 已保存 Key 状态行（脱敏常驻显示，不受输入框焦点影响）
        keyStateLabel.frame = NSRect(x: formX + labelW + 8, y: y + 8, width: fieldW, height: 16)
        keyStateLabel.font = .systemFont(ofSize: 11)
        keyStateLabel.textColor = .secondaryLabelColor
        detailContainer.addSubview(keyStateLabel)
        y -= 20

        addLabel("temperature", at: y)
        tempField.stringValue = "0.7"
        addField(tempField, at: y, width: 80); y -= rowH

        addLabel("top_p", at: y)
        topPField.stringValue = "1.0"
        addField(topPField, at: y, width: 80); y -= rowH

        addLabel("max_tokens", at: y)
        maxTokensField.stringValue = "2048"
        addField(maxTokensField, at: y, width: 80); y -= rowH

        addLabel("上下文长度", at: y)
        contextLengthField.placeholderString = "8192"
        contextLengthField.toolTip = "服务的上下文窗口（token），用于发送前裁剪历史"
        contextLengthField.stringValue = "8192"
        addField(contextLengthField, at: y, width: 100); y -= rowH

        addLabel("超时(秒)", at: y)
        timeoutField.stringValue = "60"
        addField(timeoutField, at: y, width: 80); y -= rowH

        // 模型/地址/协议变了，旧的探测结论立即失效
        urlField.delegate = self
        modelField.delegate = self

        enabledCheck.frame = NSRect(x: formX + labelW + 8, y: y + 3, width: fieldW, height: 20)
        enabledCheck.font = .systemFont(ofSize: 12)
        enabledCheck.toolTip = "关闭后此配置不出现在模型下拉框，也不会被能力探测"
        enabledCheck.state = .on
        detailContainer.addSubview(enabledCheck); y -= (rowH + 6)

        // 子模型能力：一个服务可能带多个模型，能力按模型分别探测和勾选
        addLabel("附件能力", at: y)
        capabilityRowY = y
        capabilityButton.frame = NSRect(x: fieldX, y: y - 1, width: 88, height: 24)
        capabilityButton.bezelStyle = .rounded
        capabilityButton.font = .systemFont(ofSize: 12)
        capabilityButton.target = self
        capabilityButton.action = #selector(probeAllCapabilities)
        capabilityButton.toolTip = "拉取该服务的全部模型，逐个探测图片/文件能力"
        detailContainer.addSubview(capabilityButton)

        manageButton.frame = NSRect(x: fieldX + 96, y: y - 1, width: 116, height: 24)
        manageButton.bezelStyle = .rounded
        manageButton.font = .systemFont(ofSize: 12)
        manageButton.target = self
        manageButton.action = #selector(manageSubModels)
        manageButton.toolTip = "逐个模型查看探测结果，并选择是否允许图片/文件"
        detailContainer.addSubview(manageButton)

        capabilityStatusLabel.frame = NSRect(x: fieldX + 220, y: y + 5,
                                             width: content.bounds.width - (fieldX + 220) - 24,
                                             height: 18)
        capabilityStatusLabel.font = .systemFont(ofSize: 11)
        capabilityStatusLabel.textColor = .secondaryLabelColor
        capabilityStatusLabel.lineBreakMode = .byTruncatingTail
        detailContainer.addSubview(capabilityStatusLabel)
        y -= (rowH + 6)

        // 按钮行
        let saveButton = NSButton(title: "保存", target: self, action: #selector(saveConfig))
        saveButton.frame = NSRect(x: formX + labelW + 8, y: y, width: 80, height: 28)
        saveButton.bezelStyle = .rounded
        saveButton.toolTip = "保存当前服务配置（含 API Key 与能力偏好）"
        // 主按钮用主色强调（与聊天窗发送键、悬浮球精灵同色系亮紫）
        saveButton.bezelColor = NSColor(red: 0.627, green: 0.361, blue: 0.941, alpha: 1)
        saveButton.attributedTitle = NSAttributedString(
            string: "保存",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                         .foregroundColor: NSColor.white])
        detailContainer.addSubview(saveButton)

        let testButton = NSButton(title: "测试连接", target: self, action: #selector(testConnection))
        testButton.frame = NSRect(x: formX + labelW + 96, y: y, width: 90, height: 28)
        testButton.bezelStyle = .rounded
        testButton.toolTip = "用当前地址和密钥测试能否拉到模型列表"
        detailContainer.addSubview(testButton)

        useButton.frame = NSRect(x: formX + labelW + 194, y: y, width: 90, height: 28)
        useButton.bezelStyle = .rounded
        useButton.toolTip = "把此配置设为聊天窗当前使用的服务"
        useButton.target = self
        useButton.action = #selector(useAsCurrent)
        detailContainer.addSubview(useButton)

        let clearActiveButton = NSButton(title: "恢复默认", target: self, action: #selector(clearActive))
        clearActiveButton.frame = NSRect(x: formX + labelW + 292, y: y, width: 90, height: 28)
        clearActiveButton.bezelStyle = .rounded
        clearActiveButton.toolTip = "清除当前服务，恢复默认内置 Ollama"
        detailContainer.addSubview(clearActiveButton)

        statusLabel.frame = NSRect(x: formX, y: y - 34,
                                   width: content.bounds.width - formX - 24, height: 40)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        detailContainer.addSubview(statusLabel)
    }

    // MARK: - 列表数据

    /// selectFirst=false：只刷新列表不自动选中（打开窗口时只显示左侧列表）
    private func loadConfigs(selectFirst: Bool = true, animate: Bool = false) {
        configs = store.loadAll()
        tableView.reloadData()
        if let id = selectedID, configs.contains(where: { $0.id == id }) {
            selectRow(id: id, animate: animate)
        } else if selectFirst, let first = configs.first {
            selectRow(id: first.id, animate: animate)
        } else {
            tableView.deselectAll(nil)
            selectedID = nil
            hideDetail(animated: animate)
        }
    }

    private func selectRow(id: UUID, animate: Bool = false) {
        selectedID = id
        guard let config = configs.first(where: { $0.id == id }) else { return }
        let row = configs.firstIndex(where: { $0.id == id }) ?? 0
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)

        nameField.stringValue = config.name
        protocolPopup.selectItem(at: config.protocolType == .ollama ? 0 : 1)
        urlField.stringValue = config.baseURL
        modelField.stringValue = config.model
        // Key 不回填输入框：预填的安全字段在获得焦点时会被系统"密码自动填充"清空。
        // 保存状态改为下方标签常驻显示，点小眼睛看完整明文。
        let savedKey = keychain.get(for: config.keychainAccount)
        currentSavedKey = savedKey
        savedKeyRevealed = false
        keyField.stringValue = ""
        keyField.placeholderString = savedKey != nil ? "留空保持已保存的 Key 不变" : "输入密钥后点「保存」"
        updateKeyStateLabel(reveal: false)
        tempField.stringValue = String(config.temperature)
        topPField.stringValue = String(config.topP)
        maxTokensField.stringValue = String(config.maxTokens)
        contextLengthField.stringValue = String(config.contextLength)
        timeoutField.stringValue = String(Int(config.timeout))
        enabledCheck.state = config.enabled ? .on : .off
        // 表单以“按子模型的偏好”为准：已有记录优先，没有记录回落到配置级开关
        let defaultModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        formCapabilityPrefs = config.modelCapabilityPrefs
        if !defaultModel.isEmpty {
            formCapabilityPrefs[defaultModel] = config.capabilityPrefs(for: defaultModel)
        }
        renderCapabilityStatus()
        // 窗口打开时已在后台探测；没有摘要的（例如刚开始探测前就点进来）补一次
        ensureCapabilitySummary(for: config)

        useButton.title = store.activeID == id ? "✓ 当前使用" : "设为当前"
        setStatus(savedKey != nil ? "已保存 API Key" : "未保存 API Key", warning: false)
        showDetail(animated: animate)
    }

    private func clearForm() {
        selectedID = nil
        [nameField, urlField, modelField, keyField, tempField, topPField,
         maxTokensField, contextLengthField, timeoutField]
            .forEach { $0.stringValue = "" }
        nameField.stringValue = "新模型"
        tempField.stringValue = "0.7"
        topPField.stringValue = "1.0"
        maxTokensField.stringValue = "2048"
        contextLengthField.stringValue = "8192"
        timeoutField.stringValue = "60"
        enabledCheck.state = .on
        // 丢弃上一个未保存草稿的探测结果，避免残留在字典里
        capabilitySummaries[draftID] = nil
        capabilityProbeTokens[draftID] = nil
        draftID = UUID()
        formCapabilityPrefs = [:]
        renderCapabilityStatus()
        keyField.placeholderString = "填写新配置的 API Key"
        currentSavedKey = nil
        savedKeyRevealed = false
        keyStateLabel.stringValue = "新配置：密钥随「保存」一并写入"
        keyStateLabel.textColor = .secondaryLabelColor
    }

    /// 已保存 Key 的常驻状态显示（脱敏），reveal=true 时在标签里看完整明文
    private func updateKeyStateLabel(reveal: Bool) {
        guard let key = currentSavedKey, !key.isEmpty else {
            keyStateLabel.stringValue = "未保存 API Key"
            keyStateLabel.textColor = .secondaryLabelColor
            return
        }
        if reveal {
            keyStateLabel.stringValue = "已保存：\(key)"
            keyStateLabel.textColor = .labelColor
        } else {
            keyStateLabel.stringValue = "已保存：\(key.prefix(6))…\(key.suffix(4))（点 👁 查看完整）"
            keyStateLabel.textColor = .secondaryLabelColor
        }
    }

    // MARK: - 子模型能力探测

    /// 表单当前对应的配置 id：已选配置用其 id，新建配置用稳定草稿 id
    private var currentFormID: UUID { selectedID ?? draftID }

    /// 对指定配置发起探测：先拉取该服务的全部子模型，再逐个探测（最多 3 个并发）。
    /// force=true 时忽略 30 分钟缓存重新请求；协议/地址/模型变化后由令牌丢弃旧结果。
    private func startCapabilityProbe(for config: ProviderConfig,
                                      apiKey: String?,
                                      force: Bool,
                                      refetchModels: Bool = true) {
        let token = UUID()
        capabilityProbeTokens[config.id] = token

        var summary = capabilitySummaries[config.id]
            ?? ConfigCapabilitySummary(models: [], reports: [:], error: nil, isProbing: false)
        summary.isProbing = true
        capabilitySummaries[config.id] = summary
        if currentFormID == config.id { renderCapabilityStatus() }
        tableView.reloadData()

        let typedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey: String? = (typedKey?.isEmpty == false)
            ? typedKey
            : keychain.get(for: config.keychainAccount)

        Task { [weak self] in
            guard let self else { return }

            var models = summary.models
            var listError: String?
            if models.isEmpty || refetchModels {
                if let list = await self.router.modelList(for: config, apiKey: effectiveKey),
                   !list.isEmpty {
                    models = list
                } else {
                    listError = "模型列表获取失败，只探测了默认模型"
                }
            }

            // 默认模型永远排第一，去重保序
            var ordered: [String] = []
            var seen = Set<String>()
            for raw in [config.model] + models {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name).inserted else { continue }
                ordered.append(name)
            }

            // 模型列表一拿到就先写入摘要：探针还在跑时，用户也能打开子模型面板查看进度
            await MainActor.run {
                guard self.capabilityProbeTokens[config.id] == token else { return }
                var current = self.capabilitySummaries[config.id]
                    ?? ConfigCapabilitySummary(models: [], reports: [:],
                                               error: nil, isProbing: true)
                current.models = ordered
                current.error = listError
                current.isProbing = true
                self.capabilitySummaries[config.id] = current
                if self.currentFormID == config.id { self.renderCapabilityStatus() }
                self.tableView.reloadData()
            }

            var reports: [String: ModelCapabilityReport] = [:]
            await withTaskGroup(of: (String, ModelCapabilityReport).self) { group in
                let limit = 3
                var next = 0
                while next < min(limit, ordered.count) {
                    let model = ordered[next]
                    next += 1
                    group.addTask {
                        (model, await ModelCapabilityProbe.shared.probe(
                            protocolType: config.protocolType,
                            baseURL: config.baseURL,
                            model: model,
                            apiKey: effectiveKey,
                            timeout: config.timeout,
                            force: force))
                    }
                }
                for await (model, report) in group {
                    reports[model] = report
                    if next < ordered.count {
                        let nextModel = ordered[next]
                        next += 1
                        group.addTask {
                            (nextModel, await ModelCapabilityProbe.shared.probe(
                                protocolType: config.protocolType,
                                baseURL: config.baseURL,
                                model: nextModel,
                                apiKey: effectiveKey,
                                timeout: config.timeout,
                                force: force))
                        }
                    }
                }
            }

            await MainActor.run {
                // 输入变了 / 重新发起探测：旧结果直接丢弃，但仍要恢复提示文案
                guard self.capabilityProbeTokens[config.id] == token else {
                    self.restoreHintIfAllProbesFinished()
                    return
                }
                self.capabilityProbeTokens[config.id] = nil
                self.capabilitySummaries[config.id] = ConfigCapabilitySummary(
                    models: ordered, reports: reports, error: listError, isProbing: false)
                if self.currentFormID == config.id {
                    // 新出现的子模型用配置级开关兜底，避免被当成“未开启”
                    for model in ordered where self.formCapabilityPrefs[model] == nil {
                        self.formCapabilityPrefs[model] = config.capabilityPrefs(for: model)
                    }
                    self.renderCapabilityStatus()
                }
                self.tableView.reloadData()
                self.restoreHintIfAllProbesFinished()
            }
        }
    }

    /// 选中配置时如果没有摘要就补探测；已有摘要（含在途）直接复用
    private func ensureCapabilitySummary(for config: ProviderConfig) {
        if capabilitySummaries[config.id] != nil { return }
        startCapabilityProbe(for: config, apiKey: nil, force: false)
    }

    /// 表单上的「探测全部」：用当前输入（含刚输入的 Key）强制重探全部子模型
    @objc private func probeAllCapabilities() {
        guard let config = configFromForm() else { return }
        let typed = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        startCapabilityProbe(for: config, apiKey: typed.isEmpty ? nil : typed,
                             force: true, refetchModels: true)
        setStatus("正在探测「\(config.name)」的子模型能力…", warning: false)
    }

    /// 打开子模型能力面板：逐模型展示探测结果，只有支持项能勾选
    @objc private func manageSubModels() {
        guard let config = configFromForm() else { return }
        let typed = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty ? keychain.get(for: config.keychainAccount) : typed

        // 模型列表还没拿到就打开面板，只能看到默认模型；等列表回来再打开
        if let summary = capabilitySummaries[config.id],
           summary.isProbing, summary.models.isEmpty {
            setStatus("正在获取子模型列表，请稍后点「子模型能力…」", warning: false)
            return
        }
        if capabilitySummaries[config.id] == nil {
            startCapabilityProbe(for: config, apiKey: key, force: false, refetchModels: true)
            setStatus("正在获取子模型列表，请稍后点「子模型能力…」", warning: false)
            return
        }

        let summary = capabilitySummaries[config.id]
        let models = (summary?.models.isEmpty == false) ? (summary?.models ?? []) : [config.model]
        let reports = summary?.reports ?? [:]

        var prefs = formCapabilityPrefs
        for model in models where prefs[model] == nil {
            prefs[model] = config.capabilityPrefs(for: model)
        }

        let sheet = ModelCapabilitySheetController(
            config: config,
            models: models,
            reports: reports,
            prefs: prefs,
            apiKey: key,
            onReport: { [weak self] model, report in
                self?.recordCapabilityReport(report, for: config, model: model)
            },
            onCommit: { [weak self] updated in
                guard let self else { return }
                self.formCapabilityPrefs.merge(updated) { _, new in new }
                self.modelSheet = nil
                self.renderCapabilityStatus()
                self.setStatus("子模型能力已更新，点「保存」写入配置", warning: false)
            })
        modelSheet = sheet
        guard let window else { return }
        sheet.present(asSheetFor: window)
    }

    /// 子模型面板探测完一个模型：写入摘要并刷新列表徽标
    private func recordCapabilityReport(_ report: ModelCapabilityReport,
                                        for config: ProviderConfig,
                                        model: String) {
        var summary = capabilitySummaries[config.id]
            ?? ConfigCapabilitySummary(models: [], reports: [:], error: nil, isProbing: false)
        if !summary.models.contains(model) { summary.models.append(model) }
        summary.reports[model] = report
        capabilitySummaries[config.id] = summary
        tableView.reloadData()
        if currentFormID == config.id { renderCapabilityStatus() }
    }

    /// 能力行状态文案：只描述当前表单选中的模型，并带子模型总数
    private func renderCapabilityStatus() {
        let id = currentFormID
        let model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let protocolType: ProviderProtocol = protocolPopup.indexOfSelectedItem == 0
            ? .ollama : .openAICompatible
        let summary = capabilitySummaries[id]

        let probing = summary?.isProbing == true
        let hasEndpoint = !url.isEmpty && !model.isEmpty
        capabilityButton.isEnabled = !probing && hasEndpoint
        capabilityButton.title = probing ? "探测中…" : "探测全部"
        // 模型列表拿到后，即使探测还在进行也允许打开面板查看逐模型进度
        manageButton.isEnabled = hasEndpoint
            && !(probing && (summary?.models.isEmpty ?? true))

        guard hasEndpoint else {
            capabilityStatusLabel.stringValue = "填写地址和模型后可探测"
            capabilityStatusLabel.textColor = .secondaryLabelColor
            return
        }
        if probing {
            let count = summary?.models.count ?? 0
            capabilityStatusLabel.stringValue = count > 0
                ? "正在探测 \(count) 个子模型…"
                : "正在获取子模型列表…"
            capabilityStatusLabel.textColor = .secondaryLabelColor
            return
        }

        let report = summary?.reports[model]
            ?? ModelCapabilityProbe.shared.cachedReport(protocolType: protocolType,
                                                        baseURL: url,
                                                        model: model)
        if let report {
            var parts: [String] = []
            if report.images == .supported { parts.append("图片 ✓") }
            if report.files == .supported { parts.append("文件 ✓") }
            if report.images == .unknown { parts.append("图片未确认") }
            if report.files == .unknown { parts.append("文件未确认") }
            if parts.isEmpty { parts.append("无图片/文件能力") }
            let total = summary?.models.count ?? 1
            capabilityStatusLabel.stringValue =
                parts.joined(separator: " · ") + (total > 1 ? " · 共 \(total) 个子模型" : "")
            capabilityStatusLabel.textColor =
                (report.images == .unknown || report.files == .unknown)
                ? .systemOrange : .secondaryLabelColor
            return
        }
        if let error = summary?.error {
            capabilityStatusLabel.stringValue = error
        } else {
            capabilityStatusLabel.stringValue = "尚未探测，点「探测全部」"
        }
        capabilityStatusLabel.textColor = .secondaryLabelColor
    }

    /// 协议 / 地址 / 模型变化后旧结论失效，必须重新探测才能选择
    @objc private func capabilityInputChanged() {
        invalidateCapability()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField,
              field === urlField || field === modelField else { return }
        invalidateCapability()
    }

    private func invalidateCapability() {
        // 输入变了：丢弃该配置的旧摘要，避免把上一个地址/模型的结论显示出来
        let id = currentFormID
        capabilityProbeTokens[id] = nil
        capabilitySummaries[id] = nil
        renderCapabilityStatus()
        tableView.reloadData()
    }

    /// 打开设置时后台探测全部配置的子模型，列表右侧直接标出图片/文件能力
    private func probeAllConfigsInBackground() {
        let snapshot = configs
        guard !snapshot.isEmpty else {
            hintLabel.stringValue = "不配置时默认使用内置 Ollama"
            return
        }
        hintLabel.stringValue = "正在探测 \(snapshot.count) 个服务的子模型能力…"
        let keys = Dictionary(uniqueKeysWithValues: snapshot.map {
            ($0.id, keychain.get(for: $0.keychainAccount))
        })
        for config in snapshot {
            startCapabilityProbe(for: config,
                                 apiKey: keys[config.id] ?? nil,
                                 force: false,
                                 refetchModels: true)
        }
    }

    /// 全部配置都不再探测时恢复左侧提示
    private func restoreHintIfAllProbesFinished() {
        let stillProbing = configs.contains {
            capabilitySummaries[$0.id]?.isProbing == true
                || capabilityProbeTokens[$0.id] != nil
        }
        if !stillProbing {
            hintLabel.stringValue = "不配置时默认使用内置 Ollama"
        }
    }

    /// 保存前合并：表单里的按模型偏好 + 所有已知子模型的探测结论。
    /// 探测明确不支持的项强制关闭；支持/未确认保留用户选择。
    private func mergedCapabilityPrefs(for config: ProviderConfig) -> [String: ModelCapabilityPrefs] {
        var merged = config.modelCapabilityPrefs
        let old = configs.first(where: { $0.id == config.id })

        func basePrefs(_ model: String) -> ModelCapabilityPrefs {
            if let prefs = merged[model] { return prefs }
            if let prefs = old?.modelCapabilityPrefs[model] { return prefs }
            return ModelCapabilityPrefs(supportsImages: old?.supportsImages ?? false,
                                        supportsFiles: old?.supportsFiles ?? false)
        }

        var models = Set(merged.keys)
        models.insert(config.model)
        if let summary = capabilitySummaries[config.id] {
            models.formUnion(summary.models)
        }

        for model in models {
            var prefs = basePrefs(model)
            // 摘要优先；摘要失效（例如刚改过模型名）时用全局缓存兜底，
            // 保证明确不支持的能力不会因为旧勾选又被写回配置
            let report = capabilitySummaries[config.id]?.reports[model]
                ?? ModelCapabilityProbe.shared.cachedReport(
                    protocolType: config.protocolType,
                    baseURL: config.baseURL,
                    model: model)
            if let report {
                if report.images == .unsupported { prefs.supportsImages = false }
                if report.files == .unsupported { prefs.supportsFiles = false }
            }
            merged[model] = prefs
        }
        return merged
    }

    // MARK: - 详情面板显隐与切换过渡

    /// 调整窗口宽度（保持水平居中）
    private func setWindowWidth(_ w: CGFloat, animated: Bool) {
        guard let win = window, abs(win.frame.width - w) > 0.5 else { return }
        var f = win.frame
        f.origin.x += (win.frame.width - w) / 2
        f.size.width = w
        if animated {
            win.setFrame(f, display: true, animate: true)
        } else {
            win.setFrame(f, display: true)
        }
    }

    /// 显示右侧详情；已显示时先淡出再淡入，形成切换列表项时的过渡效果
    private func showDetail(animated: Bool) {
        setWindowWidth(expandedWidth, animated: animated)
        if !animated {
            detailContainer.alphaValue = 1
            detailContainer.isHidden = false
            return
        }
        if detailContainer.isHidden {
            // 首次出现：淡入
            detailContainer.alphaValue = 0
            detailContainer.isHidden = false
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                detailContainer.animator().alphaValue = 1
            })
        } else {
            // 切换配置：淡出 → 填好新内容 → 淡入
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.1
                detailContainer.animator().alphaValue = 0
            }, completionHandler: {
                self.detailContainer.isHidden = false
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.2
                    self.detailContainer.animator().alphaValue = 1
                })
            })
        }
    }

    private func hideDetail(animated: Bool = true) {
        setWindowWidth(compactWidth, animated: animated)
        guard !detailContainer.isHidden else { return }
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                detailContainer.animator().alphaValue = 0
            }, completionHandler: { self.detailContainer.isHidden = true })
        } else {
            detailContainer.alphaValue = 0
            detailContainer.isHidden = true
        }
    }

    /// 再次点击已选中的行：详情已展开则收起（取消选中+缩窗），收起状态则重新展开
    private func toggleDetail() {
        if detailContainer.isHidden {
            if let id = selectedID ?? configs.first?.id {
                selectRow(id: id, animate: true)
            }
        } else {
            tableView.deselectAll(nil)
            selectedID = nil
            hideDetail(animated: true)
        }
    }

    private func setStatus(_ text: String, warning: Bool) {
        statusLabel.stringValue = text
        statusLabel.textColor = warning ? .systemOrange : .secondaryLabelColor
    }

    // MARK: - NSTableView

    /// 列表徽标用：该配置的子模型列表 + 已探测到的结论（摘要优先，其次查缓存）
    private func knownModelsAndReports(for config: ProviderConfig)
        -> (models: [String], reports: [ModelCapabilityReport]) {
        let summary = capabilitySummaries[config.id]
        var models = summary?.models ?? []
        if !models.contains(config.model) { models.insert(config.model, at: 0) }
        let reports = models.compactMap { model in
            summary?.reports[model]
                ?? ModelCapabilityProbe.shared.cachedReport(protocolType: config.protocolType,
                                                            baseURL: config.baseURL,
                                                            model: model)
        }
        return (models, reports)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { configs.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let config = configs[row]
        let cell = NSTableCellView()
        let hasKey = keychain.get(for: config.keychainAccount) != nil
        let isActive = store.activeID == config.id

        let text = NSTextField(labelWithString: config.enabled ? config.name : "\(config.name)（已停用）")
        text.font = .systemFont(ofSize: 12)
        text.textColor = config.enabled ? .labelColor : .secondaryLabelColor
        cell.addSubview(text)
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = text

        // 右侧图标从外往里排：钥匙（已存 Key）→ 对勾（当前使用）→ 文字
        var rightAnchor: NSLayoutXAxisAnchor = cell.trailingAnchor
        var rightConst: CGFloat = -6

        if hasKey {
            let keyIcon = NSImageView(image: NSImage(systemSymbolName: "key.fill",
                                                      accessibilityDescription: "已保存 API Key")!)
            keyIcon.contentTintColor = .secondaryLabelColor
            cell.addSubview(keyIcon)
            keyIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                keyIcon.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                keyIcon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                keyIcon.widthAnchor.constraint(equalToConstant: 14),
                keyIcon.heightAnchor.constraint(equalToConstant: 14)
            ])
            rightAnchor = keyIcon.leadingAnchor
            rightConst = -4
        }

        if isActive {
            // 用独立强引用持有，避免 ImageView 因 unowned 属性被立即释放
            let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill",
                                                   accessibilityDescription: "当前使用")!)
            cell.addSubview(check)
            check.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                check.trailingAnchor.constraint(equalTo: rightAnchor, constant: rightConst),
                check.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                check.widthAnchor.constraint(equalToConstant: 16),
                check.heightAnchor.constraint(equalToConstant: 16)
            ])
            rightAnchor = check.leadingAnchor
            rightConst = -4
        }

        // 能力徽标：按该服务下所有子模型的探测结果统计（图片 → 文件 → 钥匙 → 对勾）
        let known = knownModelsAndReports(for: config)
        let imageCount = known.reports.filter { $0.images == .supported }.count
        let fileCount = known.reports.filter { $0.files == .supported }.count
        let probedCount = known.reports.count
        func addCapabilityBadge(symbol: String, tip: String, color: NSColor) {
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol,
                                                   accessibilityDescription: tip)!)
            icon.contentTintColor = color
            icon.toolTip = tip
            cell.addSubview(icon)
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.trailingAnchor.constraint(equalTo: rightAnchor, constant: rightConst),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 13),
                icon.heightAnchor.constraint(equalToConstant: 13)
            ])
            rightAnchor = icon.leadingAnchor
            rightConst = -4
        }
        if fileCount > 0 {
            addCapabilityBadge(symbol: "doc.text.fill",
                               tip: "已检测：\(fileCount)/\(probedCount) 个子模型支持文件",
                               color: .systemBlue)
        }
        if imageCount > 0 {
            addCapabilityBadge(symbol: "photo.fill",
                               tip: "已检测：\(imageCount)/\(probedCount) 个子模型支持图片",
                               color: .systemGreen)
        }

        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: rightAnchor, constant: rightConst)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < configs.count else { return }
        // 程序化选中（selectRow 内部 selectRowIndexes）不重复触发，避免动画叠加
        guard configs[row].id != selectedID else { return }
        selectRow(id: configs[row].id, animate: true)
    }

    // MARK: - 动作

    /// 通知聊天窗口「模型配置变了」：保存 / 删除 / 设为当前 / 恢复默认 都要发，
    /// 否则下拉框会一直显示缓存的旧模型列表
    private func notifyProviderChanged() {
        NotificationCenter.default.post(name: .ollamaFloatProviderChanged, object: nil)
    }

    @objc private func addConfig() {
        // 只清空表单进入"新增待保存"状态，不落盘：
        // 避免产生未经 ConfigValidator 校验的空配置写入 providers.json
        clearForm()
        showDetail(animated: true)
        setStatus("填写表单后点「保存」创建配置，未保存不会写入", warning: false)
    }

    @objc private func removeConfig() {
        guard let id = selectedID,
              let target = configs.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "删除配置「\(target.name)」？"
        alert.informativeText = "同时会删除已保存的 API Key，此操作不可恢复。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        configs.removeAll { $0.id == id }
        let saved = store.saveAll(configs)
        var keyDeleteError: String?
        do {
            try keychain.delete(for: target.keychainAccount)
        } catch {
            keyDeleteError = error.localizedDescription
        }
        if store.activeID == id { store.activeID = nil }
        capabilitySummaries[id] = nil
        capabilityProbeTokens[id] = nil
        selectedID = nil
        formCapabilityPrefs = [:]
        loadConfigs(animate: true)
        notifyProviderChanged()
        if !saved {
            setStatus("配置已删除，但写盘失败：请检查磁盘空间和权限", warning: true)
        } else if let keyDeleteError = keyDeleteError {
            setStatus("配置已删除，但 API Key 删除失败：\(keyDeleteError)", warning: true)
        } else {
            setStatus("已删除配置", warning: false)
        }
    }

    /// 从表单构造配置；返回 nil 表示表单有错误（已显示提示）
    private func configFromForm() -> ProviderConfig? {
        // 新建配置用稳定草稿 id，保证「探测 → 保存」落在同一个配置上
        let id = selectedID ?? draftID
        let modelName = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefs = formCapabilityPrefs[modelName]
            ?? configs.first(where: { $0.id == id })?.capabilityPrefs(for: modelName)
            ?? ModelCapabilityPrefs()
        var prefsMap = formCapabilityPrefs
        if !modelName.isEmpty { prefsMap[modelName] = prefs }
        let config = ProviderConfig(
            id: id,
            name: nameField.stringValue,
            protocolType: protocolPopup.indexOfSelectedItem == 0 ? .ollama : .openAICompatible,
            baseURL: urlField.stringValue,
            model: modelName,
            temperature: Double(tempField.stringValue) ?? 0.7,
            topP: Double(topPField.stringValue) ?? 1.0,
            maxTokens: Int(maxTokensField.stringValue) ?? 2048,
            contextLength: Int(contextLengthField.stringValue) ?? 8192,
            timeout: TimeInterval(timeoutField.stringValue) ?? 60,
            enabled: enabledCheck.state == .on,
            supportsImages: prefs.supportsImages,
            supportsFiles: prefs.supportsFiles,
            modelCapabilityPrefs: prefsMap
        )
        do {
            try ConfigValidator.validate(config)
        } catch {
            setStatus(error.localizedDescription, warning: true)
            return nil
        }
        return config
    }

    @objc private func saveConfig() {
        guard var config = configFromForm() else { return }
        // 数值字段非法时给出提示而非悄悄用默认值
        if Double(tempField.stringValue) == nil || Double(topPField.stringValue) == nil ||
           Int(maxTokensField.stringValue) == nil || Int(contextLengthField.stringValue) == nil ||
           TimeInterval(timeoutField.stringValue) == nil {
            setStatus("参数必须是合法数字", warning: true)
            return
        }

        // 保存前合并探测结论：明确不支持的能力一律关闭（按子模型）
        let merged = mergedCapabilityPrefs(for: config)
        config.modelCapabilityPrefs = merged
        if let defaultPrefs = merged[config.model] {
            config.supportsImages = defaultPrefs.supportsImages
            config.supportsFiles = defaultPrefs.supportsFiles
        }
        // 表单同步为最终值：否则界面仍显示合并前被强制关闭的勾选，下一次保存又会带回来
        formCapabilityPrefs = merged
        renderCapabilityStatus()

        var updated = configs
        if let index = updated.firstIndex(where: { $0.id == config.id }) {
            updated[index] = config
        } else {
            updated.append(config)
        }
        let saved = store.saveAll(updated)
        guard saved else {
            setStatus("配置保存失败：请检查磁盘空间和权限", warning: true)
            return
        }
        configs = updated
        // 停用了当前正在使用的配置：立即回退到内置 Ollama，避免请求继续指向已停用服务
        let disabledActive = !config.enabled && store.activeID == config.id
        if disabledActive { store.activeID = nil }

        // 密钥：输入了才写；留空保持原值
        let newKey = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !newKey.isEmpty {
            do {
                try keychain.set(newKey, for: config.keychainAccount)
                // 密钥变了，旧探测结论（可能是 401 导致的 unknown）不能再复用
                ModelCapabilityProbe.shared.clearCache()
                capabilitySummaries[config.id] = nil
                capabilityProbeTokens[config.id] = nil
            } catch {
                setStatus("配置已保存，但 API Key 保存失败：\(error.localizedDescription)", warning: true)
                selectedID = config.id
                loadConfigs(animate: true)
                notifyProviderChanged()
                return
            }
        }

        selectedID = config.id
        loadConfigs(animate: true)
        // 名称/地址/模型名/参数可能变了：让聊天窗口立刻刷新，不等列表缓存过期
        notifyProviderChanged()
        let wroteKey = !newKey.isEmpty
        let savedText = wroteKey ? "已保存「\(config.name)」（含 API Key）"
                                 : "已保存「\(config.name)」（API Key 保持原值）"
        setStatus(disabledActive ? "\(savedText)，已停用（当前使用内置 Ollama）" : savedText,
                  warning: false)
    }

    @objc private func testConnection() {
        guard let config = configFromForm() else { return }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? keychain.get(for: config.keychainAccount)
            : keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        setStatus("正在测试连接…", warning: false)

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let models = try await self.router.testConnection(config, apiKey: key)
                await MainActor.run {
                    let preview = models.prefix(5).joined(separator: "、")
                    self.setStatus("连接成功，发现 \(models.count) 个模型：\(preview)", warning: false)
                }
            } catch {
                await MainActor.run {
                    self.setStatus("测试失败：\(error.localizedDescription)", warning: true)
                }
            }
        }
    }

    @objc private func useAsCurrent() {
        guard let id = selectedID,
              let config = configs.first(where: { $0.id == id }) else {
            setStatus("请先选择或保存一个配置", warning: true)
            return
        }
        guard config.enabled else {
            setStatus("该配置已停用，请先勾选「启用此配置」再设为当前", warning: true)
            return
        }
        store.activeID = id
        loadConfigs(animate: true)
        notifyProviderChanged()
        setStatus("已切换为「\(config.name)」", warning: false)
    }

    @objc private func clearActive() {
        store.activeID = nil
        loadConfigs(animate: true)
        notifyProviderChanged()
        setStatus("已恢复内置 Ollama", warning: false)
    }

    /// 小眼睛：切换两处显示——输入框（新输入的 Key）圆点/明文，状态标签（已保存的 Key）脱敏/明文。
    /// 刻意不抢焦点（makeFirstResponder 会触发系统"密码自动填充"弹窗并清空预填内容）。
    @objc private func toggleKeyVisibility() {
        guard let cell = keyField.cell as? NSSecureTextFieldCell else { return }
        cell.echosBullets.toggle()
        keyField.needsDisplay = true
        savedKeyRevealed.toggle()
        updateKeyStateLabel(reveal: savedKeyRevealed)
    }
}

extension Notification.Name {
    static let ollamaFloatProviderChanged = Notification.Name("ollamafloat.providerChanged")
}
