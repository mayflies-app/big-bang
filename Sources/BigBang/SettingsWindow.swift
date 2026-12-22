import AppKit
import BigBangCore

@MainActor final class SettingsWindow: NSWindow, TextEditorFocusWindow {
    let textEditorFocus = TextEditorWindowFocus()
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 710, height: 690),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = L10n.string(.settingsTitle)
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        minSize = NSSize(width: 680, height: 600)
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        center()
    }

    // Mouse wheels have no gesture phases. Treat closely spaced ticks as one
    // scroll, even when the moving page puts a focused prompt under the pointer.
    private var lastWheelTime: TimeInterval?
    weak var scrollingPrompt: NSScrollView?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            let unphased = event.phase.isEmpty && event.momentumPhase.isEmpty
            // Synthesized wheel events can arrive without a hardware timestamp.
            let timestamp = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
            let newBurst = lastWheelTime.map { timestamp - $0 > 0.3 } ?? true
            if event.phase.contains(.began) || (unphased && newBurst) || lastWheelTime == nil {
                scrollingPrompt = nil
                // The SwiftUI host can report a visibleRect larger than the editor.
                if let text = firstResponder as? SettingsEditingTextView,
                   let scroll = text.enclosingScrollView,
                   scroll.bounds.intersection(scroll.visibleRect).contains(scroll.convert(event.locationInWindow, from: nil)) {
                    scrollingPrompt = scroll
                }
            }
            lastWheelTime = timestamp
        } else if event.type == .leftMouseDown || event.type == .keyDown {
            lastWheelTime = nil
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }

    override func close() {
        lastWheelTime = nil
        scrollingPrompt = nil
        textEditorFocus.beginClose()
        defer { textEditorFocus.endClose() }
        super.close()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        textEditorFocus.prepareToShow()
        super.makeKeyAndOrderFront(sender)
        SettingsEditingTextView.requestFocus(in: contentView)
    }
}
