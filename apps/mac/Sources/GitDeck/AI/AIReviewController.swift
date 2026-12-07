import AppKit
import GitDeckCore

/// 一个项目的 AI 评审：启动与取消评审、接收核心的进度事件、首次使用确认、提交前检查与生成提交信息。
/// AI Review 工具窗口与编辑器标记都观察它。
@MainActor
final class AIReviewController {
    enum Phase: Equatable {
        case idle, running, finished, failed, cancelled
    }

    struct Activity {
        let symbol: String
        let text: String
    }

    enum Readiness {
        case readyHttp(AiProviderConfig, String)
        case readyCli(AiCliConfig, String)
        /// 提交前检查时用户选择跳过评审。
        case skip
        case cancelled
    }

    let model: ProjectModel
    weak var window: NSWindow?
    /// 显示 AI Review 工具窗口。
    var onReveal: (() -> Void)?

    private(set) var phase: Phase = .idle
    private(set) var title = ""
    private(set) var files: [String] = []
    private(set) var excluded: [String] = []
    private(set) var truncated = false
    private(set) var activities: [Activity] = []
    /// 当前一轮模型输出的正文（Agent 的说明文字）。
    private(set) var narration = ""
    private(set) var result: ReviewResult?
    private(set) var errorText: String?
    private(set) var usage: (input: UInt64, output: UInt64) = (0, 0)
    private(set) var turn: UInt32 = 0
    private(set) var modelName = ""
    /// 已应用建议的发现（按 `result.findings` 下标）。
    private(set) var applied: Set<Int> = []

    private var scope: ReviewScope?
    private var task: AiTask?
    private var generation = 0
    private var completion: ((ReviewResult?) -> Void)?
    private var observers: [UUID: @MainActor () -> Void] = [:]

    init(model: ProjectModel) {
        self.model = model
    }

    func observe(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) { observers[id] = nil }

    private func notify() {
        for handler in observers.values { handler() }
    }

    /// 正在或最近一次评审的仓库（多仓库项目中可能是嵌套仓库）；发现中的路径相对该仓库。
    private(set) var reviewedModel: ProjectModel?
    /// 正在评审的仓库（未开始过评审时为主仓库）。
    var target: ProjectModel { reviewedModel ?? model }
    /// 多仓库项目：评审标题中带上仓库名。
    weak var workspace: Workspace?

    var isRunning: Bool { phase == .running }
    var canRerun: Bool { scope != nil && !isRunning }

    /// 评审的是工作区（本地改动，或与当前 HEAD 相同且没有本地改动的修订）：发现可以在编辑器中标记、直接应用建议。
    func isWorkingTreeResult(for path: String) -> Bool {
        guard let result else { return false }
        guard let revision = result.revision else { return true }
        let head = target.status.branch.oid ?? ""
        let matchesHead = revision == "HEAD" || (!head.isEmpty && head.hasPrefix(revision)) || (!revision.isEmpty && revision.hasPrefix(head))
        return matchesHead && !target.status.changes.contains { $0.path == path }
    }

    /// 工作区文件上的发现（下标与发现），用于编辑器标记；`repository` 为文件所属的仓库。
    func workingTreeFindings(for path: String, in repository: ProjectModel? = nil) -> [(index: Int, finding: ReviewFinding)] {
        guard (repository ?? model) === target, let result, isWorkingTreeResult(for: path) else { return [] }
        return result.findings.enumerated().filter { $0.element.file == path }.map { ($0.offset, $0.element) }
    }

    // MARK: - 准备：配置与授权

    /// 检查是否已配置模型服务或本机 CLI，并在本项目首次发送代码前请用户确认。
    func prepare(allowSkip: Bool = false) -> Readiness {
        if AISettings.reviewUsesCli {
            return prepareCli(allowSkip: allowSkip)
        }
        return prepareHttp(allowSkip: allowSkip)
    }

