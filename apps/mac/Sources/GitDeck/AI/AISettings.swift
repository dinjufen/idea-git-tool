import Foundation
import GitDeckCore

/// AI 评审设置（Settings > AI Review）。API Key 存在系统钥匙串，其余持久化在 UserDefaults。
@MainActor
enum AISettings {
    static let didChange = Notification.Name("AISettingsDidChange")

    enum Provider: String, CaseIterable {
        case anthropic
        case openAICompatible

        var kind: AiProviderKind {
            switch self {
            case .anthropic: .anthropic
            case .openAICompatible: .openAiCompatible
            }
        }

        var title: String {
            switch self {
            case .anthropic: tr("ai.provider.anthropic")
            case .openAICompatible: tr("ai.provider.openai")
            }
        }

        /// 模型输入框的候选项。
        var suggestedModels: [String] {
            switch self {
            case .anthropic: ["claude-opus-5-5", "claude-sonnet-5-5"]
            case .openAICompatible: []
            }
        }

        var defaultModel: String {
            suggestedModels.first ?? ""
        }

        var defaultBaseURL: String {
            defaultAiBaseUrl(kind: kind)
        }

        /// Claude 的思考内容也计入输出上限，需要留足空间。
        var defaultMaxTokens: Int {
            switch self {
            case .anthropic: 32_000
            case .openAICompatible: 8_192
            }
        }
    }

    /// 评审结果使用的语言。
    enum Language: String, CaseIterable {
        case auto
        case english
        case chinese

        var title: String {
            switch self {
            case .auto: tr("ai.language.auto")
            case .english: "English"
            case .chinese: "简体中文"
            }
        }

        /// 传给模型的语言名称。
        var promptName: String {
            switch self {
            case .english: "English"
            case .chinese: "Simplified Chinese"
            case .auto:
                Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "Simplified Chinese" : "English"
            }
        }
    }

    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    private static let legacyAccount = "deepSeek"
    private static let useLegacyAccount = "ai.openAICompatible.useLegacyAccount"

    private static let defaults: UserDefaults = {
        let defaults = UserDefaults.standard
        migrateLegacyProfile(in: defaults)
        return defaults
    }()

    // 旧版可能同时保存了两套配置，保留各自的设置和钥匙串账户。
    static func migrateLegacyProfile(in defaults: UserDefaults) {
        let wasSelected = defaults.string(forKey: "ai.provider") == legacyAccount
        guard wasSelected || defaults.object(forKey: useLegacyAccount) == nil else { return }
        let prefix = "ai.\(legacyAccount)."
        let fields = ["baseURL", "model", "maxTokens", "tools"]
        guard wasSelected || defaults.bool(forKey: "ai.hasStoredKey.\(legacyAccount)")
                || fields.contains(where: { defaults.object(forKey: prefix + $0) != nil }) else { return }
        if (defaults.string(forKey: prefix + "baseURL") ?? "").isEmpty {
            defaults.set("https://api.deepseek.com", forKey: prefix + "baseURL")
        }
        if defaults.object(forKey: prefix + "model") == nil {
            defaults.set("deepseek-flash", forKey: prefix + "model")
        }
        defaults.set(wasSelected, forKey: useLegacyAccount)
        if wasSelected {
            defaults.set(Provider.openAICompatible.rawValue, forKey: "ai.provider")
        }
    }

    static func account(_ provider: Provider) -> String {
        if provider == .openAICompatible, defaults.bool(forKey: useLegacyAccount) { return legacyAccount }
        return provider.rawValue
    }

    static func alternateBaseURL(_ provider: Provider) -> String? {
        guard provider == .openAICompatible,
              let previous = defaults.string(forKey: "ai.\(legacyAccount).baseURL") else { return nil }
        if account(provider) != legacyAccount { return previous.isEmpty ? provider.defaultBaseURL : previous }
        let url = defaults.string(forKey: "ai.\(provider.rawValue).baseURL") ?? ""
        return url.isEmpty ? provider.defaultBaseURL : url
    }

    static func switchOpenAIAccount() {
        defaults.set(!defaults.bool(forKey: useLegacyAccount), forKey: useLegacyAccount)
        post()
    }

