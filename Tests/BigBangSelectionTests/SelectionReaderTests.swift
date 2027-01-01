import XCTest
import ApplicationServices
import BigBangCore
@testable import BigBangSelection

// Text-only assertions are confined to tests. Production must handle review explicitly.
private extension SelectionReader {
    static func read(copyFallback: Bool, triggerKeyCode: UInt16? = nil, environment: any SelectionEnvironment,
                     onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                     onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> String {
        switch try await capture(copyFallback: copyFallback, triggerKeyCode: triggerKeyCode, environment: environment,
                                 onClipboardPhase: onClipboardPhase, onCopiedClipboard: onCopiedClipboard) {
        case .automatic(let text), .review(let text): return text
        }
    }
}

@MainActor private final class SelectionFixture: SelectionEnvironment {
    var isTrusted = true
    var canPostCopy = true
    var selectionMatches = true
    var onSnapshot: (() throws -> Void)?
    var restorationFails = false
    var clipboardVersion: Int { board.changeCount }
    var frontmostPID: Int32? = 42
    var ownPID: Int32 = 99
    var ax = AccessibilitySelection()
    var currentTarget: SelectionTarget?
    var selectionPIDs: [Int32] = []
    var copiedPIDs: [Int32] = []
    var checkedTargets: [SelectionTarget] = []
    var events: [String] = []
    var snapshotContents: [ClipboardSnapshot] = []
    private var selectionWorkspacePID: Int32?
    var clipboardReads = 0
    var beforeCandidateRead: (() -> Void)?
    private var board = SelectionClipboard(changeCount: 7, text: "Old clipboard")
    var clipboard: SelectionClipboard {
        get {
            if copySent { beforeCandidateRead?() }
            clipboardReads += 1
            return board
        }
        set { board = newValue }
    }
    var storedClipboard: ClipboardSnapshot = [[.init(type: "public.utf8-plain-text", data: Data("Old clipboard".utf8)),
                                              .init(type: "public.rtf", data: Data([1, 2, 3]))]]
    var copiedText: String? = "Selected in editor"
    var copiedCustomData: [String: Data] = [:]
    var heldForPauses = 0
    var copySent = false
    var sentWhileHeld = false
    var snapshots = 0
    var markerWrites = 0
    var restores = 0
    var pauses = 0
    var pausedMilliseconds = 0
    var copyError: Error?
    var onPause: ((SelectionFixture) throws -> Void)?
    var onSelection: (() async -> Void)?
    var onTargetCheck: ((SelectionFixture, SelectionTarget) async -> Bool)?

    init() { setTarget(SelectionTarget(pid: 42, identity: UUID())) }
    func setTarget(_ target: SelectionTarget?) { ax.target = target; currentTarget = target }

    func selection(pid: Int32) async -> AccessibilitySelection {
        selectionPIDs.append(pid); selectionWorkspacePID = pid
        await onSelection?()
        return ax
    }
    func isCurrent(_ target: SelectionTarget, checking check: SelectionCheck) async -> Bool {
        if check == .selection && !selectionMatches { return false }
        checkedTargets.append(target); events.append("target.begin")
        let valid: Bool
        if let onTargetCheck { valid = await onTargetCheck(self, target) }
        else { valid = currentTarget == target && frontmostPID == selectionWorkspacePID }
        events.append("target.end")
        return valid
    }
    func shortcutIsHeld(keyCode: UInt16?) -> Bool { pauses < heldForPauses }
    func clipboardSnapshot() throws -> ClipboardSnapshot {
        try onSnapshot?()
        events.append("snapshot"); snapshots += 1; snapshotContents.append(storedClipboard); return storedClipboard
    }
    func installMarker(_ marker: String, restoring snapshot: ClipboardSnapshot) throws -> Int { events.append("marker"); markerWrites += 1; clipboard = .init(changeCount: clipboard.changeCount + 1, text: nil); return clipboard.changeCount }
    func restoreClipboard(_ snapshot: ClipboardSnapshot, expectedVersion: Int) throws {
        if restorationFails { throw CocoaError(.fileWriteUnknown) }
        restores += 1; storedClipboard = snapshot; clipboard.changeCount += 1
        clipboard.text = snapshot.first?.first(where: { $0.type == "public.utf8-plain-text" })
            .flatMap { String(data: $0.data, encoding: .utf8) }
    }
    func sendCopy(pid: Int32) throws {
        events.append("copy"); copiedPIDs.append(pid)
        if let copyError { throw copyError }
        copySent = true; sentWhileHeld = shortcutIsHeld(keyCode: nil)
    }
    func pause(milliseconds: Int) async throws {
        pauses += 1
        pausedMilliseconds += milliseconds
        if let onPause { try onPause(self) }
        else if copySent, board.text == nil, let copiedText {
            clipboard = .init(changeCount: clipboard.changeCount + 1, text: copiedText, customData: copiedCustomData)
        }
    }
}

final class SelectionReaderTests: XCTestCase {
    func testSearchRequiresSameSystemElementNotJustForegroundProcess() {
        let first = AXUIElementCreateApplication(42)
        let other = AXUIElementCreateApplication(43)
        let focus = SearchFocus(workspacePID: 42, element: first)
        XCTAssertTrue(focus.matches(workspacePID: 42, systemElement: first))
        XCTAssertFalse(focus.matches(workspacePID: 42, systemElement: other))
        XCTAssertFalse(focus.matches(workspacePID: 44, systemElement: first))
        XCTAssertFalse(focus.matches(workspacePID: 42, systemElement: nil))
        XCTAssertFalse(SearchFocus(workspacePID: 42, element: nil).matches(workspacePID: 42, systemElement: first))
    }

