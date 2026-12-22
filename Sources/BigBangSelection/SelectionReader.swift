import Foundation
import BigBangCore

/// Identifies one captured keyboard focus, independently of the active application.
struct SelectionTarget: Sendable, Equatable {
    let pid: Int32
    let identity: UUID
}

struct AccessibilitySelection: Sendable {
    var target: SelectionTarget?
    var focusState: AXFocusIdentity.State = .ordinary
    enum Content: Equatable, Sendable {
        case text(String)
        case empty
        case tooLarge
        case unavailable
        case copy(editor: Bool)
    }
    var content: Content = .copy(editor: false)
}

public enum SelectionCapture: Equatable, Sendable {
    public static let maximumInputBytes = 100_000

    case automatic(String)
    case review(String)

    var text: String {
        switch self {
        case .automatic(let text), .review(let text): return text
        }
    }
}

public enum SelectionCaptureError: LocalizedError {
    case focusChanged
    case composing
    public var errorDescription: String? {
        switch self {
        case .focusChanged: L10n.string(.selectionFocusChanged)
        case .composing: L10n.string(.selectionComposing)
        }
    }
}

struct SelectionClipboard {
    var changeCount: Int
    var text: String?
    var customData: [String: Data] = [:]
    var isStable = true
    var types: [String] = []
}

/// Opt-in local verification only. Normal reads do not record clipboard observations.
public struct SelectionCopyObservation {
    public let types: [String]
    public let text: String?
    public let customData: [String: Data]
}

/// The copy probe temporarily owns the clipboard between these synchronous events.
/// `ended` follows restoration or the decision to preserve an external clipboard write.
public enum SelectionClipboardPhase: Sendable, Equatable {
    case began
    case ended
}

typealias ClipboardSnapshot = [[String: Data]]

/// A posted copy cannot be recalled. Cancellation may prevent posting, but must
/// let an already posted transaction finish observing and restoring the clipboard.
private final class SelectionCopyCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false

    func cancel() { lock.withLock { isCancelled = true } }
    func check() throws {
        try lock.withLock { if isCancelled { throw CancellationError() } }
    }
    func post(_ action: () throws -> Void) throws {
        try lock.withLock {
            if isCancelled { throw CancellationError() }
            try action()
        }
    }
}

/// OS boundary: tests exercise the same read/copy transaction without TCC or global input.
@MainActor protocol SelectionEnvironment {
    var isTrusted: Bool { get }
    var frontmostPID: Int32? { get }
    var ownPID: Int32 { get }
    func selection(pid: Int32) async -> AccessibilitySelection
    func isCurrent(_ target: SelectionTarget, checking: SelectionCheck) async -> Bool
    func shortcutIsHeld(keyCode: UInt16?) -> Bool
    func clipboardSnapshot() -> ClipboardSnapshot
    var clipboard: SelectionClipboard { get }
    func installMarker(_ marker: String)
    func restoreClipboard(_ snapshot: ClipboardSnapshot)
    func sendCopy(pid: Int32) throws
    func pause(milliseconds: Int) async throws
}

@MainActor public final class SelectionReader {
    private let environment: SystemSelectionEnvironment

    /// A caller that owns a fixture can constrain AX discovery to that process.
    /// Normal hotkeys must also support panels owned by a different process.
    public init(expectedTargetPID: Int32? = nil) {
        environment = SystemSelectionEnvironment(expectedTargetPID: expectedTargetPID)
    }

    /// Start the read on the hotkey press, before constructing a nonactivating note.
    /// Only AX discovery runs ahead of capture. Posting Copy always needs fresh checks.
    public func prepare(expectedWorkspacePID pid: Int32) {
        guard environment.isTrusted, environment.frontmostPID == pid else { return }
        environment.prepare(pid: pid)
    }

    /// Kept only for the lifetime of a single hotkey, including credential lookup.
    public func sourceIsCurrent() async -> Bool { await environment.sourceIsCurrent() }

    /// Stop listening immediately when a note is closed or taken over while
    /// an independent credential lookup is still in flight.
    public func endObservation() { environment.endObservation() }

