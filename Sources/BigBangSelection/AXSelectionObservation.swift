import AppKit
import ApplicationServices

/// The same field can stay focused in an inactive application. Track activation
/// separately so that moving away and back still invalidates the original read.
@MainActor final class WorkspaceSelectionObservation {
    private let center: NotificationCenter
    private var token: NSObjectProtocol?
    private(set) var changed = false

    init(pid: pid_t, center: NotificationCenter) {
        self.center = center
        token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != pid { MainActor.assumeIsolated { self?.changed = true } }
        }
    }

    deinit { if let token { center.removeObserver(token) } }
}

/// A one-shot invalidation latch. A return to the original focus or selection
/// must not make a previous capture valid again. No text enters the callback.
final class AXSelectionObservation: @unchecked Sendable {
    private final class Context {
        @MainActor var changed = false
    }

    // Registration runs on the AX worker. Delivery and source removal share the
    // main run loop, so a callback cannot race with release of its refcon.
    private final class Registration: @unchecked Sendable {
        let observer: AXObserver
        let context = Context()
        init(_ observer: AXObserver) { self.observer = observer }
    }

    private let registration: Registration
    @MainActor var changed: Bool { registration.context.changed }

    init?(pid: pid_t, element: AXUIElement, deadline: ContinuousClock.Instant) {
        // Never spend the entire remaining capture budget on optional notifications.
        guard ContinuousClock.now.advanced(by: .milliseconds(20)) < deadline else { return nil }
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            MainActor.assumeIsolated {
                Unmanaged<Context>.fromOpaque(refcon).takeUnretainedValue().changed = true
            }
        }, &observer)
        guard status == .success, let observer else { return nil }
        let registration = Registration(observer)
        let context = Unmanaged.passUnretained(registration.context).toOpaque()
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        func subscribe(_ source: AXUIElement, _ name: String) -> Bool {
            guard ContinuousClock.now.advanced(by: .milliseconds(20)) < deadline,
                  AXUIElementSetMessagingTimeout(source, 0.008) == .success else { return false }
            return AXObserverAddNotification(observer, source, name as CFString, context) == .success
        }
        let app = AXUIElementCreateApplication(pid)
        let selection = subscribe(element, kAXSelectedTextChangedNotification)
        let focus = subscribe(app, kAXFocusedUIElementChangedNotification)
        let window = subscribe(app, kAXFocusedWindowChangedNotification)
        let destroyed = subscribe(element, kAXUIElementDestroyedNotification)
        guard selection || focus || window || destroyed else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            return nil
        }
        self.registration = registration
    }

    deinit {
        let registration = registration
        DispatchQueue.main.async {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration.observer), .commonModes)
            // AXObserver unregisters its notifications on release.
            withExtendedLifetime(registration.context) {}
        }
    }
}