    @MainActor func testUnverifiedSearchOpensManualInputWithoutClipboardFallback() async {
        let fixture = SelectionFixture()
        fixture.ax = AccessibilitySelection(focusState: .unknown)
        do {
            _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
            XCTFail("Unverified search must not return text")
        } catch { XCTAssertEqual((error as? AppError)?.key, .selectionUnknownFocus) }
        XCTAssertEqual(fixture.snapshots, 0)
        XCTAssertEqual(fixture.clipboardReads, 0)
        XCTAssertFalse(fixture.copySent)
    }

    private var savedLanguage: AppLanguage?

    override func setUp() {
        super.setUp()
        savedLanguage = L10n.currentLanguage
        L10n.currentLanguage = .simplifiedChinese
    }

    override func tearDown() {
        if let savedLanguage { L10n.currentLanguage = savedLanguage }
        super.tearDown()
    }

    @MainActor func testClipboardRequiresReviewEvenWithReplayedEditorMetadata() async throws {
        let f = SelectionFixture()
        f.ax.content = .text("  hello 🌍  ")
        let direct = try await SelectionReader.capture(copyFallback: true, environment: f)
        XCTAssertEqual(direct, .automatic("  hello 🌍  "))
        f.ax.content = .copy(editor: false)
        let plain = try await SelectionReader.capture(copyFallback: true, environment: f)
        XCTAssertEqual(plain, .review("Selected in editor"))
        f.copiedCustomData["vscode-editor-data"] = Data(#"{"version":1,"isFromEmptySelection":false}"#.utf8)
        let unrelated = try await SelectionReader.capture(copyFallback: true, environment: f)
        XCTAssertEqual(unrelated, .review("Selected in editor"))
        f.ax.content = .copy(editor: true)
        let editor = try await SelectionReader.capture(copyFallback: true, environment: f)
        XCTAssertEqual(editor, .review("Selected in editor"))
    }

    @MainActor func testChangedApplicationBeforeCaptureNeverStartsDiscovery() async {
        let f = SelectionFixture()
        do {
            _ = try await SelectionReader.capture(copyFallback: true, expectedWorkspacePID: 77, environment: f)
            XCTFail("A newer front app must not become the source")
        } catch { XCTAssertTrue(error is SelectionCaptureError) }
        XCTAssertTrue(f.selectionPIDs.isEmpty)
    }

    @MainActor func testMarkedInputNeverCopiesOrSubmitsEvenIfAXAlsoReportsSelectedText() async {
        for text in ["uncommitted", nil] {
            let f = SelectionFixture()
            f.ax.focusState = .composing
            if let text { f.ax.content = .text(text) }
            do {
                _ = try await SelectionReader.capture(copyFallback: true, environment: f)
                XCTFail("The input method is still composing")
            } catch SelectionCaptureError.composing {
            } catch { XCTFail("Unexpected failure: \(error)") }
            XCTAssertEqual(f.snapshots, 0)
            XCTAssertTrue(f.copiedPIDs.isEmpty)
        }
    }

    @MainActor func testUnusableSourceOrClipboardNeverPosts() async {
        for scenario in ["empty", "whitespace", "invisible", "permission", "incomplete", "changed", "lostDuringSnapshot", "reselected"] {
            let f = SelectionFixture()
            switch scenario {
            case "empty": f.ax.content = .empty
            case "whitespace": f.ax.content = .text("  ")
            case "invisible": f.ax.content = .text("\u{200B}\u{FEFF}\u{FFFC}\u{00AD}")
            case "permission": f.canPostCopy = false
            case "incomplete": f.onSnapshot = { throw CocoaError(.fileReadUnknown) }
            case "lostDuringSnapshot": f.onSnapshot = { [unowned f] in f.currentTarget = nil }
            case "changed": f.onSnapshot = { [unowned f] in f.clipboard.changeCount += 1 }
            default: f.heldForPauses = 1; f.onPause = { $0.selectionMatches = false }
            }
            do {
                _ = try await SelectionReader.capture(copyFallback: true, environment: f)
                XCTFail(scenario)
            } catch {}
            XCTAssertFalse(f.copySent, scenario)
            XCTAssertEqual(f.markerWrites, 0, scenario)
        }
    }

    @MainActor func testCompetingWriteDuringMetadataWaitIsPreserved() async {
        let f = SelectionFixture()
        f.ax.content = .copy(editor: true)
        f.onPause = { state in
            state.clipboard = .init(changeCount: state.clipboard.changeCount + 1,
                                    text: state.pauses == 1 ? "selection" : "other app")
        }
        do {
            _ = try await SelectionReader.capture(copyFallback: true, environment: f)
            XCTFail("A conflicting replacement must not be used")
        } catch {}
        XCTAssertEqual(f.restores, 0)
        XCTAssertEqual(f.clipboard.text, "other app")
    }

    @MainActor func testCopyCannotAdoptAnotherWriteDuringTargetValidation() async {
        for isEditor in [true, false] {
            let f = SelectionFixture()
            f.ax.content = .copy(editor: isEditor)
            f.onPause = { state in
                if state.pauses == 1 { state.clipboard = .init(changeCount: 9, text: "selected") }
            }
            f.onTargetCheck = { state, _ in
                if state.copySent { state.clipboard = .init(changeCount: 10, text: "other owner") }
                return true
            }
            do { _ = try await SelectionReader.capture(copyFallback: true, environment: f); XCTFail() } catch {}
            XCTAssertEqual(f.restores, 0)
            XCTAssertEqual(f.clipboard.text, "other owner")
        }
    }

    @MainActor func testSameTextRewrittenWithoutEditorMetadataIsNotOwned() async {
        let f = SelectionFixture()
        f.ax.content = .copy(editor: true)
        f.onPause = { state in
            state.clipboard = .init(changeCount: state.pauses == 1 ? 9 : 10, text: "selected",
                                    types: state.pauses == 1 ? ["public.utf8-plain-text"] : ["public.rtf"])
        }
        do { _ = try await SelectionReader.capture(copyFallback: true, environment: f); XCTFail() } catch {}
        XCTAssertEqual(f.restores, 0)
        XCTAssertEqual(f.clipboard.types, ["public.rtf"])
    }

    @MainActor func testNonTextClipboardChangeIsNotOwned() async {
        let f = SelectionFixture()
        f.onPause = { $0.clipboard = .init(changeCount: 9, text: nil, types: ["public.png"]) }
        do { _ = try await SelectionReader.capture(copyFallback: true, environment: f); XCTFail() } catch {}
        XCTAssertEqual(f.restores, 0)
        XCTAssertLessThan(f.checkedTargets.count, 20)
    }

    @MainActor func testNonTextWriteEndsCopyBeforeLaterTextCanBeClaimed() async {
        let fixture = SelectionFixture()
        fixture.onPause = { state in
            state.clipboard = state.pauses == 1
                ? .init(changeCount: 9, text: nil, types: ["public.png"])
                : .init(changeCount: 10, text: "another owner")
        }
        do {
            _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
            XCTFail("A later writer cannot supply the selection")
        } catch let error as AppError {
            XCTAssertEqual(error.key, .selectionNotText)
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(fixture.pauses, 1)
        XCTAssertEqual(fixture.restores, 0)
        XCTAssertEqual(fixture.clipboard.types, ["public.png"])
    }

    @MainActor func testSnapshotErrorAndTimeoutDoNotStealNewFocus() async {
        for snapshotFailure in [true, false] {
            let f = SelectionFixture()
            if snapshotFailure {
                f.onSnapshot = { [unowned f] in
                    f.frontmostPID = 73
                    throw AppError.literal("snapshot")
                }
            } else {
                f.onPause = { state in
                    if state.pausedMilliseconds >= 1200 { state.currentTarget = nil }
                }
            }
            do { _ = try await SelectionReader.capture(copyFallback: true, environment: f); XCTFail() }
            catch { XCTAssertTrue(error is SelectionCaptureError) }
            XCTAssertEqual(f.restores, snapshotFailure ? 0 : 1)
        }
    }

    @MainActor func testRestoreFailurePreventsReturningText() async {
        let f = SelectionFixture()
        f.restorationFails = true
        var phases: [SelectionClipboardPhase] = []
        do {
            _ = try await SelectionReader.capture(copyFallback: true, environment: f, onClipboardPhase: { phases.append($0) })
            XCTFail()
        } catch {}
        XCTAssertEqual(phases, [.began, .ended])
    }

    @MainActor func testEmptyAXTextFallsBackToActualEditorSelection() async throws {
        let fixture = SelectionFixture()
        let expected = String(repeating: "中文选区\n", count: 100)
        fixture.copiedText = expected
        var phases: [SelectionClipboardPhase] = []
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
            phases.append(phase)
            if phase == .began {
                XCTAssertEqual(fixture.markerWrites, 0); XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
            } else {
                XCTAssertEqual(fixture.restores, 1); XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
            }
        })
        XCTAssertEqual(text, expected)
        XCTAssertEqual(fixture.restores, 1)
        XCTAssertEqual(phases, [.began, .ended])
    }