    public static var isTrusted: Bool { SystemSelectionEnvironment().isTrusted }
    public static func requestPermission() { SystemSelectionEnvironment.requestPermission() }
    public func capture(copyFallback: Bool, triggerKeyCode: UInt16? = nil, expectedWorkspacePID: Int32,
                        onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                        onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> SelectionCapture {
        try await Self.capture(copyFallback: copyFallback, triggerKeyCode: triggerKeyCode,
                               expectedWorkspacePID: expectedWorkspacePID, environment: environment,
                               onClipboardPhase: onClipboardPhase, onCopiedClipboard: onCopiedClipboard)
    }

    /// Diagnostics only. Automatic submission must retain the capture disposition.
    public static func read(copyFallback: Bool, triggerKeyCode: UInt16? = nil,
                            onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                            onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> String {
        try await read(copyFallback: copyFallback, triggerKeyCode: triggerKeyCode,
                       environment: SystemSelectionEnvironment(), onClipboardPhase: onClipboardPhase,
                       onCopiedClipboard: onCopiedClipboard)
    }

    static func read(copyFallback: Bool, triggerKeyCode: UInt16? = nil, environment: any SelectionEnvironment,
                     onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                     onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> String {
        try await capture(copyFallback: copyFallback, triggerKeyCode: triggerKeyCode, environment: environment,
                          onClipboardPhase: onClipboardPhase, onCopiedClipboard: onCopiedClipboard).text
    }

    static func capture(copyFallback: Bool, triggerKeyCode: UInt16? = nil, expectedWorkspacePID: Int32? = nil,
                        environment: any SelectionEnvironment,
                        onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                        onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> SelectionCapture {
        try Task.checkCancellation()
        let workspacePID = environment.frontmostPID
        if let expectedWorkspacePID, workspacePID != expectedWorkspacePID { throw SelectionCaptureError.focusChanged }
        guard environment.isTrusted else { throw AppError(.selectionPermission) }
        guard let pid = workspacePID else {
            throw AppError(.selectionSelectInApp)
        }
        let selection = await environment.selection(pid: pid)
        guard environment.frontmostPID == pid else { throw SelectionCaptureError.focusChanged }
        try Task.checkCancellation()
        if selection.focusState == .invalidated { throw SelectionCaptureError.focusChanged }
        if selection.focusState == .composing { throw SelectionCaptureError.composing }
        guard let target = selection.target else {
            throw AppError(.selectionUnknownFocus)
        }
        guard target.pid != environment.ownPID else { throw AppError(.selectionSelectInApp) }
        let source = SelectionSource(target: target, workspacePID: pid, environment: environment)
        switch (selection.focusState, selection.content) {
        case (.ordinary, .text), (.ordinary, .unavailable): try await source.verifySelection()
        default: try await source.verifyTarget()
        }
        try Task.checkCancellation()
        guard selection.focusState != .secure else { throw AppError(.selectionPassword) }
        guard selection.focusState == .ordinary else {
            throw AppError(.selectionUnknownSecurity)
        }
        let metadataGrace: Int
        switch selection.content {
        case .empty: throw AppError(.selectionEmpty)
        case .tooLarge: throw AppError(.selectionTooLarge)
        case .unavailable: throw AppError(.selectionUnavailable)
        case .text(let text): return .automatic(try checked(text))
        case .copy(let editor):
            guard copyFallback else { throw AppError(.selectionUnavailable) }
            metadataGrace = editor ? 3 : 0
        }
        let cancellation = SelectionCopyCancellation()
        return try await withTaskCancellationHandler {
            // An unstructured task does not inherit the caller's cancellation.
            // Once copy is posted, keep its original observation/restore lifetime.
            let transaction = Task { @MainActor in
                try await copiedSelection(target: target, workspacePID: pid, triggerKeyCode: triggerKeyCode,
                    metadataGracePolls: metadataGrace,
                    environment: environment, cancellation: cancellation,
                    onClipboardPhase: onClipboardPhase, onCopiedClipboard: onCopiedClipboard)
            }
            let result = await transaction.result
            try Task.checkCancellation()
            return .review(try result.get())
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func checked(_ text: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.selectionEmpty) }
        guard text.utf8.count <= SelectionCapture.maximumInputBytes else { throw AppError(.selectionTooLarge) }
        return text
    }

    private static func verifyTarget(_ target: SelectionTarget, workspacePID: Int32,
                                     environment: any SelectionEnvironment) async throws {
        guard environment.frontmostPID == workspacePID,
              await environment.isCurrent(target, checking: .target),
              environment.frontmostPID == workspacePID else {
            throw ValidationError("文本焦点已改变，请重新选中文本并按快捷键。")
        }
    }

    private static func copiedSelection(target: SelectionTarget, workspacePID: Int32,
                                        triggerKeyCode: UInt16?, metadataGracePolls: Int,
                                        environment: any SelectionEnvironment, cancellation: SelectionCopyCancellation,
                                        onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)?,
                                        onCopiedClipboard: ((SelectionCopyObservation) -> Void)?) async throws -> String {
        // Carbon fires on key-down. Don't send Command-C while the triggering chord is held.
        let releaseDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        for _ in 0..<100 {
            try cancellation.check()
            try await verifyTarget(target, workspacePID: workspacePID, environment: environment)
            if !environment.shortcutIsHeld(keyCode: triggerKeyCode) { break }
            if ContinuousClock.now >= releaseDeadline { break }
            try await environment.pause(milliseconds: 20)
        }
        guard !environment.shortcutIsHeld(keyCode: triggerKeyCode) else { throw ValidationError("请松开快捷键后重新触发，以便复制选中文本。") }
        try cancellation.check()
        var saved: ClipboardSnapshot?
        let marker = UUID().uuidString
        var ownedCount = 0
        var markerInstalled = false
        defer {
            if markerInstalled, let saved, environment.clipboard.changeCount == ownedCount { environment.restoreClipboard(saved) }
            onClipboardPhase?(.ended)
        }
        onClipboardPhase?(.began)
        try cancellation.check()
        try await verifyTarget(target, workspacePID: workspacePID, environment: environment)
        try cancellation.check()
        // Do not suspend between snapshot and posting: a clipboard write during
        // asynchronous focus verification must become the snapshot we restore.
        saved = environment.clipboardSnapshot()
        guard environment.frontmostPID == workspacePID else { throw ValidationError("已切换应用，请重新选中文本并按快捷键。") }
        environment.installMarker(marker)
        markerInstalled = true
        ownedCount = environment.clipboard.changeCount
        // This lock defines the atomic cancellation boundary: cancellation that
        // wins it prevents posting; once posting wins, polling is allowed to drain.
        try cancellation.post { try environment.sendCopy(pid: target.pid) }
        var changed = false
        var firstTextPoll: Int?
        var focusError: Error?
        let copyDeadline = ContinuousClock.now.advanced(by: .milliseconds(1200))
        for poll in 0..<40 {
            try await environment.pause(milliseconds: 30)
            if focusError == nil {
                do { try await verifyTarget(target, workspacePID: workspacePID, environment: environment) }
                catch { focusError = error }
            }
            let clipboard = environment.clipboard
            if let focusError {
                // A posted copy may still arrive after focus is lost. Do not
                // restore the marker early and let that late write overwrite it.
                // New writes now have uncertain ownership, so preserve them.
                if clipboard.changeCount != ownedCount || ContinuousClock.now >= copyDeadline || poll == 39 {
                    throw focusError
                }
                continue
            }
            guard clipboard.isStable else {
                if ContinuousClock.now >= copyDeadline { break }
                continue
            }
            if clipboard.changeCount != ownedCount {
                ownedCount = clipboard.changeCount
                changed = true
            }
            if changed, let text = clipboard.text, text != marker {
                onCopiedClipboard?(.init(types: clipboard.types, text: text, customData: clipboard.customData))
                if firstTextPoll == nil { firstTextPoll = poll }
                switch EditorClipboardMetadata.inspect(clipboard.customData) {
                case .emptySelection:
                    throw ValidationError("当前没有选中的文本。编辑器复制的整行不会被读取。")
                case .invalid:
                    throw ValidationError("编辑器提供的复制元数据无效或矛盾，请重新选择并复制。")
                case .absent:
                    // Electron's native copy workaround and extensions may only write text.
                    // Give delayed metadata a short opportunity, then accept the fresh copy.
                    if poll - (firstTextPoll ?? poll) < metadataGracePolls,
                       ContinuousClock.now < copyDeadline { continue }
                case .selection: break
                }
                return try checked(text)
            }
            if ContinuousClock.now >= copyDeadline { break }
        }
        if changed { throw ValidationError("选择的内容不是文本，或复制尚未完成。") }
        throw ValidationError("未能复制选中文本。请确认当前应用支持 ⌘C 且已选中文本。")
    }
}

enum SelectionCheck { case target, selection }

/// AX focus can belong to a nonactivating panel in a different process.
@MainActor struct SelectionSource {
    let target: SelectionTarget
    let workspacePID: Int32
    let environment: any SelectionEnvironment

    func verifyTarget() async throws { try await verify(.target) }
    func verifySelection() async throws { try await verify(.selection) }

    private func verify(_ check: SelectionCheck) async throws {
        guard environment.frontmostPID == workspacePID,
              await environment.isCurrent(target, checking: check),
              environment.frontmostPID == workspacePID else { throw SelectionCaptureError.focusChanged }
    }
}
