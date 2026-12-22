import AppKit
import Carbon
import BigBangCore

@MainActor final class HotKeyManager {
    /// One release per Carbon press. A release can arrive while AX is still reading.
    /// This only wakes the copy path, which rechecks the physical key and modifiers.
    @MainActor private final class Release {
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
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private struct Binding {
        let id: UUID
        let shortcut: Shortcut
    }
    private var bindings: [Binding] = []
    private var paused = false
    var onInvoke: ((PresetInvocation) -> Void)?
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
    func register(_ presets: [Preset]) throws {
        let newBindings = presets.map { Binding(id: $0.id, shortcut: $0.shortcut) }
        if paused || (refs.count == newBindings.count && bindings.elementsEqual(newBindings, by: { $0.shortcut == $1.shortcut })) {
            bindings = newBindings
            return
        }
        let old = bindings
        unregister()
        do { try install(newBindings) }
        catch {
            unregister()
            try? install(old)
            throw error
        }
    }
    func pause() {
        guard !paused else { return }
        paused = true
        let saved = bindings
        unregister()
        bindings = saved
    }
    func resume() throws {
        guard paused else { return }
        paused = false
        let saved = bindings
        unregister()
        do { try install(saved) }
        catch { unregister(); bindings = saved; throw error }
    }
    private func install(_ list: [Binding]) throws {
        for (index, binding) in list.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: signature, id: UInt32(index + 1))
            let status = RegisterEventHotKey(binding.shortcut.keyCode, binding.shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { throw AppError(.errorShortcut, binding.shortcut.label, String(status)) }
            refs.append(ref)
        }
        bindings = list
    }
    private func unregister() {
        for release in pending.values { release.finish(delivered: false) }
        pending.removeAll()
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll(); bindings.removeAll()
    }
    private func handle(_ id: EventHotKeyID, released: Bool) {
        guard !paused, id.signature == signature, id.id > 0, Int(id.id) <= bindings.count else { return }
        if released {
            pending.removeValue(forKey: id.id)?.finish(delivered: true)
            return
        }
        let signal = Release()
        pending.updateValue(signal, forKey: id.id)?.finish(delivered: false)
        let binding = bindings[Int(id.id) - 1]
        let release = PresetInvocation.KeyRelease(code: UInt16(exactly: binding.shortcut.keyCode), wait: signal.wait)
        onInvoke?(PresetInvocation(id: binding.id, keyRelease: release))
    }
}
