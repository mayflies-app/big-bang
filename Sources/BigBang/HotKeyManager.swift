import AppKit
import Carbon
import BigBangCore

@MainActor final class HotKeyManager {
    /// One release per Carbon press. A release can arrive while AX is still reading.
    /// This only wakes the copy path, which rechecks the physical key and modifiers.
    @MainActor final class Release {
        private var released: Bool?
        private var sleeper: Task<Void, Never>?

        fileprivate func finish(delivered: Bool) {
            released = delivered
            sleeper?.cancel()
        }

        func wait() async -> Bool {
            if let released { return released }
            guard !Task.isCancelled, sleeper == nil else { return false }
            // Lost Carbon releases must not disable the physical-state fallback.
            let timeout = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(200)) }
            sleeper = timeout
            await withTaskCancellationHandler {
                await timeout.value
            } onCancel: {
                timeout.cancel()
            }
            sleeper = nil
            return released == true
        }
    }

    private var pending: [UInt32: Release] = [:]
    private(set) var currentRelease: Release?
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var presets: [Preset] = []
    private var paused = false
    var onTrigger: ((Preset) -> Void)?
    private let signature: OSType = 0x42424E47

    init() {
        let specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(context).takeUnretainedValue()
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated { manager.handle(id, released: released) }
            return noErr
        }, specs.count, specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func register(_ newPresets: [Preset]) throws {
        if paused || (refs.count == newPresets.count && presets.elementsEqual(newPresets, by: { $0.shortcut == $1.shortcut })) {
            presets = newPresets
            return
        }
        let old = presets
        unregister()
        do { try install(newPresets) }
        catch {
            unregister()
            try? install(old)
            throw error
        }
    }
    func pause() {
        guard !paused else { return }
        paused = true
        let saved = presets
        unregister()
        presets = saved
    }
    func resume() throws {
        guard paused else { return }
        paused = false
        let saved = presets
        unregister()
        do { try install(saved) }
        catch { unregister(); presets = saved; throw error }
    }
    private func install(_ list: [Preset]) throws {
        for (index, preset) in list.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: signature, id: UInt32(index + 1))
            let status = RegisterEventHotKey(preset.shortcut.keyCode, preset.shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { throw AppError(.errorShortcut, preset.shortcut.label, String(status)) }
            refs.append(ref)
        }
        presets = list
    }
    private func unregister() {
        for release in pending.values { release.finish(delivered: false) }
        pending.removeAll()
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll(); presets.removeAll()
    }
    private func handle(_ id: EventHotKeyID, released: Bool) {
        guard !paused, id.signature == signature, id.id > 0, Int(id.id) <= presets.count else { return }
        if released {
            pending.removeValue(forKey: id.id)?.finish(delivered: true)
            return
        }
        let signal = Release()
        pending.updateValue(signal, forKey: id.id)?.finish(delivered: false)
        currentRelease = signal
        defer { currentRelease = nil }
        onTrigger?(presets[Int(id.id) - 1])
    }
}