    @MainActor func testUnreadableSelectionOffersManualInputOnlyWhileSourceIsCurrent() async {
        for current in [true, false] {
            let fixture = SelectionFixture()
            fixture.ax.content = .unavailable
            fixture.selectionMatches = current
            do {
                _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
                XCTFail("Missing selection proof must never authorize delivery")
            } catch let error as AppError {
                XCTAssertTrue(current)
                XCTAssertEqual(error.key, .selectionUnavailable)
            } catch SelectionCaptureError.focusChanged {
                XCTAssertFalse(current)
            } catch { XCTFail("Unexpected error: \(error)") }
            XCTAssertEqual(fixture.snapshots, 0)
            XCTAssertFalse(fixture.copySent)
        }
    }

    @MainActor func testReleaseSignalIsOnlyUsedForHeldCopyAndDoesNotOverrideModifiers() async throws {
        let f = SelectionFixture()
        f.heldForPauses = 2
        var waits = 0
        let wait: @MainActor () async -> Void = { waits += 1 }
        f.ax.content = .text("direct")
        _ = try await SelectionReader.capture(copyFallback: true, environment: f, waitForKeyRelease: wait)
        XCTAssertEqual(waits, 0)
        f.ax.content = .copy(editor: false)
        _ = try await SelectionReader.capture(copyFallback: true, environment: f, waitForKeyRelease: wait)
        XCTAssertEqual(waits, 1)
        XCTAssertFalse(f.sentWhileHeld)
        _ = try await SelectionReader.capture(copyFallback: true, environment: f, waitForKeyRelease: wait)
        XCTAssertEqual(waits, 1)
    }

