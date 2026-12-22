import Foundation
import BigBangCore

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

/// A copy can supply a draft, never authority to start a model request.
@MainActor struct SelectionCopyTransaction {
    let source: SelectionSource
    let triggerKeyCode: UInt16?
    let isEditor: Bool
    let onClipboardPhase: (@MainActor (SelectionClipboardPhase) -> Void)?
    let onCopiedClipboard: ((SelectionCopyObservation) -> Void)?
    private var environment: any SelectionEnvironment { source.environment }

    func read(waitForKeyRelease: (@MainActor () async -> Void)?) async throws -> String {
        try await waitForRelease(waitForKeyRelease)
        let cancellation = SelectionCopyCancellation()
        return try await withTaskCancellationHandler {
            // Once posted, observe and restore even if the note has been closed.
            let transaction = Task { @MainActor in try await copy(cancellation) }
            let result = await transaction.result
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func waitForRelease(_ signal: (@MainActor () async -> Void)?) async throws {
        let releaseDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        // Carbon reports release of the hotkey before all modifiers are necessarily up.
        if environment.shortcutIsHeld(keyCode: triggerKeyCode) { await signal?() }
        try Task.checkCancellation()
        for poll in 0..<100 {
            guard environment.frontmostPID == source.workspacePID else { throw SelectionCaptureError.focusChanged }
            if !environment.shortcutIsHeld(keyCode: triggerKeyCode) { return }
            if poll % 5 == 4 { try await source.verifyTarget() }
            if ContinuousClock.now >= releaseDeadline { break }
            try await environment.pause(milliseconds: 20)
            try Task.checkCancellation()
        }
        try requireReleased()
    }

    private func requireReleased() throws {
        guard !environment.shortcutIsHeld(keyCode: triggerKeyCode) else {
            throw AppError(.selectionReleaseShortcut)
        }
    }

    private func copy(_ cancellation: SelectionCopyCancellation) async throws -> String {
        try cancellation.check()
        defer { onClipboardPhase?(.ended) }
        onClipboardPhase?(.began)
        try cancellation.check()
        try await source.verifyTarget()
        try cancellation.check()
        let version = environment.clipboardVersion
        let saved: ClipboardSnapshot
        do { saved = try await environment.clipboardSnapshot() }
        catch {
            // A slow pasteboard provider or permission sheet can change focus.
            try await source.verifyTarget()
            throw error
        }
        try cancellation.check()
        // Materializing promised formats can block or prompt. Recheck focus after it,
        // then reject any clipboard change during those asynchronous AX calls.
        try await source.verifySelection()
        try requireReleased()
        guard environment.clipboardVersion == version else { throw AppError(.selectionClipboardChanged) }
        try cancellation.check()
        let marker = UUID().uuidString
        var ownedCount = try environment.installMarker(marker, restoring: saved)
        let outcome: Result<String, Error>
        do {
            try cancellation.post { try environment.sendCopy(pid: source.target.pid) }
            outcome = .success(try await observeCopy(marker: marker, ownedCount: &ownedCount))
        } catch { outcome = .failure(error) }
        // A later owner always wins, even when the observed text was usable.
        if environment.clipboardVersion == ownedCount {
            try environment.restoreClipboard(saved, expectedVersion: ownedCount)
        } else if case .success = outcome {
            throw AppError(.selectionClipboardChanged)
        }
        do { return try outcome.get() }
        catch let error as AppError {
            // Report a stale target instead of opening a draft over newer input.
            // Restoration failures above must keep their own diagnostic.
            try await source.verifyTarget()
            throw error
        }
    }

    private func observeCopy(marker: String, ownedCount: inout Int) async throws -> String {
        // The first editor text gets its own grace period even at the last
        // observation. Bound both scheduled sleeps and wall time spent on IPC.
        let copyBudget = 1200, metadataGrace = 90, pollInterval = 30
        var remaining = copyBudget
        var deadline = ContinuousClock.now.advanced(by: .milliseconds(copyBudget))
        var first: (text: String, version: Int)?
        var focusError: Error?
        var changed = false
        var poll = 0
        while remaining > 0 {
            let delay = min(remaining, poll == 0 ? 8 : pollInterval)
            try await environment.pause(milliseconds: delay)
            remaining -= delay
            let version = environment.clipboardVersion
            let last = remaining == 0 || ContinuousClock.now >= deadline
            defer { poll += 1 }
            if let focusError {
                // A late copy may still arrive after focus loss. Never claim it.
                if version != ownedCount || last { throw focusError }
                continue
            }
            if version != ownedCount { changed = true }
            // Pin a stable candidate before the first asynchronous AX check.
            // An unrelated write during that check cannot become the candidate.
            let candidate = changed ? await environment.clipboard : nil
            if let candidate, candidate.changeCount != version {
                throw AppError(.selectionClipboardChanged)
            }
            guard let board = candidate, board.isStable, let text = board.text, text != marker else {
                if let candidate, candidate.isStable {
                    if first != nil { throw AppError(.selectionClipboardChanged) }
                    // A cleared board can precede the editor's text. A populated
                    // non-text board ends this attempt before another writer arrives.
                    if !candidate.types.isEmpty { throw AppError(.selectionNotText) }
                }
                if last { break }
                if poll % 4 == 0 || environment.frontmostPID != source.workspacePID {
                    do { try await source.verifyTarget() }
                    catch {
                        if changed { throw error }
                        focusError = error
                    }
                }
                continue
            }
            let metadata = EditorClipboardMetadata.inspect(board.customData)
            if let first {
                let addedMetadata = metadata == .selection || metadata == .emptySelection
                guard first.text.utf8.elementsEqual(text.utf8), first.version == version || addedMetadata else {
                    throw AppError(.selectionClipboardChanged)
                }
            } else if isEditor, metadata == .absent {
                first = (text, version)
                remaining = metadataGrace
                deadline = ContinuousClock.now.advanced(by: .milliseconds(metadataGrace))
            }
            let waiting = first != nil && metadata == .absent && remaining > 0 && ContinuousClock.now < deadline
            if waiting && ownedCount == version && environment.frontmostPID == source.workspacePID { continue }
            try await source.verifySelection()
            guard environment.clipboardVersion == version else {
                // Only an editor adding metadata to identical text is
                // allowed to supersede the version seen before AX.
                if waiting { continue }
                throw AppError(.selectionClipboardChanged)
            }
            ownedCount = version
            onCopiedClipboard?(.init(types: board.types, text: text, customData: board.customData))
            switch metadata {
            case .emptySelection:
                throw AppError(.selectionWholeLine)
            case .invalid:
                throw AppError(.selectionInvalidMetadata)
            case .absent where waiting: continue
            case .absent, .selection: return text
            }
        }
        if changed { throw AppError(.selectionNotText) }
        throw AppError(.selectionCopyFailed)
    }
}
