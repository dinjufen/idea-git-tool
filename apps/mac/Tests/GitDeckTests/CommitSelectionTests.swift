import AppKit
import GitDeckCore
import XCTest
@testable import GitDeck

final class CommitSelectionTests: XCTestCase {
    @MainActor
    func testGroupCheckboxSelectsFromOffOrMixedAndClearsFromOn() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "--quiet", folder.path]
        try git.run()
        git.waitUntilExit()
        XCTAssertEqual(git.terminationStatus, 0)
        for name in ["a.txt", "b.txt"] {
            try Data(name.utf8).write(to: folder.appendingPathComponent(name))
        }

        let model = ProjectModel(repository: try Repository.open(path: folder.path))
        let panel = CommitToolWindow(workspace: Workspace(primary: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = panel
        model.refresh()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while model.isRefreshing && clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(model.lastError)

        func findView<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
            if let match = root as? T { return match }
            for child in root.subviews {
                if let match = findView(type, in: child) { return match }
            }
            return nil
        }
        let outline = try XCTUnwrap(findView(NSOutlineView.self, in: panel))
        func checkbox(for item: Any) throws -> NSButton {
            let row = outline.row(forItem: item)
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
            return try XCTUnwrap(findView(NSButton.self, in: cell))
        }
        let group = try XCTUnwrap((0..<outline.numberOfRows)
            .compactMap { outline.item(atRow: $0) as? CommitToolWindow.Group }.first { $0.kind == .unversioned })
        XCTAssertEqual(panel.includedPaths, [])
        try checkbox(for: group).performClick(nil)
        XCTAssertEqual(panel.includedPaths, ["a.txt", "b.txt"])
        try checkbox(for: group).performClick(nil)
        XCTAssertEqual(panel.includedPaths, [])
        outline.expandItem(group)
        let file = try XCTUnwrap(outline.child(0, ofItem: group))
        try checkbox(for: file).performClick(nil)
        XCTAssertEqual(panel.includedPaths, ["a.txt"])
        XCTAssertEqual(try checkbox(for: group).state, .mixed)
        try checkbox(for: group).performClick(nil)
        XCTAssertEqual(panel.includedPaths, ["a.txt", "b.txt"])
    }
}