    @MainActor func testCancelledCarbonWaitNeverStartsCopy() async {
        let f = SelectionFixture()
        f.heldForPauses = 1
        let task = Task {
            try await SelectionReader.capture(copyFallback: true, environment: f, waitForKeyRelease: {
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(f.copySent)
        XCTAssertEqual(f.snapshots, 0)
        XCTAssertEqual(f.pauses, 0)
    }

    @MainActor func testPollingUnchangedMarkerOnlyReadsVersion() async {
        let f = SelectionFixture()
        var before = 0
        f.onPause = { state in
            if state.pauses == 1 { before = state.clipboardReads }
            XCTAssertEqual(state.clipboardReads, before)
        }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: f); XCTFail() } catch {}
        XCTAssertEqual(f.restores, 1)
        XCTAssertGreaterThanOrEqual(f.pausedMilliseconds, 1200)
        XCTAssertLessThan(f.checkedTargets.count, 20)
    }

    @MainActor func testFastCopyDoesNotWaitAFullPollingInterval() async throws {
        let f = SelectionFixture()
        _ = try await SelectionReader.read(copyFallback: true, environment: f)
        XCTAssertLessThan(f.pausedMilliseconds, 30)
    }

    @MainActor func testCopyWaitsForTriggerKeyAndModifiersToBeReleased() async throws {
        let fixture = SelectionFixture(); fixture.heldForPauses = 3
        let text = try await SelectionReader.read(copyFallback: true, triggerKeyCode: 18, environment: fixture)
        XCTAssertEqual(text, fixture.copiedText)
        XCTAssertFalse(fixture.sentWhileHeld)
        XCTAssertGreaterThanOrEqual(fixture.pauses, 4)
    }

    @MainActor func testElectronClipboardClearBeforeTextDoesNotFailEarly() async throws {
        let fixture = SelectionFixture()
        fixture.onPause = { state in
            state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: state.pauses == 1 ? nil : "稍后到达的选区")
        }
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, "稍后到达的选区")
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testVSCodeEmptySelectionCopyIsRejected() async {
        let fixture = SelectionFixture()
        fixture.copiedText = "Entire current line\n"
        fixture.copiedCustomData["vscode-editor-data"] = Data(#"{"version":1,"isFromEmptySelection":true}"#.utf8)
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("An empty editor selection must not process the current line") }
        catch { XCTAssertTrue(error.localizedDescription.contains("没有选中")) }
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testNativeSelectionDoesNotTouchClipboard() async throws {
        let fixture = SelectionFixture(); fixture.ax.content = .text("  选中的原文\n")
        var phases: [SelectionClipboardPhase] = []
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phases.append($0) })
        XCTAssertEqual(fixture.ax.content, .text(text))
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
        XCTAssertTrue(phases.isEmpty)
    }

