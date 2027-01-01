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
    // Carbon can deliver an already queued event after unregistering the key.
    // Never reuse a row index as its registration ID.
    private var registrations: [(id: UInt32, ref: EventHotKeyRef)] = []
    private var nextID: UInt32 = 0
    func registeredID(at index: Int) -> UInt32? {
        registrations.indices.contains(index) ? registrations[index].id : nil
    }
    private var handlerStatus = OSStatus(noErr)
    private struct Binding: Equatable {
        let id: UUID?
        let shortcut: Shortcut
    }
    // Desired bindings survive a recorder pause or a failed rollback. The
    // registrations array only describes Carbon handles we currently own.
    private var bindings: [Binding] = []
    private var paused = false
    var onSearch: (() -> Void)?
    var onInvoke: ((PresetInvocation) -> Void)?
    private nonisolated static let signature: OSType = 0x42424E47

    init() {
        let specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            guard id.signature == HotKeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(context).takeUnretainedValue()
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated { manager.handle(id, released: released) }
            return noErr
        }, specs.count, specs, Unmanaged.passUnretained(self).toOpaque(), nil)
    }
    func register(_ presets: [Preset], search: Shortcut = .unbound) throws {
        var newBindings = presets.filter { $0.shortcut != .unbound }.map { Binding(id: $0.id, shortcut: $0.shortcut) }
        if search != .unbound && !presets.isEmpty { newBindings.append(Binding(id: nil, shortcut: search)) }
        if paused { bindings = newBindings; return }
        guard bindings != newBindings || registrations.count != newBindings.count else { return }
        unregister()
        do { try install(newBindings) }
        catch {
            try install(bindings)
            throw error
        }
        bindings = newBindings
    }
    func pause() {
        guard !paused else { return }
        paused = true
        unregister()
    }
    func resume() throws {
        guard paused else { return }
        paused = false
        try install(bindings)
    }
    private func install(_ list: [Binding]) throws {
        for binding in list {
            var ref: EventHotKeyRef?
            nextID &+= 1
            if nextID == 0 { nextID = 1 }
            guard handlerStatus == noErr else {
                throw AppError.shortcutRegistration(binding.shortcut, handlerStatus)
            }
            let id = EventHotKeyID(signature: Self.signature, id: nextID)
            let status = RegisterEventHotKey(binding.shortcut.keyCode, binding.shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else {
                // Rollback and resume can fail halfway through just like a new registration.
                unregister()
                throw AppError.shortcutRegistration(binding.shortcut, status)
            }
            registrations.append((id.id, ref))
        }
    }
    private func unregister() {
        for release in pending.values { release.finish(delivered: false) }
        pending.removeAll()
        for registration in registrations { UnregisterEventHotKey(registration.ref) }
        registrations.removeAll()
    }
    private func handle(_ id: EventHotKeyID, released: Bool) {
        guard !paused,
              let index = registrations.firstIndex(where: { $0.id == id.id }),
              bindings.indices.contains(index) else { return }
        if released {
            pending.removeValue(forKey: id.id)?.finish(delivered: true)
            return
        }
        let binding = bindings[index]
        guard let presetID = binding.id else { onSearch?(); return }
        let signal = Release()
        pending.updateValue(signal, forKey: id.id)?.finish(delivered: false)
        let release = PresetInvocation.KeyRelease(code: UInt16(exactly: binding.shortcut.keyCode), wait: signal.wait)
        onInvoke?(PresetInvocation(id: presetID, keyRelease: release))
    }
}
