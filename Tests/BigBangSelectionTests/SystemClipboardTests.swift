import AppKit
import XCTest
@testable import BigBangSelection

final class SystemClipboardTests: XCTestCase {
    @MainActor func testEditorMetadataGraceFollowsFocusedInputNotApplication() {
        for marker in ["inputarea", "native-edit-context", "ime-text-area"] {
            XCTAssertTrue(AXSelection.isEditorInput(classes: [marker, "monaco-mouse-cursor-text"]))
        }
        for classes in [["xterm-helper-textarea"], ["input"], ["monaco-inputbox"], ["monaco-editor"], []] {
            XCTAssertFalse(AXSelection.isEditorInput(classes: classes))
        }
    }
    @MainActor func testPrivatePasteboardMarkerAndMultipleFormatsRoundTrip() async throws {
        // A named test pasteboard exercises AppKit without touching the user's general clipboard.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("原剪贴板", forType: .string)
        // AppKit synthesizes additional plain-text representations from RTF.
        first.setData(Data(#"{\rtf1\ansi test}"#.utf8), forType: .rtf)
        let second = NSPasteboardItem()
        second.setData(Data([5, 6, 7]), forType: .init("app.mayfiles.BigBang.test-format"))
        XCTAssertTrue(board.writeObjects([first, second]))
        let environment = SystemSelectionEnvironment(pasteboard: board)
        let original = try await environment.clipboardSnapshot()
        XCTAssertEqual(original.count, 2)
        let markerVersion = try environment.installMarker("test-marker", restoring: original)
        XCTAssertEqual(markerVersion, board.changeCount)
        XCTAssertNil(board.string(forType: .string))
        XCTAssertEqual(board.string(forType: .init("app.mayfiles.BigBang.selection-probe")), "test-marker")
        try environment.restoreClipboard(original, expectedVersion: markerVersion)
        let restored = try await environment.clipboardSnapshot()
        XCTAssertEqual(restored, original)
    }

    @MainActor func testExternalChangePreventsRestoringOverAnotherOwner() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let environment = SystemSelectionEnvironment(pasteboard: board)
        board.clearContents()
        XCTAssertTrue(board.setString("before", forType: .string))
        let saved = try await environment.clipboardSnapshot()
        let marker = try environment.installMarker("probe", restoring: saved)
        board.clearContents()
        XCTAssertTrue(board.setString("another owner", forType: .string))
        XCTAssertThrowsError(try environment.restoreClipboard(saved, expectedVersion: marker))
        XCTAssertEqual(board.string(forType: .string), "another owner")
    }

    @MainActor func testRestorationPreservesPreferenceOrderWithinEachItem() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let items = [0, 1].map { index in
            let item = NSPasteboardItem()
            for value in [7, 1, 4, 2, 5, 8, 6, 3] {
                let type = NSPasteboard.PasteboardType("app.mayfiles.BigBang.item-\(index)-format-\(value)")
                XCTAssertTrue(item.setData(Data([UInt8(value)]), forType: type))
            }
            return item
        }
        XCTAssertTrue(board.writeObjects(items))
        let order = try XCTUnwrap(board.pasteboardItems?.map(\.types))
        let environment = SystemSelectionEnvironment(pasteboard: board)
        let original = try await environment.clipboardSnapshot()
        let markerVersion = try environment.installMarker("test-marker", restoring: original)
        try environment.restoreClipboard(original, expectedVersion: markerVersion)
        XCTAssertEqual(board.pasteboardItems?.map(\.types), order)
    }

    @MainActor func testCopyCandidateSkipsUnrelatedChromiumDataButOriginalSnapshotPreservesIt() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let unrelated = NSPasteboard.PasteboardType("org.chromium.unrelated")
        board.clearContents()
        XCTAssertTrue(board.setString("sample", forType: .string))
        XCTAssertTrue(board.setData(Data([9, 2, 4]), forType: unrelated))
        let environment = SystemSelectionEnvironment(pasteboard: board)
        let candidate = await environment.clipboard
        XCTAssertTrue(candidate.customData.isEmpty)
        let snapshot = try await environment.clipboardSnapshot()
        XCTAssertEqual(snapshot.first?.first { $0.type == unrelated.rawValue }?.data, Data([9, 2, 4]))
    }

    @MainActor func testEditorNativeMetadataReachesSelectionParser() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Entire current line\n", forType: .string)
        board.setData(Data(#"{"version":1,"isFromEmptySelection":true}"#.utf8), forType: .init("vscode-editor-data"))
        let environment = SystemSelectionEnvironment(pasteboard: board)
        let clipboard = await environment.clipboard
        XCTAssertTrue(clipboard.isStable)
        XCTAssertEqual(clipboard.text, "Entire current line\n")
        XCTAssertEqual(EditorClipboardMetadata.isFromEmptySelection(clipboard.customData), true)
    }

    @MainActor func testChromiumNativePasteboardTypeReachesSelectionParser() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // Fixed external-format fixture: Chromium Pickle with one vscode-editor-data
        // entry, {"version":1,"isFromEmptySelection":false}; not generated by the decoder.
        let data = try XCTUnwrap(Data(base64Encoded: "hAAAAAEAAAASAAAAdgBzAGMAbwBkAGUALQBlAGQAaQB0AG8AcgAtAGQAYQB0AGEAKgAAAHsAIgB2AGUAcgBzAGkAbwBuACIAOgAxACwAIgBpAHMARgByAG8AbQBFAG0AcAB0AHkAUwBlAGwAZQBjAHQAaQBvAG4AIgA6AGYAYQBsAHMAZQB9AA=="))
        board.clearContents()
        XCTAssertTrue(board.setString("真正的选区\n", forType: .string))
        XCTAssertTrue(board.setData(data, forType: .init("org.chromium.web-custom-data")))
        let clipboard = await SystemSelectionEnvironment(pasteboard: board).clipboard
        XCTAssertEqual(clipboard.customData["org.chromium.web-custom-data"], data)
        XCTAssertEqual(EditorClipboardMetadata.isFromEmptySelection(clipboard.customData), false)
    }

    @MainActor func testCopyPasteControllerNativeTypeReachesSelectionParser() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setString("selected editor text", forType: .string))
        XCTAssertTrue(board.setData(Data(#"{"defaultPastePayload":{"pasteOnNewLine":false}}"#.utf8),
                                   forType: .init("application/vnd.code.copymetadata")))
        let clipboard = await SystemSelectionEnvironment(pasteboard: board).clipboard
        XCTAssertEqual(EditorClipboardMetadata.inspect(clipboard.customData), .selection)
    }
}
