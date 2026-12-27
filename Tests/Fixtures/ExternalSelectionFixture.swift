import AppKit

/// Separate AppKit process used only by native selection checks. The default is
/// the original ordinary window; explicit modes exercise nonactivating focus and
/// native copy fallback without reading credentials, pasteboard contents or network.
@MainActor private final class ExternalSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hide only the AX selection surface in copy-only mode. The native selection
/// writer exports to a dedicated board so timeouts cannot affect user data.
@MainActor private final class ExternalSelectionTextView: NSTextView {
    var copyBoard: NSPasteboard?
    var copyCountURL: URL?
    private var copyCount = 0
    var copyOnly: Bool { copyBoard != nil }

    override func accessibilitySelectedText() -> String? {
        copyOnly ? nil : super.accessibilitySelectedText()
    }

    override func accessibilitySelectedTextRange() -> NSRange {
        // Model a control that exposes a caret without selected text. NSNotFound
        // is a malformed range and must prevent the production reader from copying.
        copyOnly ? NSRange(location: 0, length: 0) : super.accessibilitySelectedTextRange()
    }

    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        copyOnly ? nil : super.accessibilitySelectedTextRanges()
    }

    override func copy(_ sender: Any?) {
        guard let copyBoard, let copyCountURL else { return }
        copyCount += 1
        try? String(copyCount).write(to: copyCountURL, atomically: true, encoding: .utf8)
        copyBoard.clearContents()
        _ = writeSelection(to: copyBoard, types: writablePasteboardTypes)
        // Keep the source busy after writing, like an app finishing an expensive
        // copy. The reader must revalidate the selection before claiming it.
        Thread.sleep(forTimeInterval: 0.105)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // A nonactivating panel can own input while another app owns the menu
        // bar. Dispatch this real local shortcut through NSTextView's copy path.
        if window?.isKeyWindow == true, window?.firstResponder === self, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            copy(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class ExternalSelectionFixtureDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var textView: NSTextView?
    private var readyTask: Task<Void, Never>?
    private var eventMonitor: Any?
    private var mouseDownCount = 0
    private var mouseUpCount = 0
    private var keyDownCount = 0
    private var keyUpCount = 0
    private let readyURL: URL
    private let nonactivating: Bool
    private let copyBoard: NSPasteboard?
    private let originalWorkspacePID: pid_t?
    private let selectedText = "外部原始选区"

    init(readyURL: URL, nonactivating: Bool = false, copyBoard: NSPasteboard? = nil,
         originalWorkspacePID: pid_t? = nil) {
        self.readyURL = readyURL
        self.nonactivating = nonactivating
        self.copyBoard = copyBoard
        self.originalWorkspacePID = originalWorkspacePID
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown:
                self.mouseDownCount += 1
                fputs("fixture-event type=mouseDown count=\(self.mouseDownCount) modifiers=\(event.modifierFlags.rawValue)\n", stderr)
            case .leftMouseUp:
                self.mouseUpCount += 1
                fputs("fixture-event type=mouseUp count=\(self.mouseUpCount) modifiers=\(event.modifierFlags.rawValue)\n", stderr)
            case .keyDown where event.keyCode == 79:
                self.keyDownCount += 1
                fputs("fixture-event type=keyDown keyCode=79 count=\(self.keyDownCount) modifiers=\(event.modifierFlags.rawValue)\n", stderr)
            case .keyUp where event.keyCode == 79:
                self.keyUpCount += 1
                fputs("fixture-event type=keyUp keyCode=79 count=\(self.keyUpCount) modifiers=\(event.modifierFlags.rawValue)\n", stderr)
            default: break
            }
            return event
        }
        let window: NSWindow
        if nonactivating {
            let panel = ExternalSelectionPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 160),
                                               styleMask: [.titled, .closable, .nonactivatingPanel],
                                               backing: .buffered, defer: false)
            panel.hidesOnDeactivate = false
            panel.level = .floating
            window = panel
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 160),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        }
        window.title = "External Selection Fixture"
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        let secure = CommandLine.arguments.contains("--secure-field")
        let multiple = CommandLine.arguments.contains("--multiple-ranges")
        let textView: NSTextView
        let ranges: [NSRange]
        if secure {
            let field = NSSecureTextField(frame: NSRect(x: 24, y: 62, width: 352, height: 28))
            field.stringValue = selectedText
            window.contentView?.addSubview(field)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { NSApp.terminate(nil); return }
            textView = editor
            ranges = [NSRange(location: 0, length: selectedText.utf16.count)]
        } else {
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 160))
            scrollView.autoresizingMask = [.width, .height]
            scrollView.hasVerticalScroller = true
            if nonactivating || copyBoard != nil {
                let native = ExternalSelectionTextView(frame: scrollView.contentView.bounds)
                native.copyBoard = copyBoard
                native.copyCountURL = readyURL.appendingPathExtension("copy-count")
                textView = native
            } else {
                textView = NSTextView(frame: scrollView.contentView.bounds)
            }
            textView.autoresizingMask = [.width, .height]
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = .systemFont(ofSize: 18)
            textView.textContainerInset = NSSize(width: 20, height: 24)
            textView.string = multiple ? "外部🌏略过原始选区" : selectedText
            let document = textView.string as NSString
            ranges = multiple ? [document.range(of: "外部🌏"), document.range(of: "原始选区")] :
                [NSRange(location: 0, length: selectedText.utf16.count)]
            textView.setAccessibilityIdentifier("fixture.external-selection")
            scrollView.documentView = textView
            window.contentView = scrollView
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
        }
        self.textView = textView
        textView.setSelectedRanges(ranges.map(NSValue.init(range:)), affinity: .downstream, stillSelecting: false)
        if !nonactivating { NSApp.activate(ignoringOtherApps: true) }
        readyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                let workspacePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let correctWorkspace = self.nonactivating ?
                    (self.originalWorkspacePID != nil && self.originalWorkspacePID != ProcessInfo.processInfo.processIdentifier &&
                     workspacePID == self.originalWorkspacePID) :
                    workspacePID == ProcessInfo.processInfo.processIdentifier
                if correctWorkspace,
                   window.isVisible, window.isKeyWindow, window.firstResponder === textView,
                   textView.selectedRanges.map(\.rangeValue) == ranges {
                    window.displayIfNeeded()
                    do {
                        fputs("fixture-ready pid=\(ProcessInfo.processInfo.processIdentifier) windowNumber=\(window.windowNumber) frame=\(NSStringFromRect(window.frame))\n", stderr)
                        let json = try JSONSerialization.data(withJSONObject: [
                            "ready": true, "pid": ProcessInfo.processInfo.processIdentifier,
                            "workspacePID": workspacePID ?? -1, "windowNumber": window.windowNumber,
                            "selectedUTF16Length": ranges.reduce(0) { $0 + $1.length },
                            "rangeCount": ranges.count, "secure": secure,
                            "nonactivating": self.nonactivating, "copyOnly": self.copyBoard != nil,
                            "copyBoard": self.copyBoard?.name.rawValue ?? ""
                        ], options: [.sortedKeys])
                        try json.write(to: self.readyURL, options: .atomic)
                        if CommandLine.arguments.contains("--transient-selection") {
                            let command = self.readyURL.appendingPathExtension("change")
                            for _ in 0..<300 {
                                try await Task.sleep(for: .milliseconds(10))
                                guard FileManager.default.fileExists(atPath: command.path) else { continue }
                                let original = textView.selectedRange()
                                textView.setSelectedRange(NSRange(location: 1, length: 1))
                                try await Task.sleep(for: .milliseconds(40))
                                textView.setSelectedRange(original)
                                guard textView.selectedRange() == original, textView.window?.isKeyWindow == true else { return }
                                try Data().write(to: self.readyURL.appendingPathExtension("restored"), options: .atomic)
                                return
                            }
                        }
                    } catch {
                        fputs("Fixture readiness write failed: \(error.localizedDescription)\n", stderr)
                        NSApp.terminate(nil)
                    }
                    return
                }
            }
            fputs(self.nonactivating ? "Fixture did not retain the original frontmost app with its panel key and text selected\n" :
                  "Fixture did not become frontmost with its text selected\n", stderr)
            NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        readyTask?.cancel()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }
}

@main enum ExternalSelectionFixtureApplication {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--ready"), arguments.indices.contains(index + 1) {
            let nonactivating = arguments.contains("--nonactivating")
            let originalWorkspacePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let app = NSApplication.shared
            app.setActivationPolicy(nonactivating ? .accessory : .regular)
            var board: NSPasteboard?
            if let position = arguments.firstIndex(of: "--copy-only") {
                guard arguments.indices.contains(position + 1), let id = UUID(uuidString: arguments[position + 1]) else { exit(2) }
                board = NSPasteboard(name: .init("BigBang.selection.\(id.uuidString)"))
            }
            let delegate = ExternalSelectionFixtureDelegate(readyURL: URL(fileURLWithPath: arguments[index + 1]),
                nonactivating: nonactivating, copyBoard: board,
                originalWorkspacePID: originalWorkspacePID)
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        } else {
            fputs("Usage: ExternalSelectionFixture --ready /absolute/path/ready.json [--nonactivating] [--copy-only BOARD_UUID] [--multiple-ranges|--secure-field|--transient-selection]\n", stderr)
            exit(2)
        }
    }
}
