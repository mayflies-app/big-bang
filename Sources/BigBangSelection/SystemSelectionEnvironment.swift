import AppKit
import ApplicationServices
import BigBangCore

@MainActor final class SystemSelectionEnvironment: SelectionEnvironment {
    private lazy var pasteboard = NSPasteboard.general
    private let expectedTargetPID: Int32?
    private var pending: (pid: Int32, task: Task<AXRead, Never>)?
    private var captured: AXRead?

    private struct AXRead: Sendable {
        var selection: AccessibilitySelection
        var focus: FocusSnapshot?
        var identity: AXFocusIdentity?
        var evidence = AXSelection.Evidence.unavailable
        var observation: AXSelectionObservation?
    }

    // Immutable AX handles are used only by bounded background AX requests.
    private struct FocusSnapshot: @unchecked Sendable {
        enum Origin { case system, application }
        let target: SelectionTarget
        let workspacePID: Int32
        let origin: Origin
        let element: AXUIElement
    }
    init(pasteboard: NSPasteboard? = nil, expectedTargetPID: Int32? = nil) {
        self.expectedTargetPID = expectedTargetPID
        if let pasteboard { self.pasteboard = pasteboard }
    }
    var isTrusted: Bool { AXIsProcessTrusted() }
    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var ownPID: Int32 { ProcessInfo.processInfo.processIdentifier }

    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    private var workspaceObservation: WorkspaceSelectionObservation?
    private var focusChanged: Bool { workspaceObservation?.changed == true || captured?.observation?.changed == true }

    func sourceIsCurrent() async -> Bool {
        guard let target = captured?.focus?.target else { return false }
        return await isCurrent(target, checking: .selection)
    }

    func endObservation() {
        captured = nil
        workspaceObservation = nil
    }