    private static func key(_ provider: Provider, _ name: String) -> String { "ai.\(account(provider)).\(name)" }

    static var provider: Provider {
        get { defaults.string(forKey: "ai.provider").flatMap(Provider.init) ?? .anthropic }
        set { defaults.set(newValue.rawValue, forKey: "ai.provider"); post() }
    }

    static func baseURL(_ provider: Provider) -> String {
        let value = defaults.string(forKey: key(provider, "baseURL")) ?? ""
        return value.isEmpty ? provider.defaultBaseURL : value
    }

    static func setBaseURL(_ provider: Provider, _ value: String) {
        defaults.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: key(provider, "baseURL"))
        post()
    }

    static func model(_ provider: Provider) -> String {
        defaults.string(forKey: key(provider, "model")) ?? provider.defaultModel
    }

    static func setModel(_ provider: Provider, _ value: String) {
        defaults.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: key(provider, "model"))
        post()
    }

    static func maxTokens(_ provider: Provider) -> Int {
        let value = defaults.integer(forKey: key(provider, "maxTokens"))
        guard value > 0 else { return provider.defaultMaxTokens }
        return min(value, 128_000)
    }

    static func setMaxTokens(_ provider: Provider, _ value: Int) {
        defaults.set(min(max(value, 1), 128_000), forKey: key(provider, "maxTokens"))
        post()
    }

    /// 评审时的思考强度（Claude）。Opus 5.5 的服务端默认是 medium，评审显式使用 high。
    static var effort: String {
        get { defaults.string(forKey: "ai.anthropic.effort").flatMap { efforts.contains($0) ? $0 : nil } ?? "high" }
        set { defaults.set(newValue, forKey: "ai.anthropic.effort"); post() }
    }

    /// OpenAI 兼容模型是否支持工具调用；不支持时退化为单次调用。
    static func supportsTools(_ provider: Provider) -> Bool {
        defaults.object(forKey: key(provider, "tools")) as? Bool ?? true
    }

    static func setSupportsTools(_ provider: Provider, _ value: Bool) {
        defaults.set(value, forKey: key(provider, "tools"))
        post()
    }

    /// 代码评审走 HTTP 模型服务还是本机 CLI。
    static var reviewUsesCli: Bool {
        get { defaults.string(forKey: "ai.reviewBackend") == "cli" }
        set { defaults.set(newValue ? "cli" : "http", forKey: "ai.reviewBackend"); post() }
    }

    static var cliId: String {
        get {
            let value = defaults.string(forKey: "ai.cli.id") ?? "claude"
            return value.isEmpty ? "claude" : value
        }
        set { defaults.set(newValue, forKey: "ai.cli.id"); post() }
    }

    /// 可选的可执行文件路径；为空时使用探测结果。
    static var cliExecutable: String {
        get { defaults.string(forKey: "ai.cli.executable") ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ai.cli.executable"); post() }
    }

    /// CLI 写入类工具；默认关闭。
    static var cliWritePermission: Bool {
        get { defaults.object(forKey: "ai.cli.writePermission") as? Bool ?? defaultAiCliWritePermission() }
        set { defaults.set(newValue, forKey: "ai.cli.writePermission"); post() }
    }

    static func cliConfig() -> AiCliConfig {
        AiCliConfig(id: cliId, executable: cliExecutable, writePermission: cliWritePermission)
    }

    static var language: Language {
        get { defaults.string(forKey: "ai.language").flatMap(Language.init) ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: "ai.language"); post() }
    }

    static var commitMessagePrompt: String {
        get {
            let saved = defaults.string(forKey: "ai.commitMessagePrompt") ?? ""
            return saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultCommitMessagePrompt() : saved
        }
        set { defaults.set(newValue, forKey: "ai.commitMessagePrompt"); post() }
    }

    static var sensitivePatterns: [String] {
        get { defaults.stringArray(forKey: "ai.sensitivePatterns") ?? defaultSensitivePatterns() }
        set { defaults.set(newValue, forKey: "ai.sensitivePatterns"); post() }
    }

    /// 提交前运行 AI 评审（提交选项中的检查项）。
    static var reviewBeforeCommit: Bool {
        get { defaults.bool(forKey: "ai.reviewBeforeCommit") }
        set { defaults.set(newValue, forKey: "ai.reviewBeforeCommit") }
    }

    static func apiKey(_ provider: Provider, allowPrompt: Bool = true) -> String? {
        Keychain.read(account(provider), allowPrompt: allowPrompt)
    }

    /// 是否已有 Key：只读内存缓存和本地标记，不访问钥匙串，可在主线程调用。
    static func hasStoredKey(_ provider: Provider) -> Bool {
        if let cached = Keychain.cachedContains(account(provider)) { return cached }
        return defaults.bool(forKey: storedKeyFlag(provider))
    }

    static func recordStoredKey(_ provider: Provider, present: Bool) {
        defaults.set(present, forKey: storedKeyFlag(provider))
    }

    @discardableResult
    static func setAPIKey(_ provider: Provider, _ value: String?) -> Bool {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = Keychain.write(account(provider), trimmed)
        if ok {
            let present = !(trimmed ?? "").isEmpty
            defaults.set(present, forKey: storedKeyFlag(provider))
        }
        post()
        return ok
    }

    private static func storedKeyFlag(_ provider: Provider) -> String {
        "ai.hasStoredKey.\(account(provider))"
    }

    static func config(_ provider: Provider, effort: String? = nil) -> AiProviderConfig {
        AiProviderConfig(
            kind: provider.kind,
            baseUrl: baseURL(provider),
            model: model(provider),
            maxTokens: UInt32(clamping: maxTokens(provider)),
            supportsTools: provider == .anthropic || supportsTools(provider),
            effort: provider == .anthropic ? (effort ?? self.effort) : nil
        )
    }

    /// 当前服务商的配置与 API Key；未配置完整时为 `nil`（本地模型不需要 Key）。
    static func current() -> (config: AiProviderConfig, apiKey: String)? {
        let provider = self.provider
        let config = config(provider)
        let apiKey = apiKey(provider) ?? ""
        guard !config.model.isEmpty, !apiKey.isEmpty || isLocal(config.baseUrl) else { return nil }
        return (config, apiKey)
    }

    /// 服务运行在本机（Ollama、LM Studio 等）：代码不会离开本机，无需逐项目确认。
    static func isLocal(_ baseURL: String) -> Bool {
        guard let host = URL(string: baseURL)?.host()?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    static func host(_ baseURL: String) -> String {
        URL(string: baseURL)?.host() ?? baseURL
    }

    // MARK: - 项目授权

    /// 每个项目首次把代码发给某个服务前需要用户确认；记录“项目 → 已授权的服务”。
    private static let consentKey = "ai.consent"

    private static func consentIdentity(_ config: AiProviderConfig) -> String {
        "\(config.kind == .anthropic ? "anthropic" : "openai")@\(host(config.baseUrl))"
    }

    static func hasConsent(project: String, config: AiProviderConfig) -> Bool {
        if isLocal(config.baseUrl) { return true }
        let map = defaults.dictionary(forKey: consentKey) as? [String: [String]] ?? [:]
        return map[project]?.contains(consentIdentity(config)) == true
    }

    static func grantConsent(project: String, config: AiProviderConfig) {
        grantConsent(project: project, identity: consentIdentity(config))
    }

    static func hasConsent(project: String, cliId: String) -> Bool {
        let map = defaults.dictionary(forKey: consentKey) as? [String: [String]] ?? [:]
        return map[project]?.contains(consentIdentity(cliId: cliId)) == true
    }

    static func grantConsent(project: String, cliId: String) {
        grantConsent(project: project, identity: consentIdentity(cliId: cliId))
    }

    private static func consentIdentity(cliId: String) -> String { "cli:\(cliId)" }

    private static func grantConsent(project: String, identity: String) {
        var map = defaults.dictionary(forKey: consentKey) as? [String: [String]] ?? [:]
        var list = map[project] ?? []
        if !list.contains(identity) { list.append(identity) }
        map[project] = list
        defaults.set(map, forKey: consentKey)
    }

    private static func post() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
