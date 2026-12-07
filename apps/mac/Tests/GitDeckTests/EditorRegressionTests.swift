import AppKit
import CodeEditTextView
import GitDeckCore
import XCTest
@testable import GitDeck

final class EditorRegressionTests: XCTestCase {
    @MainActor
    func testUncommittedBlamePopoverHasUsableWidth() throws {
        _ = NSApplication.shared
        let popover = InlineBlamePopoverView(commit: nil, onShowInLog: { _ in }, onCopy: { _ in })
        let size = popover.fittingSize
        XCTAssertEqual(size.width, 460, accuracy: 1)
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertLessThan(size.height, 200)
    }

    @MainActor
    func testCommittedBlamePopoverKeepsWidthAfterLoadingMessage() {
        _ = NSApplication.shared
        let commit = BlameCommit(hash: "1234567890", authorName: "Author", authorEmail: "author@example.com",
                                 authorTime: 1_700_000_000, summary: "Summary", isUncommitted: false)
        let popover = InlineBlamePopoverView(commit: commit, onShowInLog: { _ in }, onCopy: { _ in })
        XCTAssertEqual(popover.fittingSize.width, 460, accuracy: 1)
        popover.setMessage(String(repeating: "Long commit message. ", count: 100))
        XCTAssertEqual(popover.fittingSize.width, 460, accuracy: 1)
        XCTAssertLessThan(popover.fittingSize.height, 500)
    }

    @MainActor
    func testStaleSelectionOffsetsDoNotIndexPastTextStorage() {
        _ = NSApplication.shared
        let storage = NSTextStorage(string: "A😀bc\n")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 200))
        let layout = TextLayoutManager(textStorage: storage, lineHeightMultiplier: 1,
                                       wrapLines: false, textView: view, delegate: nil)
        let oldLength = layout.lineStorage.length
        XCTAssertEqual(oldLength, ("A😀bc\n" as NSString).length)
        layout.layoutLines(in: view.bounds)
        XCTAssertNotNil(layout.rectForOffset(1))
        XCTAssertNotNil(layout.rectForOffset(2)) // second UTF-16 unit of the emoji
        XCTAssertNotNil(layout.rectForOffset(oldLength - 2))
        // Simulate an edit arriving before the line layout is updated.
        storage.replaceCharacters(in: NSRange(location: 1, length: oldLength - 1), with: "")
        XCTAssertNil(layout.rectForOffset(-1))
        XCTAssertNil(layout.rectForOffset(1))
        XCTAssertNil(layout.rectForOffset(oldLength - 1))
        XCTAssertNil(layout.rectForOffset(oldLength + 1))
    }
}
