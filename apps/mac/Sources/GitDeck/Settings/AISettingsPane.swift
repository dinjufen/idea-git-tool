import AppKit
import GitDeckCore

/// 设置 > AI 评审：模型服务、API Key（钥匙串）、评审语言与敏感文件规则。
final class AISettingsPane: NSViewController, NSComboBoxDelegate, NSTextViewDelegate {
    private let providerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keyField = NSSecureTextField()
    private let deleteKeyButton = NSButton(title: tr("ai.settings.deleteKey"), target: nil, action: nil)
    private let baseURLField = NSTextField()
    private let switchProfileButton = NSButton(title: tr("ai.settings.switchProfile"), target: nil, action: nil)
    private let modelBox = NSComboBox()
    private let effortPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let maxTokensField = NSTextField()
    private let toolsCheckbox = NSButton(checkboxWithTitle: tr("ai.settings.tools"), target: nil, action: nil)
    private let queryModelsButton = NSButton(title: tr("ai.settings.queryModels"), target: nil, action: nil)
    private let testButton = NSButton(title: tr("ai.settings.test"), target: nil, action: nil)
    private let testStatus = NSTextField.label("", font: Theme.smallFont, color: Theme.secondaryText)
    private let languagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let commitPromptView = NSTextView()
    private let patternsView = NSTextView()
    private let grid = NSGridView()
    private var effortRow: NSGridRow?
    private var toolsRow: NSGridRow?
    private var testTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?

    private let backendPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let cliPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let cliRefreshButton = NSButton(title: tr("ai.settings.cli.refresh"), target: nil, action: nil)
    private let cliPathField = NSTextField()
    private let cliStatus = NSTextField.label("", font: Theme.smallFont, color: Theme.secondaryText)
    private let writeCheckbox = NSButton(checkboxWithTitle: tr("ai.settings.writePermission"), target: nil, action: nil)
    private var httpRows: [NSGridRow] = []
    private var cliRows: [NSGridRow] = []
    private var detectedClis: [DetectedAiCli] = []
    private var detectTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var detectGeneration: UInt64 = 0
    private var resolveGeneration: UInt64 = 0

    /// 本次进程内成功探测到的 CLI，再次打开设置时直接显示，避免再等一轮探测。
    private static var cachedDetectedClis: [DetectedAiCli]?

    private var provider: AISettings.Provider {
        AISettings.Provider.allCases[max(0, providerPopup.indexOfSelectedItem)]
    }

    init() {
        super.init(nibName: nil, bundle: nil)
        title = tr("ai.settings.title")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        buildLayout()
        applyBackendVisibility()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        load()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        commitFields()
        savePatterns()
        detectTask?.cancel()
        resolveTask?.cancel()
    }

    // MARK: - 布局

    private func buildLayout() {
        let content = view

        backendPopup.addItems(withTitles: [tr("ai.settings.reviewBackend.http"), tr("ai.settings.reviewBackend.cli")])
        backendPopup.target = self
        backendPopup.action = #selector(backendChanged)

        providerPopup.addItems(withTitles: AISettings.Provider.allCases.map(\.title))
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)

        cliRefreshButton.bezelStyle = .push
        cliRefreshButton.controlSize = .small
        cliRefreshButton.target = self
        cliRefreshButton.action = #selector(refreshClis)
        cliPopup.target = self
        cliPopup.action = #selector(cliChanged)
        cliPathField.placeholderString = tr("ai.settings.cli.path.placeholder")
        cliPathField.delegate = self
        writeCheckbox.target = self
        writeCheckbox.action = #selector(writePermissionChanged)
        cliStatus.lineBreakMode = .byTruncatingTail

        keyField.placeholderString = tr("ai.settings.key.placeholder")
        keyField.delegate = self
        deleteKeyButton.bezelStyle = .push
        deleteKeyButton.controlSize = .small
        deleteKeyButton.target = self
        deleteKeyButton.action = #selector(deleteKey)
        let keyRow = NSStackView(views: [keyField, deleteKeyButton])
        keyRow.spacing = 6