    /// 生成提交信息等仍走 HTTP 模型服务。
    func prepareHttp(allowSkip: Bool = false) -> Readiness {
        guard let (config, apiKey) = AISettings.current() else {
            return notConfigured(allowSkip: allowSkip)
        }
        let project = model.rootURL.path
        if !AISettings.hasConsent(project: project, config: config) {
            let alert = AppAlert()
            alert.messageText = tr("ai.consent.title", AISettings.host(config.baseUrl))
            alert.informativeText = tr("ai.consent.message", model.projectName, AISettings.host(config.baseUrl))
            alert.addButton(withTitle: tr("ai.consent.allow"))
            alert.addButton(withTitle: tr("common.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return .cancelled }
            AISettings.grantConsent(project: project, config: config)
        }
        return .readyHttp(config, apiKey)
    }

    private func prepareCli(allowSkip: Bool) -> Readiness {
        do {
            let detected = try resolveAiCli(id: AISettings.cliId, executable: AISettings.cliExecutable)
            let project = model.rootURL.path
            if !AISettings.hasConsent(project: project, cliId: detected.id) {
                let name = detected.displayName
                let alert = AppAlert()
                alert.messageText = tr("ai.consent.cli.title", name)
                alert.informativeText = tr("ai.consent.cli.message", model.projectName, name)
                alert.addButton(withTitle: tr("ai.consent.allow"))
                alert.addButton(withTitle: tr("common.cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return .cancelled }
                AISettings.grantConsent(project: project, cliId: detected.id)
            }
            return .readyCli(AISettings.cliConfig(), detected.displayName)
        } catch {
            let alert = AppAlert()
            alert.messageText = tr("ai.notConfigured.cli.title")
            alert.informativeText = errorMessage(error)
            alert.addButton(withTitle: tr("ai.notConfigured.open"))
            if allowSkip { alert.addButton(withTitle: tr("ai.precommit.commitAnyway")) }
            alert.addButton(withTitle: tr("common.cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                SettingsWindowController.shared.show(.ai)
                return .cancelled
            case .alertSecondButtonReturn where allowSkip:
                return .skip
            default:
                return .cancelled
            }
        }
    }

    private func notConfigured(allowSkip: Bool) -> Readiness {
        let alert = AppAlert()
        alert.messageText = tr("ai.notConfigured.title")
        alert.informativeText = tr("ai.notConfigured.message")
        alert.addButton(withTitle: tr("ai.notConfigured.open"))
        if allowSkip { alert.addButton(withTitle: tr("ai.precommit.commitAnyway")) }
        alert.addButton(withTitle: tr("common.cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            SettingsWindowController.shared.show(.ai)
            return .cancelled
        case .alertSecondButtonReturn where allowSkip:
            return .skip
        default:
            return .cancelled
        }
    }

    // MARK: - 评审

    /// 多仓库项目中评审其他仓库时，标题前加上仓库名。
    private func titled(_ title: String, _ repository: ProjectModel) -> String {
        guard let workspace, workspace.isMultiRoot else { return title }
        return "\(workspace.displayName(of: repository)): \(title)"
    }

    func reviewLocalChanges(paths: [String], in repository: ProjectModel? = nil) {
        let owner = repository ?? model
        let count = paths.isEmpty ? owner.status.changes.count : paths.count
        start(scope: .localChanges(paths: paths), title: titled(tr("ai.scope.local", "\(count)"), owner), in: owner)
    }

    func reviewCommits(_ hashes: [String], subject: String?, in repository: ProjectModel? = nil) {
        let owner = repository ?? model
        let title = hashes.count == 1
            ? tr("ai.scope.commit", String(hashes[0].prefix(8)), subject ?? "")
            : tr("ai.scope.commits", "\(hashes.count)")
        start(scope: .commits(hashes: hashes), title: titled(title, owner), in: owner)
    }

    func reviewBranch(against base: String, in repository: ProjectModel? = nil) {
        let owner = repository ?? model
        let head = owner.status.branch.head ?? "HEAD"
        start(scope: .branchCompare(base: base, head: "HEAD"), title: titled(tr("ai.scope.branch", head, base), owner), in: owner)
    }

    func rerun() {
        guard let scope, !isRunning else { return }
        start(scope: scope, title: title, in: target)
    }

    /// 开始评审；`completion` 在结束时调用（失败或取消时参数为 `nil`）。
    func start(scope: ReviewScope, title: String, in repository: ProjectModel? = nil, allowSkip: Bool = false, completion: ((ReviewResult?) -> Void)? = nil) {
        guard !isRunning else {
            onReveal?()
            return
        }
        enum Backend {
            case http(AiProviderConfig, String)
            case cli(AiCliConfig, String)
        }
        let backend: Backend
        switch prepare(allowSkip: allowSkip) {
        case let .readyHttp(c, k): backend = .http(c, k)
        case let .readyCli(c, name): backend = .cli(c, name)
        case .skip:
            completion?(ReviewResult(summary: "", findings: [], revision: nil, turns: 0, inputTokens: 0, outputTokens: 0, incomplete: true))
            return
        case .cancelled:
            completion?(nil)
            return
        }
        generation += 1
        let current = generation
        self.scope = scope
        self.title = title
        self.completion = completion
        phase = .running
        files = []
        excluded = []
        truncated = false
        activities = []
        narration = ""
        result = nil
        errorText = nil
        usage = (0, 0)
        turn = 0
        applied = []
        switch backend {
        case let .http(config, _): modelName = config.model
        case let .cli(_, name): modelName = name
        }
        onReveal?()
        notify()

        let options = ReviewOptions(
            language: AISettings.language.promptName,
            sensitivePatterns: AISettings.sensitivePatterns,
            maxTurns: 0,
            tokenBudget: 0
        )
        // 回调来自核心的后台线程：按顺序转到主线程处理，丢弃旧评审的事件。
        let listener = ReviewListenerBridge { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(event, generation: current) }
            }
        }
        reviewedModel = repository ?? model
        switch backend {
        case let .http(config, apiKey):
            task = target.repository.startAiReview(config: config, apiKey: apiKey, scope: scope, options: options, listener: listener)
        case let .cli(cli, _):
            task = target.repository.startAiCliReview(cli: cli, scope: scope, options: options, listener: listener)
        }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        // 不等待后台线程结束：立即显示已取消，之后到达的事件被丢弃。
        generation += 1
        phase = .cancelled
        task = nil
        finish(nil)
    }

    func clear() {
        guard !isRunning else { return }
        phase = .idle
        scope = nil
        result = nil
        activities = []
        narration = ""
        errorText = nil
        notify()
    }

    func markApplied(_ index: Int) {
        applied.insert(index)
        notify()
    }

    private func handle(_ event: ReviewEvent, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case let .started(files, excluded, truncated):
            self.files = files
            self.excluded = excluded
            self.truncated = truncated
            activities.append(Activity(symbol: "doc.text.magnifyingglass", text: tr("ai.activity.files", "\(files.count)")))
            if !excluded.isEmpty {
                activities.append(Activity(symbol: "lock", text: tr("ai.activity.excluded", excluded.joined(separator: ", "))))
            }
            if truncated {
                activities.append(Activity(symbol: "scissors", text: tr("ai.activity.truncated")))
            }
        case let .thinking(turn):
            self.turn = turn
            flushNarration()
        case let .text(text):
            narration += text
        case let .toolCall(name, detail):
            // 模型在调用工具前写的说明排在工具调用之前。
            flushNarration()
            activities.append(Activity(symbol: Self.symbol(forTool: name), text: "\(Self.title(forTool: name))  \(detail)"))
        case let .usage(input, output):
            usage = (input, output)
        case let .finished(result):
            self.result = result
            phase = .finished
            task = nil
            finish(result)
        case let .failed(error):
            task = nil
            if case .AiCancelled = error {
                phase = .cancelled
            } else {
                phase = .failed
                errorText = errorMessage(error)
            }
            finish(nil)
        }
        notify()
    }

    private func flushNarration() {
        let text = narration.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { activities.append(Activity(symbol: "text.bubble", text: text)) }
        narration = ""
    }

    private func finish(_ result: ReviewResult?) {
        let completion = self.completion
        self.completion = nil
        if let result {
            let problems = result.findings.count
            model.post(problems == 0 ? tr("ai.done.none") : tr("ai.done.some", "\(problems)"))
        } else if phase == .failed {
            model.post(tr("ai.failed"), isError: true)
        }
        notify()
        completion?(result)
    }

    static func symbol(forTool name: String) -> String {
        switch name {
        case "read_file": "doc.text"
        case "list_directory": "folder"
        case "search_code": "magnifyingglass"
        case "git_log": "clock.arrow.circlepath"
        case "git_blame": "person.text.rectangle"
        case "write_file": "square.and.pencil"
        default: "wrench"
        }
    }

    static func title(forTool name: String) -> String {
        switch name {
        case "read_file": tr("ai.tool.readFile")
        case "list_directory": tr("ai.tool.listDirectory")
        case "search_code": tr("ai.tool.search")
        case "git_log": tr("ai.tool.log")
        case "git_blame": tr("ai.tool.blame")
        case "write_file": tr("ai.tool.writeFile")
        default: name
        }
    }

    // MARK: - 提交前检查

    /// 提交前评审选中的改动；返回是否继续提交。发现错误或警告时询问用户。
    func reviewBeforeCommit(paths: [String]) async -> Bool {
        let result: ReviewResult? = await withCheckedContinuation { continuation in
            start(scope: .localChanges(paths: paths), title: tr("ai.scope.local", "\(paths.count)"), allowSkip: true) { result in
                continuation.resume(returning: result)
            }
        }
        guard let result else {
            // 失败或取消：失败时询问是否仍然提交。
            guard phase == .failed else { return false }
            let alert = AppAlert()
            alert.messageText = tr("ai.precommit.failed")
            alert.informativeText = errorText ?? ""
            alert.addButton(withTitle: tr("ai.precommit.commitAnyway"))
            alert.addButton(withTitle: tr("common.cancel"))
            return alert.runModal() == .alertFirstButtonReturn
        }
        let problems = result.findings.filter { $0.severity != .suggestion }.count
        guard problems > 0 else { return true }
        let alert = AppAlert()
        alert.messageText = tr("ai.precommit.problems", "\(problems)")
        alert.informativeText = tr("ai.precommit.problems.message")
        alert.addButton(withTitle: tr("ai.precommit.review"))
        alert.addButton(withTitle: tr("ai.precommit.commitAnyway"))
        alert.addButton(withTitle: tr("common.cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            onReveal?()
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    // MARK: - 生成提交信息

    private var messageTask: AiTask?

    var isGeneratingMessage: Bool { messageTask != nil }

    /// 根据选中文件生成提交信息；取消或失败时返回 `nil`（失败会提示）。
    func generateCommitMessage(paths: [String]) async -> String? {
        if let messageTask {
            messageTask.cancel()
            self.messageTask = nil
            return nil
        }
        guard case let .readyHttp(config, apiKey) = prepareHttp() else { return nil }
        let task = AiTask()
        messageTask = task
        let repository = model.repository
        let options = CommitMessageOptions(
            language: AISettings.language.promptName,
            sensitivePatterns: AISettings.sensitivePatterns,
            presetPrompt: AISettings.commitMessagePrompt
        )
        let result = await Task.detached {
            Result {
                try repository.generateCommitMessageWithOptions(
                    config: config, apiKey: apiKey, paths: paths, options: options, task: task
                )
            }
        }.value
        guard messageTask === task else { return nil }
        messageTask = nil
        switch result {
        case let .success(message):
            return message
        case let .failure(error):
            if case CoreError.AiCancelled = error { return nil }
            let alert = AppAlert()
            alert.alertStyle = .warning
            alert.messageText = tr("ai.message.failed")
            alert.informativeText = errorMessage(error)
            if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
            return nil
        }
    }
}

/// 把核心的回调接口转成闭包。
final class ReviewListenerBridge: ReviewListener, @unchecked Sendable {
    private let handler: @Sendable (ReviewEvent) -> Void

    init(_ handler: @escaping @Sendable (ReviewEvent) -> Void) {
        self.handler = handler
    }

    func onEvent(event: ReviewEvent) { handler(event) }
}
