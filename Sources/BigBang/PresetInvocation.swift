import AppKit
import BigBangCore
import BigBangSelection

/// A request identifies the saved action. Only the event that actually held
/// a key can supply a release signal for clipboard fallback.
struct PresetInvocation {
    struct KeyRelease {
        let code: UInt16?
        let wait: @MainActor () async -> Bool
    }

    let id: UUID
    var keyRelease: KeyRelease?

    func resolve(in presets: [Preset]) -> Preset? {
        presets.first { $0.id == id }
    }

    @MainActor func capture(using reader: SelectionReader, copyFallback: Bool, workspacePID: Int32,
                            clipboardPhase: @escaping @MainActor (SelectionClipboardPhase) -> Void) async throws -> SelectionCapture {
        try await reader.capture(copyFallback: copyFallback, triggerKeyCode: keyRelease?.code,
                                 expectedWorkspacePID: workspacePID,
                                 waitForKeyRelease: { _ = await keyRelease?.wait() },
                                 onClipboardPhase: clipboardPhase)
    }
}
