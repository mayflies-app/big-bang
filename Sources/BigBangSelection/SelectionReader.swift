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

struct SelectionClipboard: Sendable {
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

/// The first supported representation can be the receiving app's preferred one.
/// Preserve the order of both pasteboard items and each item's declared types.
struct ClipboardRepresentation: Equatable, Sendable {
    let type: String
    let data: Data
}
typealias ClipboardSnapshot = [[ClipboardRepresentation]]

/// OS boundary: tests exercise the same read/copy transaction without TCC or global input.
@MainActor protocol SelectionEnvironment {
    var isTrusted: Bool { get }
    var frontmostPID: Int32? { get }
    var ownPID: Int32 { get }
    func selection(pid: Int32) async -> AccessibilitySelection
    func isCurrent(_ target: SelectionTarget, checking: SelectionCheck) async -> Bool
    func shortcutIsHeld(keyCode: UInt16?) -> Bool
    var canPostCopy: Bool { get }
    var clipboardVersion: Int { get }
    func clipboardSnapshot() async throws -> ClipboardSnapshot
    var clipboard: SelectionClipboard { get async }
    func installMarker(_ marker: String, restoring snapshot: ClipboardSnapshot) throws -> Int
    func restoreClipboard(_ snapshot: ClipboardSnapshot, expectedVersion: Int) throws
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
                        waitForKeyRelease: (@MainActor () async -> Void)? = nil,
                        onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)? = nil,
                        onCopiedClipboard: ((SelectionCopyObservation) -> Void)? = nil) async throws -> SelectionCapture {
        try await Self.capture(copyFallback: copyFallback, triggerKeyCode: triggerKeyCode,
                               expectedWorkspacePID: expectedWorkspacePID, environment: environment,
                               waitForKeyRelease: waitForKeyRelease, onClipboardPhase: onClipboardPhase, onCopiedClipboard: onCopiedClipboard)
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
                        waitForKeyRelease: (@MainActor () async -> Void)? = nil,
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
        switch selection.content {
        case .empty: throw AppError(.selectionEmpty)
        case .tooLarge: throw AppError(.selectionTooLarge)
        case .unavailable: throw AppError(.selectionUnavailable)
        case .text(let text): return .automatic(try checked(text))
        case .copy(let editor):
            guard copyFallback else { throw AppError(.selectionUnavailable) }
            guard environment.canPostCopy else { throw AppError(.selectionCopyUnavailable) }
            let copy = SelectionCopyTransaction(source: source, triggerKeyCode: triggerKeyCode,
                                                isEditor: editor, onClipboardPhase: onClipboardPhase,
                                                onCopiedClipboard: onCopiedClipboard)
            return .review(try checked(await copy.read(waitForKeyRelease: waitForKeyRelease)))
        }
    }

    private static func checked(_ text: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.selectionEmpty) }
        guard text.utf8.count <= SelectionCapture.maximumInputBytes else { throw AppError(.selectionTooLarge) }
        return text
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
