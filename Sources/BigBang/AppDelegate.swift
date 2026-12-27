import AppKit
import SwiftUI
import Carbon
import BigBangCore
import BigBangNetworking
import BigBangSelection
import UniformTypeIdentifiers

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private(set) var statusItem: NSStatusItem!
    private let mode: LaunchMode
    let store: SettingsStore
    private var canCreateNote: Bool { stickies.count < 8 }
    let hotKeys = HotKeyManager()
    private let presetMenu = PresetMenu()
    private(set) lazy var searchPanel = PresetSearchPanel()
    private var preparingSearch = false
    private var settingsWindow: NSWindow?
    private var settingsEditor: SettingsEditor?
    private(set) var stickies: [UUID: StickyWindow] = [:]
    private(set) var reading = false
    private(set) var credentialRevision = UUID()
    private(set) var quitAfterCopy = false

    struct TriggerContext {
        let configuration: Configuration
        let credentialRevision: UUID

        /// The user can deliberately switch the note to another preset while
        /// capturing. A settings refresh must not silently rewrite its instructions.
        func reviewHint(invoked: Preset, selected: Preset, current: Self) -> L10n.Key? {
            let latest = current.configuration
            guard credentialRevision == current.credentialRevision,
                  configuration.apiBaseURL.utf8.elementsEqual(latest.apiBaseURL.utf8),
                  configuration.apiMode == latest.apiMode, configuration.model.utf8.elementsEqual(latest.model.utf8)
            else { return .inputServiceChanged }

            // A switch to Direct Input during AX capture must still wait for an
            // explicit submission. This check also runs after credential lookup.
            guard !selected.directInput else { return .inputPresetChanged }
            let original = selected.id == invoked.id ? invoked : configuration.presets.first { $0.id == selected.id }
            guard let original, let saved = latest.presets.first(where: { $0.id == selected.id }),
                  configuration.language == latest.language, configuration.sharedDocumentPrefix == latest.sharedDocumentPrefix,
                  configuration.includeShortText == latest.includeShortText,
                  [selected, saved].allSatisfy({ candidate in
                      original.prompt.utf8.elementsEqual(candidate.prompt.utf8) && original.builtIn == candidate.builtIn &&
                      original.directInput == candidate.directInput &&
                      original.effectiveModel(in: configuration).utf8.elementsEqual(candidate.effectiveModel(in: latest).utf8) &&
                      (original.customReasoning ? original.reasoning : configuration.reasoning) ==
                      (candidate.customReasoning ? candidate.reasoning : latest.reasoning)
                  }) else { return .inputPresetChanged }
            return nil
        }
    }
    var triggerContext: TriggerContext {
        TriggerContext(configuration: store.configuration, credentialRevision: credentialRevision)
    }
    private lazy var loginItems = LoginItemService.controller()

    init(mode: LaunchMode) {
        self.mode = mode
        store = SettingsStore(defaults: mode.isFixture ? nil : .standard) {
            // Diagnostics must have a saved destination before consulting Keychain.
            mode == .diagnostic || Keychain.mayHaveCredential()
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == .diagnostic {
            Task { @MainActor [self] in
                await LiveAPIDiagnostic.run(configuration: store.needsRecovery ? nil : store.configuration)
            }
            return
        }
        NSApp.setActivationPolicy(.accessory)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        setupMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let image = NSImage(systemSymbolName: "text.quote", accessibilityDescription: L10n.string(.appName))?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = ""
        statusItem.button?.imagePosition = .imageOnly
        rebuildMenu()
        if mode.isFixture {
            runVerification(mode)
            return
        }
        if !store.needsRecovery {
            enableCommands()
            if mode == .demo { showDemo(); return }
        }
        if !launchedAtLogin { showSettings() }
    }
    private func enableCommands() {
        guard !mode.isFixture, !store.needsRecovery else { return }
        bindPresetActions { [weak self] in self?.trigger($0) }
        ModelCache.shared.enableStatisticsPersistence(in: .standard)
        hotKeys.onSearch = { [weak self] in self?.searchPresets() }
        do { try hotKeys.register(store.configuration.presets, search: store.configuration.searchShortcut) }
        catch { notify(error.localizedDescription) }
    }
    private var launchedAtLogin: Bool {
        Self.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
    }
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
    func refreshLocalization(configuration: Configuration? = nil) {
        let configuration = configuration ?? store.configuration
        L10n.currentLanguage = configuration.language
        setupMainMenu()
        statusItem.button?.setAccessibilityLabel(L10n.string(.appName))
        rebuildMenu(configuration: configuration)
        settingsWindow?.title = L10n.string(.settingsTitle)
        for sticky in stickies.values { sticky.updateConfiguration(configuration) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ClipboardAccessGate.shared.isBusy else { return .terminateNow }
        // terminateLater can block main-queue continuations in AppKit's nested
        // run loop. Resume a normal quit only after restoration has finished.
        quitAfterCopy = true
        for note in stickies.values where note.model.capturingSelection { note.cancelSelectionCapture() }
        return .terminateCancel
    }

    func clipboardPhase(_ phase: SelectionClipboardPhase) {
        let gate = ClipboardAccessGate.shared
        switch phase {
        case .began: gate.begin()
        case .ended:
            gate.end()
            if quitAfterCopy, !gate.isBusy {
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsEditor?.flush()
        for sticky in stickies.values { sticky.model.stop() }
    }
    private func setupMainMenu() {
        let main = NSMenu()
        let app = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.string(.menuAppSettings), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.string(.menuQuitApp), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = appMenu; main.addItem(app)
        let file = NSMenuItem(title: L10n.string(.menuFile), action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: L10n.string(.menuFile))
        fileMenu.addItem(withTitle: L10n.string(.menuCloseWindow), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.submenu = fileMenu; main.addItem(file)
        let edit = NSMenuItem(title: L10n.string(.menuEdit), action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: L10n.string(.menuEdit))
        for (title, action, key) in [(L10n.Key.menuUndo, Selector(("undo:")), "z"), (.menuRedo, Selector(("redo:")), "Z"), (.menuCut, #selector(cutFromMenu(_:)), "x"),
                                     (.menuCopy, #selector(copyFromMenu(_:)), "c"), (.menuPaste, #selector(pasteFromMenu(_:)), "v"),
                                     (.menuSelectAll, #selector(NSText.selectAll(_:)), "a")] {
            let item = editMenu.addItem(withTitle: L10n.string(title), action: action, keyEquivalent: key)
            if action == Selector(("redo:")) { item.keyEquivalentModifierMask = [.command, .shift] }
            if clipboardAction(for: action) != nil { item.target = self }
        }
        edit.submenu = editMenu; main.addItem(edit); NSApp.mainMenu = main
    }
    private func clipboardAction(for action: Selector?) -> Selector? {
        switch action {
        case #selector(copyFromMenu(_:)): #selector(NSText.copy(_:))
        case #selector(cutFromMenu(_:)): #selector(NSText.cut(_:))
        case #selector(pasteFromMenu(_:)): #selector(NSText.paste(_:))
        default: nil
        }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(closeAll): return !stickies.isEmpty
        case #selector(showDemo): return canCreateNote
        case #selector(showSettings): return !mode.isFixture
        case #selector(searchPresets): return canSearch
        default: break
        }
        guard let action = clipboardAction(for: menuItem.action) else { return true }
        guard !ClipboardAccessGate.shared.isBusy, let target = NSApp.target(forAction: action) else { return false }
        let nativeItem = NSMenuItem(title: menuItem.title, action: action, keyEquivalent: menuItem.keyEquivalent)
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(nativeItem) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(nativeItem) }
        return true
    }
    private func forwardClipboardAction(_ action: Selector, sender: Any?) {
        guard !ClipboardAccessGate.shared.isBusy else { return }
        NSApp.sendAction(action, to: nil, from: sender)
    }
    @objc private func copyFromMenu(_ sender: Any?) { forwardClipboardAction(#selector(NSText.copy(_:)), sender: sender) }
    @objc private func cutFromMenu(_ sender: Any?) { forwardClipboardAction(#selector(NSText.cut(_:)), sender: sender) }
    @objc private func pasteFromMenu(_ sender: Any?) { forwardClipboardAction(#selector(NSText.paste(_:)), sender: sender) }
    func rebuildMenu(configuration: Configuration? = nil) {
        let configuration = configuration ?? store.configuration
        let menu = NSMenu()
        if store.needsRecovery {
            menu.addItem(withTitle: L10n.string(.recoveryMenu), action: #selector(showSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: L10n.string(.menuQuit), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            return
        }
        if !configuration.presets.isEmpty {
            let shortcut = configuration.searchShortcut
            let title = L10n.string(.presetSearch) + (shortcut == .unbound ? "" : "    " + shortcut.label)
            menu.addItem(withTitle: title, action: #selector(searchPresets), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        presetMenu.append(configuration.presets, to: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.string(.menuSettings), action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: L10n.string(.menuPreviewNote), action: #selector(showDemo), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.string(.menuCloseAllNotes), action: #selector(closeAll), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.string(.menuQuit), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }
    private var isComposing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }
    private var canSearch: Bool {
        !reading && !quitAfterCopy && !preparingSearch && !store.configuration.presets.isEmpty &&
            !searchPanel.isVisible && !isComposing
    }
    @objc func searchPresets() {
        guard canSearch, let source = NSWorkspace.shared.frontmostApplication else { return }
        let original = NSApp.keyWindow
        let sourceNote = focusedSticky
        let context = triggerContext
        preparingSearch = true
        Task { @MainActor [self] in
            defer { preparingSearch = false }
            // No text, clipboard or selection is requested until the user chooses a preset.
            let focus = sourceNote == nil ? await SelectionReader.searchFocus(workspacePID: source.processIdentifier) : nil
            guard !reading, !quitAfterCopy, NSWorkspace.shared.frontmostApplication == source,
                  NSApp.keyWindow === original, context.configuration == store.configuration,
                  context.credentialRevision == credentialRevision else { return }
            searchPanel.present(context.configuration.presets) { [weak self] id in
                // Let AppKit return keyboard focus to the source before reading AX.
                let presentation = self?.searchPanel.presentationID
                DispatchQueue.main.async {
                    guard let self, !self.preparingSearch, !self.searchPanel.isVisible,
                          presentation == self.searchPanel.presentationID,
                          NSWorkspace.shared.frontmostApplication == source,
                          context.configuration == self.store.configuration,
                          context.credentialRevision == self.credentialRevision else { return }
                    if let sourceNote {
                        guard let window = sourceNote.window, window === original, window.isVisible,
                              NSApp.keyWindow == nil || NSApp.keyWindow === window,
                              self.stickies.values.contains(where: { $0 === sourceNote }) else { return }
                        window.makeKey()
                        guard window.isKeyWindow else { return }
                    } else if NSApp.keyWindow !== original {
                        return
                    }
                    self.presetMenu.onInvoke?(PresetInvocation(id: id, searchFocus: focus))
                }
            }
        }
    }

    @objc func showSettings() {
        guard !mode.isFixture else { return }
        if store.needsRecovery {
            guard recoverSettings() else { return }
            refreshLocalization()
            enableCommands()
        }
        if settingsWindow == nil {
            let window = SettingsWindow()
            window.delegate = self
            settingsWindow = window
        }
        if settingsEditor == nil {
            settingsEditor = SettingsEditor(configuration: store.configuration, save: { [weak self] config, key in
                guard let self else { return }
                try config.validate()
                let old = self.store.configuration
                try self.hotKeys.register(config.presets, search: config.searchShortcut)
                do {
                    if !key.isEmpty {
                        try Keychain.save(key)
                        self.credentialDidChange()
                    }
                    try self.store.save(config)
                    if self.searchPanel.isVisible { self.searchPanel.dismiss() }
                } catch { try? self.hotKeys.register(old.presets, search: old.searchShortcut); throw error }
                ModelCache.shared.configurationDidChange(from: old, to: config)
                if old.language != config.language || old.presets != config.presets || old.searchShortcut != config.searchShortcut {
                    self.refreshLocalization()
                } else if old.resultCache != config.resultCache || NoteDestination(old) != NoteDestination(config) {
                    for note in self.stickies.values { note.updateConfiguration(config) }
                }
            }, deleteKey: { [weak self] in
                try Keychain.delete()
                self?.credentialDidChange()
            })
        }
        guard let settingsEditor else { return }
        do { settingsEditor.hasKey = !(try Keychain.read()).isEmpty }
        catch { settingsEditor.failure = AppError(catching: error) }
        if settingsWindow?.contentView == nil || settingsWindow?.contentView?.subviews.isEmpty == true {
            let content = NSHostingView(rootView: SettingsView(editor: settingsEditor, demo: { [weak self] in self?.showDemo() }, onRecordingChange: { [weak self] recording in
                guard let self else { return }
                if recording { self.hotKeys.pause() }
                else { do { try self.hotKeys.resume() } catch { self.notify(error.localizedDescription) } }
            }, loginItems: loginItems, readTestKey: { try Keychain.read() }))
            settingsWindow?.contentView = GlassSurface.wrap(content, cornerRadius: 12)
        }
        loginItems.refresh()
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func credentialDidChange() {
        if searchPanel.isVisible { searchPanel.dismiss() }
        credentialRevision = UUID()
        ModelCache.shared.invalidate()
    }
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow { settingsEditor?.finishEditing() }
    }
    func bindPresetActions(_ handler: ((PresetInvocation) -> Void)?) {
        let dispatch: ((PresetInvocation) -> Void)? = handler.map { invoke in
            { [weak self] invocation in
                guard let self, !self.preparingSearch, !self.searchPanel.isVisible,
                      !(NSApp.keyWindow is PresetSearchPanel) else { return }
                invoke(invocation)
            }
        }
        hotKeys.onInvoke = dispatch
        presetMenu.onInvoke = dispatch
    }
    private func trigger(_ invocation: PresetInvocation) {
        beginTrigger(invocation, readKey: { try Keychain.read() }, readAutomaticKey: {
            try await Task.detached(priority: .userInitiated) { try Keychain.read() }.value
        }, start: { sticky, configuration, key in
            sticky.model.start(configuration: configuration, key: key)
        }, failure: { [weak self] in self?.notify($0) })
    }
    // A nonactivating panel can own keyboard focus while another application remains frontmost.
    // Snapshot our focused note first; never ask that other application for a stale selection.
    private var focusedSticky: StickyWindow? {
        guard let window = NSApp.keyWindow else { return nil }
        return stickies.values.first { $0.window === window }
    }
    func beginTrigger(_ invocation: PresetInvocation, readKey: @escaping () throws -> String,
                              readAutomaticKey: (@MainActor () async throws -> String)? = nil,
                              expectedTargetPID: Int32? = nil,
                              start: @escaping (StickyWindow, Configuration, String) -> Void,
                              failure: @escaping (String) -> Void) {
        // Taking keyboard focus now could interrupt an in-flight copy and clipboard restoration.
        guard !reading, !quitAfterCopy, !isComposing, let preset = invocation.resolve(in: store.configuration.presets) else { return }
        guard canCreateNote else { failure(L10n.string(.noteLimit)); return }
        if preset.directInput {
            let sticky = createTriggeredSticky(preset, capturingSelection: false, readKey: readKey, start: start)
            sticky.window?.makeKeyAndOrderFront(nil)
            return
        }
        let focusedSticky = self.focusedSticky
        let focusedResult = focusedSticky?.model.reading.revision
        let workspacePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let context = triggerContext
        reading = true
        let reader = SelectionReader(expectedTargetPID: expectedTargetPID, searchFocus: invocation.searchFocus)
        if focusedSticky == nil, let workspacePID { reader.prepare(expectedWorkspacePID: workspacePID) }
        Task { @MainActor [self] in
            do {
                _ = try await prepareTriggeredSticky(preset, context: context, sourceNote: focusedSticky, selection: {
                    defer { self.reading = false }
                    if let focusedSticky {
                        guard focusedSticky.window?.isKeyWindow == true, focusedSticky.model.reading.revision == focusedResult else {
                            throw SelectionCaptureError.focusChanged
                        }
                        return .automatic(try await focusedSticky.selectedOutputTextSnapshot())
                    }
                    guard let workspacePID else { throw SelectionCaptureError.focusChanged }
                    return try await invocation.capture(using: reader, copyFallback: context.configuration.copyFallback,
                                                        workspacePID: workspacePID, clipboardPhase: self.clipboardPhase)
                }, readKey: readKey, readAutomaticKey: readAutomaticKey ?? { try readKey() }, sourceIsCurrent: { original in
                    if let focusedSticky {
                        guard focusedSticky.model.reading.revision == focusedResult,
                              let current = try? await focusedSticky.selectedOutputTextSnapshot() else { return false }
                        return current.utf8.elementsEqual(original.utf8)
                    }
                    return await reader.sourceIsCurrent()
                }, endObservation: reader.endObservation, start: start)
            } catch { failure(error.localizedDescription) }
        }
    }
    private func createTriggeredSticky(_ preset: Preset, capturingSelection: Bool, beside parent: NSWindow? = nil,
                                       readKey: @escaping () throws -> String,
                                       start: @escaping (StickyWindow, Configuration, String) -> Void) -> StickyWindow {
        let sticky = createSticky(preset: preset, source: "", capturingSelection: capturingSelection, beside: parent)
        sticky.configureProcessing(configuration: { [weak self] in self?.store.configuration ?? Configuration() },
                                   credentialRevision: { [weak self] in self?.credentialRevision },
                                   readKey: readKey, start: start)
        sticky.model.openChild = { [weak self, weak sticky] action in
            guard let self, let sticky, sticky.window?.isVisible == true,
                  !self.reading, !self.quitAfterCopy else { throw AppError(.statusReading) }
            guard self.canCreateNote else { throw AppError(.noteLimit) }
            let child = self.createTriggeredSticky(action.preset, capturingSelection: false, beside: sticky.window,
                                                   readKey: readKey, start: start)
            if case .question(let input) = action {
                let conversation = sticky.model.conversation ?? NoteConversation()
                conversation.attach(child, to: sticky, input: input)
            } else {
                child.model.draft = action.text
            }
            if !action.needsReview { child.model.submit?() }
            if child.model.awaitingInput { child.window?.makeKeyAndOrderFront(nil) }
            else { child.window?.orderFrontRegardless() }
        }
        return sticky
    }
    /// Show the note while the AX worker runs, preserving the source application's keyboard focus.
    func prepareTriggeredSticky(_ preset: Preset, context: TriggerContext, sourceNote: StickyWindow? = nil,
                                        selection: @escaping @MainActor () async throws -> SelectionCapture,
                                        readKey: @escaping () throws -> String,
                                        readAutomaticKey: @escaping @MainActor () async throws -> String,
                                        sourceIsCurrent: @escaping @MainActor (String) async -> Bool = { _ in true },
                                        endObservation: (() -> Void)? = nil,
                                        start: @escaping (StickyWindow, Configuration, String) -> Void) async throws -> StickyWindow {
        let sticky = createTriggeredSticky(preset, capturingSelection: true, readKey: readKey, start: start)
        // showWindow makes the panel key; orderFront alone leaves copying in the source app.
        sticky.window?.orderFrontRegardless()
        let capture = Task { @MainActor in try await selection() }
        sticky.cancelCapture = { capture.cancel() }
        let result = await withTaskCancellationHandler(operation: { await capture.result }, onCancel: { capture.cancel() })
        // SelectionReader's clipboard restoration runs before this result becomes available.
        sticky.cancelCapture = nil
        sticky.endSourceObservation = endObservation
        defer { sticky.stopObservingSource() }
        // Both capture and the Keychain lookup can finish after a close or manual takeover.
        func stillCapturing() -> Bool {
            guard sticky.model.capturingSelection else { return false }
            guard sticky.window?.isVisible == true else {
                sticky.model.finishCapture()
                return false
            }
            guard !Task.isCancelled, !sticky.captureCancelled else {
                sticky.model.finishCapture(needsInput: true)
                return false
            }
            return true
        }
        func reviewHint() -> L10n.Key? {
            let current = triggerContext
            let selected = sticky.model.preset
            if let sourceNote {
                let destination = NoteDestination(current.configuration, credentialRevision: current.credentialRevision)
                if sourceNote.model.reading.needsReview(for: destination, preset: selected) { return .inputServiceChanged }
            }
            return context.reviewHint(invoked: preset, selected: selected, current: current)
        }
        func draft(_ text: String = "", hint: L10n.Key? = nil) {
            sticky.model.draft = text
            sticky.model.captureHint = hint
            sticky.model.finishCapture(needsInput: true)
            sticky.window?.makeKeyAndOrderFront(nil)
        }
        guard stillCapturing() else { return sticky }
        switch result {
        case .failure(is CancellationError):
            sticky.model.finishCapture()
            sticky.window?.close()
            throw CancellationError()
        case .failure(is SelectionCaptureError):
            sticky.model.finishCapture()
            sticky.window?.close()
        case .failure(let error):
            let hint = (error as? AppError)?.key
            switch hint {
            case .selectionEmpty, .selectionNoteEmpty: draft()
            default: draft(hint: hint)
            }
        case .success(.review(let text)):
            draft(text, hint: .inputReviewClipboard)
        case .success(.automatic(let text)):
            guard NoteInput.hasContent(text) else {
                draft()
                return sticky
            }
            if let hint = reviewHint() {
                draft(text, hint: hint)
                return sticky
            }
            let credential: Result<String, Error>
            do { credential = .success(try await readAutomaticKey()) }
            catch { credential = .failure(error) }
            guard stillCapturing() else { return sticky }
            let current = await sourceIsCurrent(text)
            guard stillCapturing() else { return sticky }
            guard current else {
                sticky.model.finishCapture()
                sticky.window?.close()
                return sticky
            }
            do {
                if let hint = reviewHint() {
                    draft(text, hint: hint)
                    return sticky
                }
                let key = try credential.get()
                guard !store.configuration.requiresAPIKey || !key.isEmpty else { throw AppError(.apiKeyRequired) }
                sticky.model.acceptInput(text)
                sticky.model.reading.sentTo = NoteDestination(store.configuration, credentialRevision: credentialRevision)
                sticky.model.finishCapture()
                start(sticky, store.configuration, key)
            } catch {
                guard stillCapturing() else { return sticky }
                sticky.model.error = AppError(catching: error)
                draft(text)
            }
        }
        return sticky
    }
    @discardableResult func createSticky(preset: Preset, source: String, capturingSelection: Bool = false,
                                         beside parent: NSWindow? = nil, anchor: NSPoint? = nil) -> StickyWindow {
        let sticky = StickyWindow(preset: preset, source: source, capturingSelection: capturingSelection,
                                  beside: parent, anchor: anchor)
        sticky.updateConfiguration(store.configuration)
        track(sticky)
        return sticky
    }
    func track(_ sticky: StickyWindow) {
        let id = UUID()
        sticky.onClose = { [weak self] in self?.stickies.removeValue(forKey: id) }
        stickies[id] = sticky
    }
    @objc func closeAll() { for sticky in Array(stickies.values) { sticky.window?.close() } }
    @objc func showDemo() {
        guard canCreateNote else { return }
        let language = L10n.currentLanguage
        let sticky = createSticky(preset: Preset.defaults(for: language)[2], source: L10n.string(.demoSource, language: language))
        sticky.model.running = true; sticky.model.state = .demoRunning
        sticky.showWindow(nil); sticky.window?.orderFrontRegardless()
        Task { @MainActor [weak sticky] in
            let text = L10n.string(.demoOutput, language: language)
            let step = max(1, (text.count + 6) / 7)
            var remainder = text[...]
            while !remainder.isEmpty {
                let chunk = remainder.prefix(step)
                remainder = remainder.dropFirst(chunk.count)
                try? await Task.sleep(for: .milliseconds(180))
                guard let sticky, sticky.model.running else { return }
                sticky.model.output += chunk
            }
            sticky?.model.running = false; sticky?.model.state = .demoCompleted
        }
    }
    private func recoverSettings() -> Bool {
        // Never infer the destination of a saved credential from a broken archive.
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.string(store.needsBackup ? .errorSettings : .recoveryMissingTitle)
        alert.informativeText = L10n.string(store.needsBackup ? .recoveryDetail : .recoveryMissingDetail)
        alert.addButton(withTitle: L10n.string(store.needsBackup ? .recoveryBackup : .recoveryConfirm))
        alert.addButton(withTitle: L10n.string(.commonCancel))
        let endpoint = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        endpoint.placeholderString = L10n.string(.connectionBaseURL)
        endpoint.setAccessibilityLabel(endpoint.placeholderString)
        endpoint.setAccessibilityIdentifier("recovery.endpoint")
        alert.accessoryView = endpoint
        alert.window.initialFirstResponder = endpoint
        while alert.runModal() == .alertFirstButtonReturn {
            let url: String
            do { url = try APIEndpoint(endpoint.stringValue).normalizedURL }
            catch { notify(error.localizedDescription); continue }
            var backup: URL?
            if store.needsBackup {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "BigBang-Settings-Backup.plist"
                panel.allowedContentTypes = [.propertyList]
                guard panel.runModal() == .OK, let url = panel.url else { return false }
                backup = url
            }
            do {
                try store.recover(endpoint: url, backup: backup)
                return true
            } catch { notify(error.localizedDescription); return false }
        }
        return false
    }
    private func notify(_ message: String) {
        let alert = NSAlert(); alert.messageText = L10n.string(.appName); alert.informativeText = message
        alert.addButton(withTitle: L10n.string(.commonOk))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