    @MainActor func testDisabledFallbackNeverSendsCopy() async {
        let fixture = SelectionFixture()
        do { _ = try await SelectionReader.read(copyFallback: false, environment: fixture); XCTFail("Expected unavailable selection") } catch {}
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testSecureFieldNeverFallsBack() async {
        let fixture = SelectionFixture(); fixture.ax.focusState = .secure
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected secure field rejection") }
        catch { XCTAssertTrue(error.localizedDescription.contains("密码")) }
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testOversizedAXTextDoesNotFallBack() async {
        let fixture = SelectionFixture(); fixture.ax.content = .text(String(repeating: "中", count: 33_334))
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected byte limit") }
        catch { XCTAssertTrue(error.localizedDescription.contains("100 KB")) }
        XCTAssertFalse(fixture.copySent)
    }

    @MainActor func testStaleClipboardNeverCountsAsSelection() async {
        let fixture = SelectionFixture(); fixture.copiedText = nil
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Old clipboard must not be returned") } catch {}
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testCancellationBeforePostingNeverTouchesClipboard() async {
        let fixture = SelectionFixture(); fixture.heldForPauses = 3
        var task: Task<String, Error>!
        fixture.onPause = { _ in task.cancel() }
        task = Task { try await SelectionReader.read(copyFallback: true, environment: fixture) }
        do { _ = try await task.value; XCTFail("Expected cancellation before posting") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0); XCTAssertEqual(fixture.restores, 0)
    }

    @MainActor func testCancellationAfterPostingWaitsForLateCopyBeforeRestoringAllFormats() async {
        let fixture = SelectionFixture(); let original = fixture.storedClipboard
        var phases: [SelectionClipboardPhase] = []
        var task: Task<String, Error>!
        fixture.onPause = { state in
            if state.pauses == 1 { task.cancel() }
            XCTAssertEqual(state.restores, 0, "Do not restore before the posted copy arrives")
            if state.pausedMilliseconds >= 150 {
                state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: "Late selection")
            }
        }
        task = Task {
            try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                phases.append(phase)
                if phase == .ended {
                    XCTAssertGreaterThanOrEqual(fixture.pausedMilliseconds, 150); XCTAssertEqual(fixture.restores, 1)
                    XCTAssertEqual(fixture.storedClipboard, original)
                }
            })
        }
        do { _ = try await task.value; XCTFail("Cancelled callers must not receive the late selection") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(fixture.copySent); XCTAssertGreaterThanOrEqual(fixture.pausedMilliseconds, 150)
        XCTAssertEqual(fixture.restores, 1); XCTAssertEqual(fixture.storedClipboard, original)
        XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
        XCTAssertEqual(phases, [.began, .ended])
    }

    @MainActor func testCancellationAtClipboardBeganEndsWithoutWritingMarkerOrPostingCopy() async {
        let fixture = SelectionFixture(); let original = fixture.storedClipboard
        var phases: [SelectionClipboardPhase] = []
        var task: Task<String, Error>!
        task = Task {
            try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                phases.append(phase)
                if phase == .began { task.cancel() }
                XCTAssertEqual(fixture.markerWrites, 0)
            })
        }
        do { _ = try await task.value; XCTFail("Expected cancellation at clipboard begin") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(phases, [.began, .ended])
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.restores, 0)
        XCTAssertEqual(fixture.storedClipboard, original); XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
    }

    @MainActor func testCancellationDuringAccessibilityReadNeverTouchesClipboard() async {
        let fixture = SelectionFixture()
        fixture.onSelection = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await SelectionReader.read(copyFallback: true, environment: fixture) }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0); XCTAssertEqual(fixture.restores, 0)
    }

    @MainActor func testFocusChangeDuringAccessibilityReadRejectsOldSourceText() async {
        let fixture = SelectionFixture(); fixture.ax.content = .text("Old source selection")
        fixture.onSelection = { fixture.frontmostPID = 43 }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Old source text must not be returned") }
        catch { XCTAssertTrue(error.localizedDescription.contains("文本焦点")) }
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testMissingFocusAndUncertainFieldGiveDistinctHintsWithoutCopying() async {
        for language in AppLanguage.allCases {
            L10n.currentLanguage = language
            for missingFocus in [true, false] {
                let fixture = SelectionFixture()
                if missingFocus { fixture.setTarget(nil) }
                else { fixture.ax.focusState = .unknown }
                fixture.ax.content = .text("Must not escape validation")
                do {
                    _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
                    XCTFail("Never read or copy from an unverified field")
                } catch let error as AppError {
                    let expected: L10n.Key = missingFocus ? .selectionUnknownFocus : .selectionUnknownSecurity
                    XCTAssertEqual(error.key, expected)
                    XCTAssertEqual(error.localizedDescription, L10n.string(expected, language: language))
                    if language == .english { XCTAssertNotEqual(error.localizedDescription, L10n.string(expected, language: .simplifiedChinese)) }
                } catch { XCTFail("Unexpected failure: \(error)") }
                XCTAssertFalse(fixture.copySent)
                XCTAssertEqual(fixture.snapshots, 0)
            }
        }
    }

    @MainActor func testLostFocusTakesPriorityOverMissingFieldHint() async {
        let fixture = SelectionFixture()
        fixture.setTarget(nil)
        fixture.ax.focusState = .invalidated
        do {
            _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
            XCTFail("A stale capture should close without focusing a draft")
        } catch SelectionCaptureError.focusChanged {
        } catch { XCTFail("Unexpected failure: \(error)") }
        XCTAssertEqual(fixture.snapshots, 0)
        XCTAssertFalse(fixture.copySent)
    }

    @MainActor func testFocusChangeDoesNotOverwriteNewClipboard() async {
        for (language, expectedError) in [(AppLanguage.simplifiedChinese, "文本焦点"), (.english, "Text focus")] {
            L10n.currentLanguage = language
            let fixture = SelectionFixture()
            fixture.onPause = { state in
                state.frontmostPID = 43
                state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: "New user copy")
            }
            var phases: [SelectionClipboardPhase] = []
            do {
                _ = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                    phases.append(phase)
                    if phase == .ended {
                        XCTAssertEqual(fixture.restores, 0); XCTAssertEqual(fixture.clipboard.text, "New user copy")
                    }
                })
                XCTFail("Expected front application change")
            }
            catch { XCTAssertTrue(error.localizedDescription.contains(expectedError), error.localizedDescription) }
            XCTAssertEqual(fixture.restores, 0); XCTAssertEqual(fixture.clipboard.text, "New user copy")
            XCTAssertEqual(phases, [.began, .ended])
        }
    }

    @MainActor func testCancellationRestoresAllOriginalClipboardFormats() async {
        let fixture = SelectionFixture(); let original = fixture.storedClipboard
        fixture.onPause = { _ in throw CancellationError() }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected cancellation") } catch {}
        XCTAssertEqual(fixture.storedClipboard, original); XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testVSCodeEditorMetadataConfirmsActualSelection() async throws {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.copiedCustomData["vscode-editor-data"] = Data(#"{"version":1,"isFromEmptySelection":false}"#.utf8)
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, fixture.copiedText)
    }

    @MainActor func testVSCodeCopyPasteControllerMetadataConfirmsActualSelection() async throws {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.copiedCustomData["application/vnd.code.copymetadata"] = Data(#"{"defaultPastePayload":{"pasteOnNewLine":false,"multicursorText":null,"isBlock":false,"mode":null}}"#.utf8)
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, fixture.copiedText); XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testVSCodeCopyPasteControllerEmptySelectionStillRejectsWholeLine() async {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.copiedText = "Entire current line\n"
        fixture.copiedCustomData["application/vnd.code.copymetadata"] = Data(#"{"defaultPastePayload":{"pasteOnNewLine":true,"multicursorText":null,"isBlock":false,"mode":null}}"#.utf8)
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Must reject copy from an empty selection") }
        catch { XCTAssertTrue(error.localizedDescription.contains("没有选中")) }
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testVSCodePlainTextOnlyCopyReadsCompleteSelectedFixture() async throws {
        // Reproduced with VS Code 1.141.0: full fixture copied, only UTF-8/string types,
        // no Chromium/VS Code metadata. See selection-0.3.2-metadata-before/vscode-live.json.
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.copiedText = "Big Bang VS Code selection fixture.\n" + String(repeating: "Selected text 中文选区 verification: alpha beta gamma delta.\n", count: 24)
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, fixture.copiedText)
        XCTAssertEqual(fixture.pauses, 4)
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testTerminalAndOrdinaryInputCopyDoesNotRequireEditorMetadata() async throws {
        let fixture = SelectionFixture()
        fixture.copiedText = "selected terminal output"
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, "selected terminal output"); XCTAssertEqual(fixture.pauses, 1)
    }

    @MainActor func testVSCodeMetadataArrivingAfterTextIsReadBeforeAcceptingCopy() async {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.onPause = { state in
            state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: "Entire current line\n",
                                   customData: state.pauses == 1 ? [:] : ["vscode-editor-data": Data(#"{"version":1,"isFromEmptySelection":true}"#.utf8)])
        }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Must await editor metadata") }
        catch { XCTAssertTrue(error.localizedDescription.contains("没有选中")) }
        XCTAssertEqual(fixture.pauses, 2)
    }

    @MainActor func testEditorCanPublishMetadataDuringAXRevalidationOfFirstText() async throws {
        for replacement in [false, true] {
            let fixture = SelectionFixture()
            fixture.ax.content = .copy(editor: true)
            fixture.onPause = { state in
                guard state.pauses == 1 else { return }
                state.clipboard = .init(changeCount: 9, text: "selected")
            }
            var postedChecks = 0
            fixture.onTargetCheck = { state, _ in
                guard state.copySent else { return true }
                postedChecks += 1
                if postedChecks == 1 {
                    state.clipboard = .init(changeCount: 10, text: replacement ? "other owner" : "selected",
                        customData: ["vscode-editor-data": Data(#"{"version":1,"isFromEmptySelection":false}"#.utf8)])
                }
                return true
            }
            do {
                let result = try await SelectionReader.capture(copyFallback: true, environment: fixture)
                XCTAssertFalse(replacement)
                XCTAssertEqual(result, .review("selected"))
                XCTAssertEqual(fixture.restores, 1)
            } catch {
                guard replacement else { throw error }
                XCTAssertEqual(fixture.restores, 0)
                XCTAssertEqual(fixture.clipboard.text, "other owner")
            }
        }
    }

    @MainActor func testEmptySelectionMetadataAtGraceBoundaryStillRejectsWholeLine() async {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.onPause = { state in
            state.clipboard = .init(changeCount: state.pauses < 4 ? 9 : 10, text: "Entire current line\n",
                customData: state.pauses < 4 ? [:] : ["vscode-editor-data": Data(#"{"version":1,"isFromEmptySelection":true}"#.utf8)])
        }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Metadata wins at grace boundary") }
        catch { XCTAssertTrue(error.localizedDescription.contains("没有选中")) }
        XCTAssertEqual(fixture.pauses, 4); XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testLatePlainTextGetsItsOwnMetadataGracePeriod() async throws {
        let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: true)
        fixture.onPause = { state in
            state.clipboard = .init(changeCount: state.pauses < 5 ? 9 : 10, text: state.pauses < 5 ? nil : "Late selected text")
        }
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, "Late selected text"); XCTAssertEqual(fixture.pauses, 8)
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testFirstEditorTextAtCopyDeadlineStillGetsFullMetadataGrace() async throws {
        for empty in [true, false] {
            let f = SelectionFixture()
            f.ax.content = .copy(editor: true)
            f.onPause = { state in
                guard state.pausedMilliseconds >= 1200 else { return }
                let reject = empty && state.pausedMilliseconds >= 1290
                state.clipboard = .init(changeCount: reject ? 10 : 9, text: "late text",
                    customData: reject ? ["vscode-editor-data": Data(#"{"version":1,"isFromEmptySelection":true}"#.utf8)] : [:])
            }
            do {
                let result = try await SelectionReader.capture(copyFallback: true, environment: f)
                XCTAssertFalse(empty)
                XCTAssertEqual(result, .review("late text"))
            } catch {
                guard empty else { throw error }
                XCTAssertTrue(error.localizedDescription.contains("没有选中"))
            }
            XCTAssertEqual(f.pausedMilliseconds, 1290)
            XCTAssertEqual(f.restores, 1)
        }
    }

    @MainActor func testMalformedMetadataIsNotTreatedAsPlainTextOnlyCopy() async {
        for isEditor in [true, false] {
            let fixture = SelectionFixture(); fixture.ax.content = .copy(editor: isEditor)
            var phases: [SelectionClipboardPhase] = []
            fixture.copiedCustomData["vscode-editor-data"] = Data(#"{"version":1,"isFromEmptySelection":"false"}"#.utf8)
            do {
                _ = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                    phases.append(phase)
                    if phase == .ended { XCTAssertEqual(fixture.restores, 1) }
                })
                XCTFail("Invalid metadata must not be ignored")
            }
            catch { XCTAssertEqual((error as? AppError)?.key, .selectionInvalidMetadata) }
            XCTAssertEqual(fixture.restores, 1)
            XCTAssertEqual(phases, [.began, .ended])
        }
    }

    @MainActor func testHoldingShortcutTooLongDoesNotTouchClipboard() async {
        let fixture = SelectionFixture(); fixture.heldForPauses = 101
        do { _ = try await SelectionReader.read(copyFallback: true, triggerKeyCode: 18, environment: fixture); XCTFail("Expected key-release timeout") }
        catch { XCTAssertTrue(error.localizedDescription.contains("松开")) }
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testFocusChangesWhileWaitingForReleaseDoesNotTouchClipboard() async {
        let fixture = SelectionFixture(); fixture.heldForPauses = 3
        fixture.onPause = { state in state.frontmostPID = 43 }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected focus change") } catch {}
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testCopyFailureRestoresClipboard() async {
        let fixture = SelectionFixture(); fixture.copyError = NSError(domain: "FixtureCopyError", code: 1)
        let original = fixture.storedClipboard
        var phases: [SelectionClipboardPhase] = []
        do {
            _ = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                phases.append(phase)
                if phase == .ended {
                    XCTAssertEqual(fixture.restores, 1); XCTAssertEqual(fixture.storedClipboard, original)
                }
            })
            XCTFail("Expected copy failure")
        } catch {}
        XCTAssertEqual(fixture.storedClipboard, original); XCTAssertEqual(fixture.restores, 1)
        XCTAssertEqual(phases, [.began, .ended])
    }

    @MainActor func testOversizedCopiedTextIsRejectedAndClipboardRestored() async {
        let fixture = SelectionFixture(); fixture.copiedText = String(repeating: "中", count: 33_334)
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected byte limit") }
        catch { XCTAssertTrue(error.localizedDescription.contains("100 KB")) }
        XCTAssertEqual(fixture.restores, 1)
    }

    @MainActor func testByteLimitAllowsExactly100000Bytes() async throws {
        let fixture = SelectionFixture(); fixture.ax.content = .text(String(repeating: "a", count: 100_000))
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text.utf8.count, 100_000); XCTAssertFalse(fixture.copySent)
    }

    @MainActor func testNewOwnerBeforeCandidateWorkerStartsIsNeverClaimed() async {
        for stable in [true, false] {
            let fixture = SelectionFixture()
            fixture.onPause = { state in
                if state.pauses == 1 { state.clipboard = .init(changeCount: 9, text: "original copy") }
            }
            fixture.beforeCandidateRead = { [unowned fixture] in
                fixture.beforeCandidateRead = nil
                fixture.clipboard = .init(changeCount: 10, text: "other writer", isStable: stable)
            }
            do {
                _ = try await SelectionReader.capture(copyFallback: true, environment: fixture)
                XCTFail("A worker must read the same version that woke the transaction")
            } catch { XCTAssertTrue(error is AppError) }
            XCTAssertEqual(fixture.restores, 0)
            XCTAssertEqual(fixture.clipboard.text, "other writer")
        }
    }

    @MainActor func testClipboardReadChangingMidSnapshotIsRetried() async throws {
        let fixture = SelectionFixture()
        fixture.onPause = { state in
            state.clipboard = .init(changeCount: state.clipboard.changeCount + 1,
                                   text: state.pauses == 1 ? "Stale partial read" : "Stable selection", isStable: state.pauses != 1)
        }
        let text = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(text, "Stable selection"); XCTAssertEqual(fixture.pauses, 2)
    }

    @MainActor func testPermissionDeniedAndOwnAppNeverTouchClipboard() async {
        for permissionDenied in [true, false] {
            let fixture = SelectionFixture()
            if permissionDenied { fixture.isTrusted = false }
            else { fixture.frontmostPID = fixture.ownPID; fixture.setTarget(SelectionTarget(pid: fixture.ownPID, identity: UUID())) }
            do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Expected precondition rejection") } catch {}
            XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
        }
    }

    @MainActor func testAccessibilitySelectionUsesActualTargetWhenWorkspaceNamesAnotherApplication() async throws {
        for workspacePID: Int32 in [42, 99] {
            let fixture = SelectionFixture(); fixture.frontmostPID = workspacePID
            let target = SelectionTarget(pid: 73, identity: UUID())
            fixture.setTarget(target); fixture.ax.content = .text("Screenshot helper selection🙂")
            let selected = try await SelectionReader.read(copyFallback: true, environment: fixture)
            XCTAssertEqual(fixture.ax.content, .text(selected))
            XCTAssertEqual(fixture.selectionPIDs, [workspacePID], "AX discovery starts with the workspace application")
            XCTAssertFalse(fixture.checkedTargets.isEmpty)
            XCTAssertTrue(fixture.checkedTargets.allSatisfy { $0 == target })
            XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
        }
    }

    @MainActor func testCopyTargetsActualAccessibilityApplicationIncludingWhenWorkspaceNamesOwnApp() async throws {
        for workspacePID: Int32 in [42, 99] {
            let fixture = SelectionFixture(); fixture.frontmostPID = workspacePID
            let target = SelectionTarget(pid: 73, identity: UUID())
            fixture.setTarget(target)
            let selected = try await SelectionReader.read(copyFallback: true, environment: fixture)
            XCTAssertEqual(selected, fixture.copiedText)
            XCTAssertEqual(fixture.selectionPIDs, [workspacePID])
            XCTAssertEqual(fixture.copiedPIDs, [73])
            XCTAssertTrue(fixture.checkedTargets.allSatisfy { $0 == target })
            XCTAssertEqual(fixture.restores, 1)
        }
    }

    @MainActor func testMissingOrOwnAccessibilityTargetRejectsEvenReadableAXText() async {
        for target in [nil, SelectionTarget(pid: 99, identity: UUID())] as [SelectionTarget?] {
            let fixture = SelectionFixture(); fixture.setTarget(target); fixture.ax.content = .text("Must not escape target validation")
            do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Missing/own AX target must fail closed") } catch {}
            XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
        }
    }

    @MainActor func testTargetIdentityChangesAfterAXRejectStaleTextWithUnchangedWorkspaceAndPID() async {
        let fixture = SelectionFixture(); fixture.ax.content = .text("Old focused element selection")
        fixture.onSelection = { fixture.currentTarget = SelectionTarget(pid: 42, identity: UUID()) }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("A new identity in the same PID invalidates AX text") } catch {}
        XCTAssertEqual(fixture.frontmostPID, 42)
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testTargetChangeDuringShortcutReleaseNeverTouchesClipboard() async {
        let fixture = SelectionFixture(); fixture.heldForPauses = 3
        fixture.onPause = { state in state.currentTarget = SelectionTarget(pid: 73, identity: UUID()) }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Actual target changed while workspace stayed constant") } catch {}
        XCTAssertEqual(fixture.frontmostPID, 42)
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0); XCTAssertEqual(fixture.markerWrites, 0)
    }

    @MainActor func testTargetLostAtClipboardBeginNeverWritesMarkerOrPostsCopy() async {
        let fixture = SelectionFixture()
        var phases: [SelectionClipboardPhase] = []
        do {
            _ = try await SelectionReader.read(copyFallback: true, environment: fixture, onClipboardPhase: { phase in
                phases.append(phase)
                if phase == .began { fixture.currentTarget = nil }
            })
            XCTFail("Revalidate the actual target before owning the clipboard")
        } catch {}
        XCTAssertEqual(phases, [.began, .ended])
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.markerWrites, 0); XCTAssertEqual(fixture.restores, 0)
        XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
    }

    @MainActor func testTargetChangeAfterPostingPreservesNewExternalClipboard() async {
        let fixture = SelectionFixture()
        fixture.onPause = { state in
            state.currentTarget = SelectionTarget(pid: 73, identity: UUID())
            state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: "New user copy from changed target")
        }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Changed target's clipboard is not the captured selection") } catch {}
        XCTAssertTrue(fixture.copySent); XCTAssertEqual(fixture.frontmostPID, 42)
        XCTAssertEqual(fixture.restores, 0); XCTAssertEqual(fixture.clipboard.text, "New user copy from changed target")
    }

    @MainActor func testTargetLossAfterPostingWaitsForLateCopyWithoutRestoringMarkerEarly() async {
        let fixture = SelectionFixture()
        fixture.onPause = { state in
            XCTAssertEqual(state.restores, 0, "A posted copy can still arrive after target validation fails")
            if state.pauses == 1 {
                state.currentTarget = nil
                XCTAssertNil(state.clipboard.text, "The first observation still sees the probe marker")
                XCTAssertEqual(state.frontmostPID, 42)
            } else if state.pauses == 2 {
                state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: "Late copy after focus loss")
            }
        }
        do {
            _ = try await SelectionReader.read(copyFallback: true, environment: fixture)
            XCTFail("A late copy after target loss must never be returned as selected text")
        } catch { XCTAssertTrue(error.localizedDescription.contains("文本焦点")) }
        XCTAssertTrue(fixture.copySent)
        XCTAssertGreaterThanOrEqual(fixture.pauses, 2, "Drain the already posted transaction past the first failed target observation")
        XCTAssertLessThanOrEqual(fixture.pausedMilliseconds, 1200)
        XCTAssertEqual(fixture.restores, 0)
        XCTAssertEqual(fixture.clipboard.text, "Late copy after focus loss")
    }

    @MainActor func testTargetLossAfterPostingWithoutWriteTimesOutAndRestoresEveryOriginalFormat() async {
        let fixture = SelectionFixture()
        fixture.storedClipboard.append([.init(type: "fixture.custom-format", data: Data([0, 255, 8, 9]))])
        let original = fixture.storedClipboard
        fixture.onPause = { state in
            state.currentTarget = nil
            XCTAssertEqual(state.frontmostPID, 42)
            XCTAssertEqual(state.restores, 0, "Keep the marker until the posted copy's bounded observation ends")
        }
        do {
            _ = try await SelectionReader.read(copyFallback: true, environment: fixture)
            XCTFail("An unverifiable target must fail after the bounded no-write observation")
        } catch { XCTAssertTrue(error.localizedDescription.contains("文本焦点")) }
        XCTAssertTrue(fixture.copySent)
        XCTAssertGreaterThan(fixture.pauses, 1)
        XCTAssertLessThanOrEqual(fixture.pausedMilliseconds, 1200)
        XCTAssertEqual(fixture.restores, 1)
        XCTAssertEqual(fixture.storedClipboard, original)
        XCTAssertEqual(fixture.clipboard.text, "Old clipboard")
    }

    @MainActor func testUnavailableTargetRevalidationRejectsAfterSuccessfulDiscovery() async {
        let fixture = SelectionFixture(); fixture.ax.content = .text("Discovered but no longer verifiable")
        fixture.onTargetCheck = { _, _ in false }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("Unavailable later AX validation must fail closed") } catch {}
        XCTAssertFalse(fixture.copySent); XCTAssertEqual(fixture.snapshots, 0)
    }

    @MainActor func testUnavailableTargetValidationAfterPostingNeverAcceptsCopiedText() async {
        let fixture = SelectionFixture()
        fixture.onTargetCheck = { state, target in !state.copySent && state.currentTarget == target }
        do { _ = try await SelectionReader.read(copyFallback: true, environment: fixture); XCTFail("A copy cannot be accepted after target validation becomes unavailable") } catch {}
        XCTAssertTrue(fixture.copySent); XCTAssertEqual(fixture.copiedPIDs, [42])
        XCTAssertGreaterThanOrEqual(fixture.checkedTargets.count, 2)
    }

    @MainActor func testClipboardSnapshotPreservesExternalUpdateBeforeSnapshot() async throws {
        let fixture = SelectionFixture()
        var expected: ClipboardSnapshot = []
        fixture.onTargetCheck = { state, target in
            if state.snapshots == 0 {
                await Task.yield()
                let value = "External clipboard updated during validation \(state.checkedTargets.count)"
                expected = [[.init(type: "public.utf8-plain-text", data: Data(value.utf8)),
                             .init(type: "public.rtf", data: Data([4, 5, 6])),
                             .init(type: "fixture.custom-format", data: Data([0, 255, 7]))]]
                state.storedClipboard = expected
                state.clipboard = .init(changeCount: state.clipboard.changeCount + 1, text: value)
            }
            return state.currentTarget == target
        }
        let selected = try await SelectionReader.read(copyFallback: true, environment: fixture)
        XCTAssertEqual(selected, fixture.copiedText)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(fixture.snapshotContents, [expected])
        XCTAssertEqual(fixture.storedClipboard, expected, "Restore the external update observed before the probe, including every representation")
        XCTAssertEqual(fixture.restores, 1)
        guard let snapshotIndex = fixture.events.firstIndex(of: "snapshot"), let copyIndex = fixture.events.firstIndex(of: "copy") else {
            return XCTFail("Expected a complete copy transaction")
        }
        XCTAssertGreaterThan(snapshotIndex, 0)
        XCTAssertEqual(fixture.events[snapshotIndex - 1], "target.end")
        XCTAssertEqual(Array(fixture.events[snapshotIndex...copyIndex]), ["snapshot", "target.begin", "target.end", "marker", "copy"])
    }
}