        baseURLField.delegate = self
        switchProfileButton.target = self
        switchProfileButton.action = #selector(switchProfile)
        switchProfileButton.controlSize = .small
        let baseURLRow = NSStackView(views: [baseURLField, switchProfileButton])
        baseURLRow.spacing = 6
        modelBox.delegate = self
        modelBox.completes = true
        modelBox.numberOfVisibleItems = 6
        modelBox.target = self
        modelBox.action = #selector(modelChanged)
        queryModelsButton.bezelStyle = .push
        queryModelsButton.controlSize = .regular
        queryModelsButton.target = self
        queryModelsButton.action = #selector(queryModels)
        effortPopup.addItems(withTitles: AISettings.efforts)
        effortPopup.target = self
        effortPopup.action = #selector(effortChanged)
        maxTokensField.delegate = self
        maxTokensField.formatter = {
            let f = NumberFormatter()
            f.minimum = 1_024
            f.maximum = 128_000
            f.allowsFloats = false
            return f
        }()
        toolsCheckbox.target = self
        toolsCheckbox.action = #selector(toolsChanged)

        testButton.bezelStyle = .push
        testButton.target = self
        testButton.action = #selector(testConnection)
        testStatus.lineBreakMode = .byTruncatingTail
        let testRow = NSStackView(views: [testButton, testStatus])
        testRow.spacing = 8

