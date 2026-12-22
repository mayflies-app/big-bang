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

@MainActor final class PresetMenu: NSObject {
    var onInvoke: ((PresetInvocation) -> Void)?

    func append(_ presets: [Preset], to menu: NSMenu) {
        menu.addItem(withTitle: L10n.string(presets.isEmpty ? .presetEmpty : .menuPresets), action: nil, keyEquivalent: "")
        for preset in presets {
            let item = menu.addItem(withTitle: "\(preset.name)    \(preset.shortcut.label)",
                                    action: #selector(invoke(_:)), keyEquivalent: "")
            item.representedObject = preset.id
            item.target = self
        }
    }

    @objc private func invoke(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        onInvoke?(PresetInvocation(id: id))
    }
}