    func prepare(pid: Int32) {
        guard pending == nil else { return }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(120))
        workspaceObservation = WorkspaceSelectionObservation(pid: pid, center: NSWorkspace.shared.notificationCenter)
        let own = ownPID, expectedTargetPID = self.expectedTargetPID
        pending = (pid, Task.detached(priority: .userInitiated) {
            guard let focus = Self.resolveFocus(workspacePID: pid, deadline: deadline),
                  expectedTargetPID == nil || focus.target.pid == expectedTargetPID,
                  focus.target.pid != own else {
                return AXRead(selection: AccessibilitySelection(focusState: .unknown))
            }
            let element = focus.element
            let identity = Self.identity(focus, deadline: deadline)
            guard identity.state == .ordinary else {
                return AXRead(selection: AccessibilitySelection(target: focus.target, focusState: identity.state), focus: focus)
            }
            let observation = AXSelectionObservation(pid: focus.target.pid, element: element, deadline: deadline)
            let batch = Self.attributes(element, AXSelection.attributes(for: identity.role), deadline: deadline)
            var (selection, evidence) = AXSelection.decode(batch, identity: identity) { name, argument in
                Self.parameterized(element, name, argument, deadline: deadline)
            }
            selection.target = focus.target
            return AXRead(selection: selection, focus: focus, identity: identity, evidence: evidence, observation: observation)
        })
    }

    func selection(pid: Int32) async -> AccessibilitySelection {
        prepare(pid: pid)
        guard let pending, pending.pid == pid else { return AccessibilitySelection(focusState: .invalidated) }
        let result = await pending.task.value
        self.pending = nil
        captured = result
        if focusChanged { return AccessibilitySelection(focusState: .invalidated) }
        return result.selection
    }

    // Keep the content and final focus checks on one worker. The final query
    // resolves the live system focus after any potentially slow text lookups.
    func isCurrent(_ target: SelectionTarget, checking check: SelectionCheck) async -> Bool {
        guard !focusChanged, let capture = captured, let focus = capture.focus, focus.target == target,
              frontmostPID == focus.workspacePID else { return false }
        let matches = await Task.detached(priority: .userInitiated) {
            if check == .selection {
                guard let identity = capture.identity,
                      Self.matchesSelection(focus, identity: identity, evidence: capture.evidence) else { return false }
            }
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
            guard let current = Self.resolveFocus(workspacePID: focus.workspacePID, deadline: deadline),
                  current.target.pid == target.pid, current.origin == focus.origin else { return false }
            return CFEqual(focus.element, current.element)
        }.value
        return matches && captured?.focus?.target == target && !focusChanged && frontmostPID == focus.workspacePID
    }

    private nonisolated static func matchesSelection(_ focus: FocusSnapshot, identity: AXFocusIdentity,
                                                      evidence: AXSelection.Evidence) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(80))
        guard identity.matches(Self.identity(focus, deadline: deadline)) else { return false }
        let names = evidence.requiredAttributes
        guard !names.isEmpty else { return true }
        let batch = attributes(focus.element, names, deadline: deadline)
        return evidence.matches(batch) { name, argument in
            parameterized(focus.element, name, argument, deadline: deadline)
        }
    }

    private nonisolated static func resolveFocus(workspacePID: Int32,
                                                 deadline: ContinuousClock.Instant) -> FocusSnapshot? {
        guard systemTimeoutReady, ContinuousClock.now < deadline else { return nil }
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                                    kAXFocusedUIElementAttribute as CFString, &focused)
        if status == .success {
            return snapshot(focused, workspacePID: workspacePID, origin: .system)
        }
        // Nonactivating panels can hold keyboard focus while NSWorkspace still
        // names the underlying app. Never replace a valid system focus with that
        // app's old selection. Only an explicitly unavailable attribute permits
        // the legacy application lookup; messaging errors fail closed.
        guard status == .attributeUnsupported || status == .noValue else { return nil }
        let app = AXUIElementCreateApplication(workspacePID)
        let (appStatus, appFocused) = attribute(app, kAXFocusedUIElementAttribute, deadline: deadline)
        if appStatus == .success {
            return snapshot(appFocused, workspacePID: workspacePID, origin: .application)
        }
        return nil
    }

    private nonisolated static func snapshot(_ value: CFTypeRef?, workspacePID: Int32,
                                             origin: FocusSnapshot.Origin) -> FocusSnapshot? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(value, to: AXUIElement.self)
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return FocusSnapshot(target: .init(pid: pid, identity: UUID()),
                             workspacePID: workspacePID, origin: origin, element: element)
    }

    // Setting a timeout on the system-wide object changes the entire process.
    // Establish one fixed ceiling; shrinking deadlines apply only to individual handles.
    private nonisolated static let systemTimeoutReady =
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.04) == .success

    private nonisolated static func identity(_ focus: FocusSnapshot, deadline: ContinuousClock.Instant) -> AXFocusIdentity {
        let element = focus.element
        var batch = attributes(element, AXFocusIdentity.attributes, deadline: deadline)
        // CFNull does not distinguish lack of support from a failed safety check.
        if batch.values[kAXSubroleAttribute] == nil, batch.errors[kAXSubroleAttribute] == nil {
            batch.record(kAXSubroleAttribute, attribute(element, kAXSubroleAttribute, deadline: deadline))
        }
        return AXFocusIdentity(batch, systemFocus: focus.origin == .system)
    }

    private nonisolated static func attributes(_ element: AXUIElement, _ names: [String],
                                              deadline: ContinuousClock.Instant) -> AXAttributeBatch {
        let (status, raw): (AXError, CFArray?) = read(element, deadline: deadline) {
            AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &$0)
        }
        if status == .success, let slots = raw as? [AnyObject] {
            return AXAttributeBatch(names: names, slots: slots)
        }
        var result = AXAttributeBatch()
        guard status == .notImplemented || status == .attributeUnsupported else { return AXAttributeBatch(names: names) }
        for name in names { result.record(name, attribute(element, name, deadline: deadline)) }
        return result
    }

    private nonisolated static func parameterized(_ element: AXUIElement, _ name: String,
                                                 _ argument: CFTypeRef, deadline: ContinuousClock.Instant) -> CFTypeRef? {
        read(element, deadline: deadline) {
            AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &$0)
        }.1
    }

    private nonisolated static func setMessageTimeout(_ element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return false }
        let components = remaining.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        return AXUIElementSetMessagingTimeout(element, Float(min(0.04, seconds))) == .success
    }

    private nonisolated static func attribute(_ element: AXUIElement, _ name: String,
                                             deadline: ContinuousClock.Instant) -> (AXError, CFTypeRef?) {
        read(element, deadline: deadline) { AXUIElementCopyAttributeValue(element, name as CFString, &$0) }
    }

    // Retry only a failed IPC read, never a partial response, changed selection
    // or notification. Each attempt spends the same capture or validation budget.
    nonisolated static func read<Value>(_ element: AXUIElement, deadline: ContinuousClock.Instant,
                                        operation: (inout Value?) -> AXError) -> (AXError, Value?) {
        for _ in 0..<2 {
            guard setMessageTimeout(element, deadline: deadline) else { break }
            var value: Value?
            let status = operation(&value)
            if status != .cannotComplete { return (status, status == .success ? value : nil) }
        }
        return (.cannotComplete, nil)
    }

    func shortcutIsHeld(keyCode: UInt16?) -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        return !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty ||
            keyCode.map { CGEventSource.keyState(.combinedSessionState, key: $0) } == true
    }

    var canPostCopy: Bool { CGPreflightPostEventAccess() }
    var clipboardVersion: Int { pasteboard.changeCount }

    func clipboardSnapshot() async throws -> ClipboardSnapshot {
        // Promised formats may synchronously call another process. Open the
        // pasteboard by name on the worker and return only immutable data.
        let name = pasteboard.name.rawValue
        return try await Task.detached(priority: .userInitiated) {
            try Self.snapshot(NSPasteboard(name: .init(name)))
        }.value
    }

    private nonisolated static func snapshot(_ pasteboard: NSPasteboard) throws -> ClipboardSnapshot {
        let version = pasteboard.changeCount
        let unavailable = AppError(.selectionSnapshotFailed)
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny { throw unavailable }
        guard let items = pasteboard.pasteboardItems else { throw unavailable }
        let snapshot = try items.map { item in
            let types = item.types
            guard !types.isEmpty else { throw unavailable }
            return try types.map { type in
                guard let data = item.data(forType: type) else { throw unavailable }
                return ClipboardRepresentation(type: type.rawValue, data: data)
            }
        }
        guard pasteboard.changeCount == version else { throw unavailable }
        return snapshot
    }
    var clipboard: SelectionClipboard {
        get async {
            let name = pasteboard.name.rawValue
            return await Task.detached(priority: .userInitiated) {
                Self.candidate(NSPasteboard(name: .init(name)))
            }.value
        }
    }

    private nonisolated static func candidate(_ board: NSPasteboard) -> SelectionClipboard {
        let count = board.changeCount
        let text = board.string(forType: .string)
        let types = (board.types ?? []).map(\.rawValue)
        var customData: [String: Data] = [:]
        for name in types where EditorClipboardMetadata.supportedTypes.contains(name) {
            if let data = board.data(forType: .init(name)) { customData[name] = data }
        }
        return SelectionClipboard(changeCount: count, text: text, customData: customData, isStable: board.changeCount == count, types: types)
    }

    private func prepareLocalWrite() throws -> Int {
        // The snapshot cannot tell whether the previous owner restricted sharing.
        // Never republish its data to Universal Clipboard during restoration.
        let version = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard clipboardVersion == version else { throw AppError(.selectionClipboardChanged) }
        return version
    }

    func installMarker(_ marker: String, restoring snapshot: ClipboardSnapshot) throws -> Int {
        let type = NSPasteboard.PasteboardType("app.mayfiles.BigBang.selection-probe")
        let version = try prepareLocalWrite()
        guard pasteboard.setString(marker, forType: type),
              pasteboard.string(forType: type) == marker, clipboardVersion == version else {
            if clipboardVersion == version { try restoreClipboard(snapshot, expectedVersion: version) }
            throw AppError(.selectionClipboardChanged)
        }
        return version
    }

    func restoreClipboard(_ snapshot: ClipboardSnapshot, expectedVersion: Int) throws {
        let failed = AppError(.selectionRestoreFailed)
        let items = try snapshot.map { types -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for representation in types {
                guard item.setData(representation.data, forType: .init(representation.type)) else { throw failed }
            }
            return item
        }
        guard clipboardVersion == expectedVersion else { throw AppError(.selectionClipboardChanged) }
        _ = try prepareLocalWrite()
        guard items.isEmpty || pasteboard.writeObjects(items) else { throw failed }
    }
    func sendCopy(pid: Int32) throws {
        guard !focusChanged, let capturedFocus = captured?.focus, capturedFocus.target.pid == pid,
              frontmostPID == capturedFocus.workspacePID else {
            throw SelectionCaptureError.focusChanged
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false) else {
            throw AppError(.selectionCopyUnavailable)
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.postToPid(pid); up.postToPid(pid)
    }
    func pause(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
}