        languagePopup.addItems(withTitles: AISettings.Language.allCases.map(\.title))
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)

        func editor(_ textView: NSTextView, height: CGFloat) -> NSScrollView {
            textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.isRichText = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.delegate = self
            textView.textContainerInset = NSSize(width: 4, height: 4)
            textView.autoresizingMask = [.width]
            let scroll = NSScrollView()
            scroll.documentView = textView
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
            return scroll
        }
        let commitPromptScroll = editor(commitPromptView, height: 60)
        commitPromptView.setAccessibilityLabel(tr("ai.settings.commitPrompt"))
        commitPromptView.toolTip = tr("ai.settings.commitPrompt.hint")
        let patternsScroll = editor(patternsView, height: 110)
        let resetPatterns = NSButton(title: tr("ai.settings.patterns.reset"), target: self, action: #selector(resetPatterns))
        resetPatterns.bezelStyle = .push
        resetPatterns.controlSize = .small
        let patternsHint = NSTextField.label(tr("ai.settings.patterns.hint"), font: Theme.smallFont, color: Theme.secondaryText)
        patternsHint.lineBreakMode = .byWordWrapping
        patternsHint.preferredMaxLayoutWidth = 440
        let patternsColumn = NSStackView(views: [patternsScroll, patternsHint, resetPatterns])
        patternsColumn.orientation = .vertical
        patternsColumn.alignment = .leading
        patternsColumn.spacing = 6
        patternsScroll.widthAnchor.constraint(equalTo: patternsColumn.widthAnchor).isActive = true

        let rulesHint = NSTextField.label(tr("ai.settings.rules.hint"), font: Theme.smallFont, color: Theme.secondaryText)
        rulesHint.lineBreakMode = .byWordWrapping
        rulesHint.preferredMaxLayoutWidth = 440
        let privacyHint = NSTextField.label(tr("ai.settings.privacy.hint"), font: Theme.smallFont, color: Theme.secondaryText)
        privacyHint.lineBreakMode = .byWordWrapping
        privacyHint.preferredMaxLayoutWidth = 440

        func label(_ key: String) -> NSTextField {
            let l = NSTextField.label(tr(key))
            l.alignment = .right
            return l
        }
        let modelRow = NSStackView(views: [modelBox, queryModelsButton])
        modelRow.spacing = 8
        let cliRow = NSStackView(views: [cliPopup, cliRefreshButton])
        cliRow.spacing = 8
        let writeHint = NSTextField.label(tr("ai.settings.writePermission.hint"), font: Theme.smallFont, color: Theme.secondaryText)
        writeHint.lineBreakMode = .byWordWrapping
        writeHint.preferredMaxLayoutWidth = 440
        let rows: [[NSView]] = [
            [label("ai.settings.reviewBackend"), backendPopup],
            [label("ai.settings.provider"), providerPopup],
            [label("ai.settings.key"), keyRow],
            [label("ai.settings.baseURL"), baseURLRow],
            [label("ai.settings.model"), modelRow],
            [label("ai.settings.effort"), effortPopup],
            [NSGridCell.emptyContentView, toolsCheckbox],
            [label("ai.settings.maxTokens"), maxTokensField],
            [NSGridCell.emptyContentView, testRow],
            [NSGridCell.emptyContentView, privacyHint],
            [label("ai.settings.cli"), cliRow],
            [label("ai.settings.cli.path"), cliPathField],
            [NSGridCell.emptyContentView, cliStatus],
            [NSGridCell.emptyContentView, writeCheckbox],
            [NSGridCell.emptyContentView, writeHint],
            [label("ai.settings.language"), languagePopup],
            [label("ai.settings.commitPrompt"), commitPromptScroll],
            [label("ai.settings.patterns"), patternsColumn],
            [NSGridCell.emptyContentView, rulesHint],
        ]
        for row in rows { grid.addRow(with: row) }
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 450
        grid.rowAlignment = .firstBaseline
        // 0 backend; 1-9 HTTP; 10-14 CLI; 15 language; 16 commit prompt; 17 patterns; 18 rules
        effortRow = grid.row(at: 5)
        toolsRow = grid.row(at: 6)
        httpRows = (1...9).map { grid.row(at: $0) }
        cliRows = (10...14).map { grid.row(at: $0) }
        grid.row(at: 9).bottomPadding = 8
        for index in 16...17 {
            grid.row(at: index).rowAlignment = .none
            grid.cell(atColumnIndex: 0, rowIndex: index).yPlacement = .top
        }
        grid.cell(for: commitPromptScroll)?.xPlacement = .leading
        commitPromptScroll.widthAnchor.constraint(equalTo: patternsScroll.widthAnchor).isActive = true
        for field in [keyField, baseURLField, maxTokensField, cliPathField] as [NSView] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        }
        modelBox.widthAnchor.constraint(equalToConstant: 240).isActive = true

        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        // Bottom is optional: if the window is taller than the visible rows,
        // leftover space stays below the form instead of stretching mid-grid gaps.
        let bottom = grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        bottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
            bottom,
        ])
    }

    // MARK: - 数据

    private func load() {
        backendPopup.selectItem(at: AISettings.reviewUsesCli ? 1 : 0)
        providerPopup.selectItem(at: AISettings.Provider.allCases.firstIndex(of: AISettings.provider) ?? 0)
        loadProvider()
        loadCliSettings()
        applyBackendVisibility()
        languagePopup.selectItem(at: AISettings.Language.allCases.firstIndex(of: AISettings.language) ?? 0)
        commitPromptView.string = AISettings.commitMessagePrompt
        patternsView.string = AISettings.sensitivePatterns.joined(separator: "\n")
    }

    private func loadProvider() {
        let provider = self.provider
        keyField.stringValue = ""
        applyKeyPresence(AISettings.hasStoredKey(provider))
        refreshKeyPresence(provider)
        baseURLField.stringValue = AISettings.baseURL(provider)
        baseURLField.placeholderString = provider.defaultBaseURL
        let alternate = AISettings.alternateBaseURL(provider)
        switchProfileButton.isHidden = alternate == nil
        switchProfileButton.toolTip = alternate
        modelBox.removeAllItems()
        modelBox.addItems(withObjectValues: provider.suggestedModels)
        modelBox.stringValue = AISettings.model(provider)
        modelBox.placeholderString = provider.suggestedModels.first ?? tr("ai.settings.model.placeholder")
        effortPopup.selectItem(withTitle: AISettings.effort)
        maxTokensField.integerValue = AISettings.maxTokens(provider)
        toolsCheckbox.state = AISettings.supportsTools(provider) ? .on : .off
        effortRow?.isHidden = provider != .anthropic
        toolsRow?.isHidden = provider.kind != .openAiCompatible
        testStatus.stringValue = ""
        if !AISettings.reviewUsesCli { refitPane() }
    }

    private func applyKeyPresence(_ hasKey: Bool) {
        keyField.placeholderString = tr(hasKey ? "ai.settings.key.saved" : "ai.settings.key.placeholder")
        deleteKeyButton.isEnabled = hasKey
    }

    /// 钥匙串探测可能耗时数秒，放到后台，避免卡住 tab 切换。
    private func refreshKeyPresence(_ provider: AISettings.Provider) {
        presenceTask?.cancel()
        let account = AISettings.account(provider)
        presenceTask = Task.detached { [weak self] in
            let present = Keychain.probeContains(account)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let current = Keychain.cachedContains(account) ?? present
                guard AISettings.account(self.provider) == account else { return }
                AISettings.recordStoredKey(provider, present: current)
                self.applyKeyPresence(current)
            }
        }
    }

    /// 输入框尚未结束编辑时（例如直接点击“测试连接”）也写入设置。
    @discardableResult
    private func commitFields() -> Bool {
        let provider = AISettings.provider
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = key.isEmpty || AISettings.setAPIKey(provider, key)
        if !key.isEmpty {
            if saved {
                keyField.stringValue = ""
                applyKeyPresence(true)
            } else {
                showTestResult(tr("ai.settings.key.saveFailed"), ok: false)
            }
        }
        if baseURLField.stringValue != AISettings.baseURL(provider) {
            AISettings.setBaseURL(provider, baseURLField.stringValue)
        }
        if modelBox.stringValue != AISettings.model(provider) {
            AISettings.setModel(provider, modelBox.stringValue)
        }
        if maxTokensField.integerValue > 0, maxTokensField.integerValue != AISettings.maxTokens(provider) {
            AISettings.setMaxTokens(provider, maxTokensField.integerValue)
        }
        if cliPathField.stringValue != AISettings.cliExecutable {
            AISettings.cliExecutable = cliPathField.stringValue
        }
        return saved
    }

    private func savePatterns() {
        let patterns = patternsView.string
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if patterns != AISettings.sensitivePatterns { AISettings.sensitivePatterns = patterns }
    }

    // MARK: - 动作

    @objc private func providerChanged() {
        guard commitFields() else {
            providerPopup.selectItem(withTitle: AISettings.provider.title)
            return
        }
        AISettings.provider = provider
        loadProvider()
    }

    @objc private func switchProfile() {
        guard commitFields() else { return }
        AISettings.switchOpenAIAccount()
        loadProvider()
    }

    @objc private func deleteKey() {
        guard AISettings.setAPIKey(provider, nil) else {
            showTestResult(tr("ai.settings.key.deleteFailed"), ok: false)
            return
        }
        loadProvider()
    }

    @objc private func modelChanged() { commitFields() }
    @objc private func effortChanged() { AISettings.effort = effortPopup.titleOfSelectedItem ?? "high" }
    @objc private func toolsChanged() { AISettings.setSupportsTools(provider, toolsCheckbox.state == .on) }

    @objc private func backendChanged() {
        commitFields()
        AISettings.reviewUsesCli = backendPopup.indexOfSelectedItem == 1
        applyBackendVisibility()
        if AISettings.reviewUsesCli { startCliDetection(force: false) }
    }

    @objc private func cliChanged() {
        let index = cliPopup.indexOfSelectedItem
        if index >= 0, index < detectedClis.count {
            AISettings.cliId = detectedClis[index].id
            updateCliStatus()
        }
    }

    @objc private func refreshClis() {
        startCliDetection(force: true)
    }

    /// 探测必须离开主线程。`force` 为 false 时先用进程缓存，打开设置或切到 CLI 都不会卡住。
    private func startCliDetection(force: Bool) {
        if !force, let cached = Self.cachedDetectedClis {
            applyDetectedClis(cached)
            return
        }
        detectGeneration += 1
        let generation = detectGeneration
        cliRefreshButton.isEnabled = false
        if detectedClis.isEmpty {
            showDetectingPlaceholder()
        }
        detectTask?.cancel()
        detectTask = Task.detached { [weak self] in
            let clis = detectAiClis()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, generation == self.detectGeneration else { return }
                Self.cachedDetectedClis = clis
                self.cliRefreshButton.isEnabled = true
                self.applyDetectedClis(clis)
            }
        }
    }

    private func showDetectingPlaceholder() {
        cliPopup.removeAllItems()
        cliPopup.addItem(withTitle: tr("ai.settings.cli.detecting"))
        cliPopup.isEnabled = false
        cliStatus.stringValue = ""
        cliStatus.toolTip = nil
    }

    private func applyDetectedClis(_ clis: [DetectedAiCli]) {
        detectedClis = clis
        cliPopup.removeAllItems()
        if detectedClis.isEmpty {
            cliPopup.addItem(withTitle: tr("ai.settings.cli.none"))
            cliPopup.isEnabled = false
        } else {
            cliPopup.isEnabled = true
            cliPopup.addItems(withTitles: detectedClis.map { cli in
                if let version = cli.version, !version.isEmpty {
                    return "\(cli.displayName)  (\(version))"
                }
                return cli.displayName
            })
            if let index = detectedClis.firstIndex(where: { $0.id == AISettings.cliId }) {
                cliPopup.selectItem(at: index)
            } else {
                cliPopup.selectItem(at: 0)
                AISettings.cliId = detectedClis[0].id
            }
        }
        updateCliStatus()
        refitPane()
    }

    @objc private func writePermissionChanged() {
        AISettings.cliWritePermission = writeCheckbox.state == .on
    }

    private func loadCliSettings() {
        cliPathField.stringValue = AISettings.cliExecutable
        writeCheckbox.state = AISettings.cliWritePermission ? .on : .off
        startCliDetection(force: false)
    }

    private func applyBackendVisibility() {
        let cli = AISettings.reviewUsesCli
        httpRows.forEach { $0.isHidden = cli }
        cliRows.forEach { $0.isHidden = !cli }
        if !cli {
            effortRow?.isHidden = provider != .anthropic
            toolsRow?.isHidden = provider.kind != .openAiCompatible
        }
        // Hidden rows collapse; size the pane from the grid so a currently
        // tall window does not lock preferredContentSize to the old frame.
        refitPane()
    }

    /// 按当前可见行的 grid 高度调整，避免 `view.fittingSize` 被窗口现有高度卡住。
    private func refitPane() {
        UIFonts.apply(to: view)
        view.layoutSubtreeIfNeeded()
        grid.layoutSubtreeIfNeeded()
        let size = grid.fittingSize
        preferredContentSize = NSSize(width: size.width + 40, height: size.height + 40)
        if let window = view.window, window.isVisible {
            window.setContentSize(preferredContentSize)
        }
    }

    private func updateCliStatus() {
        resolveGeneration += 1
        let generation = resolveGeneration
        let executable = cliPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = AISettings.cliId
        resolveTask?.cancel()
        resolveTask = Task.detached { [weak self] in
            let result = Result { try resolveAiCli(id: id, executable: executable) }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, generation == self.resolveGeneration else { return }
                switch result {
                case let .success(cli):
                    self.cliStatus.stringValue = tr("ai.settings.cli.found", cli.displayName, cli.path)
                    self.cliStatus.textColor = LineStatusColors.added
                    self.cliStatus.toolTip = cli.path
                case let .failure(error):
                    self.cliStatus.stringValue = errorMessage(error)
                    self.cliStatus.textColor = Theme.FileStatus.conflict
                    self.cliStatus.toolTip = self.cliStatus.stringValue
                }
                self.refitPane()
            }
        }
    }

    @objc private func languageChanged() {
        AISettings.language = AISettings.Language.allCases[max(0, languagePopup.indexOfSelectedItem)]
    }

    @objc private func resetPatterns() {
        patternsView.string = defaultSensitivePatterns().joined(separator: "\n")
        savePatterns()
    }


    private func requestKey(allowKeylessLocal: Bool) -> String? {
        guard commitFields() else { return nil }
        if let key = AISettings.apiKey(provider), !key.isEmpty { return key }
        if allowKeylessLocal && AISettings.isLocal(AISettings.baseURL(provider)) { return "" }
        showTestResult(tr("ai.settings.key.required"), ok: false)
        return nil
    }

    @objc private func queryModels() {
        guard let key = requestKey(allowKeylessLocal: false) else { return }
        let provider = self.provider
        let account = AISettings.account(provider)
        let baseURL = AISettings.baseURL(provider)
        queryModelsButton.isEnabled = false
        testStatus.textColor = Theme.secondaryText
        testStatus.stringValue = tr("ai.settings.queryModels.running")
        testTask?.cancel()
        testTask = Task {
            let result = await Task.detached {
                Result { try listAiModels(kind: provider.kind, baseUrl: baseURL, apiKey: key) }
            }.value
            self.queryModelsButton.isEnabled = true
            guard AISettings.account(self.provider) == account else { return }
            switch result {
            case .success(let models):
                self.applyQueriedModels(models, provider: provider)
            case let .failure(error):
                self.showTestResult(errorMessage(error), ok: false)
            }
        }
    }

    private func applyQueriedModels(_ models: [AiModelInfo], provider: AISettings.Provider) {
        guard !models.isEmpty else {
            showTestResult(tr("ai.settings.queryModels.empty"), ok: false)
            return
        }
        modelBox.removeAllItems()
        modelBox.addItems(withObjectValues: models.map(\.id))
        let current = AISettings.model(provider)
        if models.contains(where: { $0.id == current }) {
            modelBox.stringValue = current
        } else if modelBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelBox.stringValue = models[0].id
            AISettings.setModel(provider, models[0].id)
        }
        let selectedId = modelBox.stringValue
        let info = models.first(where: { $0.id == selectedId }) ?? models[0]
        let suggested = min(info.maxOutputTokens ?? defaultAiMaxTokens(kind: provider.kind), 128_000)
        let currentTokens: UInt32? = maxTokensField.integerValue > 0 ? UInt32(clamping: maxTokensField.integerValue) : nil
        let next = shouldAutofillAiMaxTokens(kind: provider.kind, current: currentTokens, suggested: suggested)
        if Int(next) != maxTokensField.integerValue {
            maxTokensField.integerValue = Int(next)
            AISettings.setMaxTokens(provider, Int(next))
        }
        showTestResult(tr("ai.settings.queryModels.ok", models.count), ok: true)
    }

    @objc private func testConnection() {
        guard let key = requestKey(allowKeylessLocal: true) else { return }
        testTask?.cancel()
        let provider = self.provider
        let account = AISettings.account(provider)
        let config = AISettings.config(provider, effort: "low")
        guard !config.model.isEmpty else {
            showTestResult(tr("ai.error.noModel"), ok: false)
            return
        }
        testButton.isEnabled = false
        testStatus.textColor = Theme.secondaryText
        testStatus.stringValue = tr("ai.settings.test.running")
        testTask = Task {
            let result = await Task.detached { Result { try testAiConnection(config: config, apiKey: key) } }.value
            self.testButton.isEnabled = true
            guard AISettings.account(self.provider) == account else { return }
            switch result {
            case .success:
                self.showTestResult(tr("ai.settings.test.ok", config.model), ok: true)
            case let .failure(error):
                self.showTestResult(errorMessage(error), ok: false)
            }
        }
    }

    private func showTestResult(_ text: String, ok: Bool) {
        testStatus.stringValue = text
        testStatus.toolTip = text
        testStatus.textColor = ok ? LineStatusColors.added : Theme.FileStatus.conflict
    }

    // MARK: - 代理

    func controlTextDidEndEditing(_ obj: Notification) { commitFields() }

    func textDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextView === commitPromptView,
           commitPromptView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitPromptView.string = AISettings.commitMessagePrompt
        }
    }

    func textDidChange(_ notification: Notification) {
        if notification.object as? NSTextView === commitPromptView {
            AISettings.commitMessagePrompt = commitPromptView.string
        } else {
            savePatterns()
        }
    }
}
