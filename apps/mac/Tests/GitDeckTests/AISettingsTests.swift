import AppKit
import GitDeckCore
import XCTest
@testable import GitDeck

final class AISettingsTests: XCTestCase {
    @MainActor
    func testEditorDisplaysSavesAndRestoresTheCoreTemplate() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let key = "ai.commitMessagePrompt"
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.removeObject(forKey: key)

        let pane = AISettingsPane()
        let view = pane.view
        pane.viewWillAppear()
        func promptEditor(in root: NSView) -> NSTextView? {
            if let editor = root as? NSTextView, editor.accessibilityLabel() == tr("ai.settings.commitPrompt") {
                return editor
            }
            for child in root.subviews {
                if let editor = promptEditor(in: child) { return editor }
            }
            return nil
        }
        let editor = try XCTUnwrap(promptEditor(in: view))
        XCTAssertEqual(editor.string, defaultCommitMessagePrompt())
        let custom = "Use Conventional Commits.\nWrite the subject in {language}."
        editor.string = custom
        editor.didChangeText()
        pane.viewWillAppear()
        XCTAssertEqual(editor.string, custom)
        editor.string = "  \n"
        editor.didChangeText()
        pane.textDidEndEditing(Notification(name: NSText.didEndEditingNotification, object: editor))
        XCTAssertEqual(editor.string, defaultCommitMessagePrompt())
        XCTAssertEqual(AISettings.commitMessagePrompt, defaultCommitMessagePrompt())
    }

    @MainActor
    func testLegacyProfileKeepsBothAccountsAndTheirSettings() throws {
        let name = "GitDeckTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AISettings.migrateLegacyProfile(in: defaults)
        XCTAssertNil(defaults.object(forKey: "ai.openAICompatible.useLegacyAccount"))
        defaults.set("deepSeek", forKey: "ai.provider")
        defaults.set(true, forKey: "ai.hasStoredKey.deepSeek")
        defaults.set("https://other.example/v1", forKey: "ai.openAICompatible.baseURL")
        defaults.set("other-model", forKey: "ai.openAICompatible.model")
        defaults.set(false, forKey: "ai.deepSeek.tools")

        AISettings.migrateLegacyProfile(in: defaults)
        XCTAssertEqual(AISettings.Provider.allCases, [.anthropic, .openAICompatible])
        XCTAssertEqual(defaults.string(forKey: "ai.provider"), "openAICompatible")
        XCTAssertTrue(defaults.bool(forKey: "ai.openAICompatible.useLegacyAccount"))
        XCTAssertTrue(defaults.bool(forKey: "ai.hasStoredKey.deepSeek"))
        XCTAssertEqual(defaults.string(forKey: "ai.deepSeek.baseURL"), "https://api.deepseek.com")
        XCTAssertEqual(defaults.string(forKey: "ai.deepSeek.model"), "deepseek-flash")
        XCTAssertEqual(defaults.object(forKey: "ai.deepSeek.tools") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "ai.openAICompatible.baseURL"), "https://other.example/v1")
        XCTAssertEqual(defaults.string(forKey: "ai.openAICompatible.model"), "other-model")

        defaults.set(false, forKey: "ai.openAICompatible.useLegacyAccount")
        AISettings.migrateLegacyProfile(in: defaults)
        XCTAssertFalse(defaults.bool(forKey: "ai.openAICompatible.useLegacyAccount"))
    }
}
