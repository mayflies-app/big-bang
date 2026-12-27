import AppKit
import SwiftUI
import Carbon
import Combine
import BigBangCore
import BigBangNetworking
import BigBangSelection

struct ShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: Shortcut
    let palette: SettingsPalette
    var language: AppLanguage = L10n.currentLanguage
    var onRecordingChange: (Bool) -> Void
    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.isBordered = false
        button.focusRingType = .none
        button.target = button; button.action = #selector(RecorderButton.beginRecording)
        return button
    }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.updateShortcutTitle(shortcut == .unbound ? L10n.string(.presetShortcutUnbound, language: language) : shortcut.label)
        button.palette = palette
        button.language = language
        button.onRecord = { shortcut = $0 }
        button.onRecordingChange = onRecordingChange
    }
    static func dismantleNSView(_ button: RecorderButton, coordinator: ()) { button.endRecording() }
}

final class RecorderButton: NSButton {
    var palette = SettingsPalette(dark: false) { didSet { updateTitlePresentation(); needsDisplay = true } }
    private let titleLabel = RecorderTitleLabel(labelWithString: "")
    override var title: String { didSet { updateTitlePresentation() } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureTitleLabel()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureTitleLabel()
    }
    private func configureTitleLabel() {
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setAccessibilityElement(false)
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateTitlePresentation()
    }
    private func updateTitlePresentation() {
        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: recording ? 10 : 12, weight: .medium)
        // A concrete color and native label avoid custom attributed-string measurement
        // in draw(_:), the call site identified by the recorded CoreText exceptions.
        titleLabel.textColor = palette.nativeText
    }
    var onRecord: ((Shortcut) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?
    var language: AppLanguage = L10n.currentLanguage {
        didSet { if recording { title = L10n.string(.presetRecordShortcut, language: language) } }
    }
    private var recording = false
    private var hovered = false
    private var previousTitle = ""
    private var monitor: Any?
    override var acceptsFirstResponder: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    func updateShortcutTitle(_ value: String) {
        if !recording { title = value }
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted
    }
    override func draw(_ dirtyRect: NSRect) {
        let focused = window?.firstResponder === self
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        (hovered ? palette.nativeHover : palette.nativeField).setFill(); outline.fill()
        (focused || recording ? palette.nativeAccent : palette.nativeBorder).setStroke()
        outline.lineWidth = focused || recording ? 1.5 : 1; outline.stroke()
    }
    @objc func beginRecording() {
        guard !recording, let window, window.isKeyWindow, window.makeFirstResponder(self) else { return }
        previousTitle = title; recording = true; title = L10n.string(.presetRecordShortcut, language: language); needsDisplay = true
        // A retained window keeps its first responder when it closes or loses key
        // status. End capture there so shortcuts resume before another window types.
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(recordingWindowEnded(_:)), name: name, object: window)
        }
        onRecordingChange?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording else { return event }
            guard let window = self.window, window.isKeyWindow, event.window === window else {
                self.endRecording()
                return event
            }
            self.keyDown(with: event)
            return nil
        }
    }
    @objc private func recordingWindowEnded(_ notification: Notification) { endRecording() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        endRecording()
        super.viewWillMove(toWindow: newWindow)
    }
    func endRecording() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        if recording { recording = false; title = previousTitle; onRecordingChange?(false) }
        needsDisplay = true
    }
    override func resignFirstResponder() -> Bool { endRecording(); needsDisplay = true; return super.resignFirstResponder() }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { endRecording(); window?.makeFirstResponder(nil); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)),
           flags.intersection([.command, .option, .control, .shift]).isEmpty {
            endRecording()
            onRecord?(.unbound)
            title = L10n.string(.presetShortcutUnbound, language: language)
            window?.makeFirstResponder(nil)
            return
        }
        guard !flags.intersection([.command, .control, .option]).isEmpty else { NSSound.beep(); return }
        var modifiers: UInt32 = 0
        var label = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
        label += Self.keyLabel(for: event)
        endRecording()
        onRecord?(.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, label: label))
        title = label; window?.makeFirstResponder(nil)
    }
    private static func keyLabel(for event: NSEvent) -> String {
        // Special keys produce control or private-use characters, not visible key names.
        switch Int(event.keyCode) {
        case kVK_Return: return "⏎"
        case kVK_ANSI_KeypadEnter: return "⌅"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "␣"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_ANSI_KeypadClear: return "⌧"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Help: return "Help"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: break
        }
        if let characters = event.charactersIgnoringModifiers, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({
               !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) &&
                   $0.properties.generalCategory != .privateUse
           }) {
            return characters.uppercased()
        }
        return "Key \(event.keyCode)"
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event); return true
    }
}

private final class RecorderTitleLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor struct SettingsView: View {
    @ObservedObject var editor: SettingsEditor
    @ObservedObject private var loginItems: LoginItemController
    @Environment(\.colorScheme) private var colorScheme
    @State private var trusted = SelectionReader.isTrusted
    @State private var section = Section.connection
    @State private var advancedExpanded = false
    private enum ConnectionTest {
        case idle, running(ModelStream), succeeded, failed(AppError)
        var stream: ModelStream? {
            guard case .running(let stream) = self else { return nil }
            return stream
        }
    }
    @State private var test = ConnectionTest.idle
    private let readTestKey: (() throws -> String)?
    @State private var confirmingKeyDeletion = false
    @State private var confirmingClear = false
    @State private var newPresetID: UUID?
    @State private var presetRevealRequest = UUID()
    @FocusState private var focusedField: Field?
    @FocusState private var focusedAction: Action?
    let demo: () -> Void
    let onRecordingChange: (Bool) -> Void
    let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private enum Field: Hashable { case key, model, endpoint, presetName(UUID), presetModel(UUID), prompt(UUID) }
    private enum Action: Hashable { case preview, add, restore, clear, undoDelete, dismissDeleted, permission, loginSettings, languageChinese, languageEnglish, deleteKey, testConnection, deletePreset(UUID), movePresetUp(UUID), movePresetDown(UUID), apiResponses, apiChatCompletions }
    enum Section: CaseIterable, Identifiable {
        case general, connection, presets, selection
        var title: L10n.Key {
            switch self {
            case .general: .generalTitle
            case .connection: .serviceTitle
            case .presets: .presetTitle
            case .selection: .readingTitle
            }
        }
        var id: Self { self }
        var accessibilityID: String {
            switch self {
            case .general: "settings.section.general"
            case .connection: "settings.section.connection"
            case .presets: "settings.section.presets"
            case .selection: "settings.section.reading"
            }
        }
        var symbol: String {
            switch self { case .general: "gearshape"; case .connection: "network"; case .presets: "command"; case .selection: "text.cursor" }
        }
        var detail: L10n.Key {
            switch self {
            case .general: .generalDetail
            case .connection: .serviceDetail
            case .presets: .presetDetail
            case .selection: .readingDetail
            }
        }
    }
    private var palette: SettingsPalette { .init(dark: colorScheme == .dark) }
    private func tr(_ value: L10n.Key) -> String { L10n.string(value, language: editor.draft.language) }
    private func trFormat(_ value: L10n.Key, _ argument: String) -> String { L10n.format(value, argument, language: editor.draft.language) }

    init(editor: SettingsEditor, demo: @escaping () -> Void, onRecordingChange: @escaping (Bool) -> Void,
         initialSection: Section = .connection, loginItems: LoginItemController? = nil,
         readTestKey: (() throws -> String)? = nil) {
        self.readTestKey = readTestKey
        self.editor = editor
        self.loginItems = loginItems ?? LoginItemController.preview()
        self.demo = demo
        self.onRecordingChange = onRecordingChange
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(palette.border).frame(width: 1).allowsHitTesting(false)
            VStack(spacing: 0) {
                header
                Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
                if let error = editor.error {
                    Label(editor.hasUnsavedChanges ? trFormat(.settingsUnsaved, error) : error,
                          systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28).padding(.vertical, 12)
                        .accessibilityIdentifier("settings.error")
                }
                if section == .presets, editor.lastDeletedPreset != nil || editor.canUndoClear {
                    deletedPresetNotice
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            switch section {
                            case .general: generalPane
                            case .connection: connectionPane
                            case .presets: presetsPane
                            case .selection: selectionPane
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(28)
                    }
                    .onChange(of: presetRevealRequest) { _, _ in
                        guard let id = newPresetID else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
                            focusedField = .presetName(id)
                        }
                    }
                }
            }.background(palette.canvas)
        }
        .frame(minWidth: 680, minHeight: 570)
        .background {
            // Continue the surfaces beneath the native titlebar without moving its controls
            // or the content out of the titlebar's safe area.
            HStack(spacing: 0) {
                palette.sidebar.frame(width: 150)
                palette.border.frame(width: 1)
                palette.canvas
            }.ignoresSafeArea(.container, edges: .top).allowsHitTesting(false)
        }
        .foregroundStyle(palette.text)
        .font(.system(size: 13))
        .textFieldStyle(.plain)
        .tint(palette.accent)
        .onAppear { loginItems.refresh(); if section == .connection { focusedField = .endpoint } }
        .onChange(of: focusedField) { _, _ in editor.flush() }
        .onChange(of: section) { _, _ in focusedField = nil; editor.flush() }
        .onDisappear { editor.flush() }
        .onReceive(timer) { _ in trusted = SelectionReader.isTrusted; loginItems.refresh() }
    }

    private var appVersion: String? {
        guard let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else { return nil }
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(palette.iconTile)
                    RoundedRectangle(cornerRadius: 11).strokeBorder(palette.iconBorder, lineWidth: 1)
                    Image(systemName: "text.quote")
                        .font(.system(size: 24, weight: .medium)).foregroundStyle(palette.text)
                        .offset(x: -1, y: 2)
                    Image(systemName: "sparkle")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(palette.accent)
                        .offset(x: 12, y: -12)
                }
                    .frame(width: 44, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tr(.appIcon))
                    .accessibilityIdentifier("settings.appIcon")
                Text(tr(.appName)).font(.system(size: 17, weight: .semibold))
            }.padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 27)
            VStack(spacing: 5) {
                ForEach(Section.allCases) { item in
                    Button { section = item } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.symbol).font(.system(size: 13)).frame(width: 17)
                            Text(tr(item.title)).font(.system(size: 12, weight: section == item ? .semibold : .regular))
                                .lineLimit(1).minimumScaleFactor(0.9)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(section == item ? palette.text : palette.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 10)
                        .background(section == item ? palette.selected : .clear, in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
                        .contentShape(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(section == item ? .isSelected : [])
                        .accessibilityIdentifier(item.accessibilityID)
                }
            }.padding(.horizontal, 10)
            Spacer()
            if let version = appVersion {
                Text(trFormat(.appVersion, version))
                    .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.bottom, 18)
                    .accessibilityIdentifier("app.version")
            }
        }.frame(width: 150).background(palette.sidebar)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(tr(section.title)).font(.system(size: 21, weight: .semibold))
                Text(tr(section.detail)).font(.system(size: 12)).foregroundStyle(palette.secondary)
            }
            Spacer(minLength: 8)
            Button(action: demo) {
                Label(tr(.menuPreviewNote), systemImage: "rectangle.on.rectangle")
            }.buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .preview))
                .focused($focusedAction, equals: .preview)
                .help(tr(.menuPreviewNote)).accessibilityLabel(tr(.menuPreviewNote))
                .accessibilityIdentifier("settings.preview")
        }.padding(.horizontal, 28).padding(.vertical, 23)
    }

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 28) {
            field(tr(.generalLanguage), detail: tr(.generalLanguageDetail)) {
                HStack(spacing: 3) {
                    languageButton(.simplifiedChinese, action: .languageChinese, identifier: "settings.language.zh-Hans")
                    languageButton(.english, action: .languageEnglish, identifier: "settings.language.en")
                }.padding(3)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border).allowsHitTesting(false))
                    .accessibilityElement(children: .contain).accessibilityLabel(tr(.generalLanguage))
            }
            Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
            HStack {
                Text(tr(.presetSearchLabel)).font(.system(size: 13, weight: .semibold))
                Spacer()
                ShortcutRecorder(shortcut: $editor.draft.searchShortcut, palette: palette,
                                 language: editor.draft.language, onRecordingChange: onRecordingChange)
                    .frame(width: 104, height: 36)
                    .accessibilityLabel(tr(.presetSearchLabel))
                    .accessibilityIdentifier("settings.searchShortcut")
                clearShortcut($editor.draft.searchShortcut, label: tr(.presetSearchLabel))
                    .accessibilityIdentifier("settings.searchShortcut.clear")
            }
            Text(tr(.presetShortcutDetail)).font(.system(size: 12)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr(.loginTitle)).font(.system(size: 13, weight: .semibold))
                    Text(tr(.loginDetail))
                        .font(.system(size: 12)).foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle(tr(.loginTitle), isOn: Binding(get: { loginItems.isEnabled }, set: { loginItems.setEnabled($0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(!loginItems.canToggle)
                    .accessibilityIdentifier("settings.launchAtLogin")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(tr(loginStatusDescription)).font(.system(size: 12)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.launchAtLogin.status")
                if loginItems.status == .requiresApproval {
                    Button(tr(.loginOpenSettings)) { loginItems.openSystemSettings() }
                        .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .loginSettings))
                        .focused($focusedAction, equals: .loginSettings)
                        .accessibilityIdentifier("settings.launchAtLogin.openSettings")
                }
                if let key = loginItems.errorKey {
                    Label(tr(key), systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.launchAtLogin.error")
                }
            }
        }
    }

    private var loginStatusDescription: L10n.Key {
        switch loginItems.status {
        case .enabled: .loginEnabled
        case .disabled: .loginDisabled
        case .requiresApproval: .loginApprovalRequired
        case .unavailable: .loginInstallRequired
        }
    }

    private func languageButton(_ language: AppLanguage, action: Action, identifier: String) -> some View {
        Button { editor.changeLanguage(to: language); loginItems.refresh() } label: { Text(language.title).frame(maxWidth: .infinity) }
            .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == action, selected: editor.draft.language == language, segmented: true))
            .focused($focusedAction, equals: action)
            .accessibilityAddTraits(editor.draft.language == language ? .isSelected : [])
            .accessibilityIdentifier(identifier)
            .onKeyPress(.leftArrow) { editor.changeLanguage(to: .simplifiedChinese); focusedAction = .languageChinese; return .handled }
            .onKeyPress(.rightArrow) { editor.changeLanguage(to: .english); focusedAction = .languageEnglish; return .handled }
    }

    private var connectionPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr(.connectionTitle)).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            field(tr(.connectionBaseURL), detail: tr(.connectionBaseURLDetail)) {
                TextField(tr(.connectionBaseURL), text: $editor.draft.apiBaseURL,
                    prompt: Text("https://api.openai.com/v1").foregroundStyle(palette.secondary))
                    .modifier(SettingsInputSurface(palette: palette, focused: focusedField == .endpoint))
                    .focused($focusedField, equals: .endpoint)
                    .accessibilityLabel(tr(.connectionBaseURL))
                    .accessibilityIdentifier("settings.endpoint")
            }
            field(tr(.connectionType)) {
                HStack(spacing: 3) {
                    ForEach(APIMode.allCases) { mode in
                        Button { editor.draft.apiMode = mode } label: {
                            Text(mode.title).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == apiAction(mode), selected: editor.draft.apiMode == mode, segmented: true))
                        .focused($focusedAction, equals: apiAction(mode))
                        .accessibilityAddTraits(editor.draft.apiMode == mode ? .isSelected : [])
                        .accessibilityIdentifier("settings.api.\(mode.rawValue)")
                        .onKeyPress(.leftArrow) { editor.draft.apiMode = .responses; focusedAction = .apiResponses; return .handled }
                        .onKeyPress(.rightArrow) { editor.draft.apiMode = .chatCompletions; focusedAction = .apiChatCompletions; return .handled }
                    }
                }.padding(3)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border).allowsHitTesting(false))
                    .accessibilityElement(children: .contain).accessibilityLabel(tr(.connectionType))
            }
            field(tr(.connectionModel), detail: tr(.connectionModelDetail)) {
                TextField(tr(.connectionModel), text: $editor.draft.model,
                    prompt: Text(tr(.connectionModel)).foregroundStyle(palette.secondary))
                    .modifier(SettingsInputSurface(palette: palette, focused: focusedField == .model))
                    .focused($focusedField, equals: .model).accessibilityLabel(tr(.connectionModel))
                    .accessibilityIdentifier("settings.model")
            }
            field(tr(.connectionKey), detail: editor.hasKey ? tr(.connectionReplaceKeyDetail) : tr(.connectionKeyDetail)) {
                HStack(spacing: 10) {
                    SecureField(tr(.connectionKey), text: $editor.apiKeyInput, prompt: Text(""))
                        .overlay(alignment: .leading) {
                            if editor.apiKeyInput.isEmpty {
                                Text(editor.hasKey ? tr(.connectionSavedKey) : tr(.connectionEnterKey))
                                    .foregroundStyle(palette.secondary)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .modifier(SettingsInputSurface(palette: palette, focused: focusedField == .key))
                        .focused($focusedField, equals: .key).accessibilityLabel(tr(.connectionKey))
                        .accessibilityIdentifier("settings.key")
                    if editor.hasKey {
                        Button { confirmingKeyDeletion = true } label: {
                            Image(systemName: "trash").frame(width: 16)
                        }.buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .deleteKey))
                            .focused($focusedAction, equals: .deleteKey)
                            .help(tr(.connectionDeleteKey)).accessibilityLabel(tr(.connectionDeleteKey))
                            .accessibilityIdentifier("settings.deleteKey")
                            .alert(tr(.connectionDeleteKeyTitle), isPresented: $confirmingKeyDeletion) {
                                Button(tr(.commonCancel), role: .cancel) {}
                                Button(tr(.connectionDeleteKey), role: .destructive) {
                                    resetTest()
                                    editor.deleteCredential()
                                    if !editor.hasKey { focusedField = .key }
                                }
                            } message: {
                                Text(tr(.connectionDeleteKeyDetail))
                            }
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.shield").font(.system(size: 12)).padding(.top, 1)
                Text(tr(.connectionRequestDetail))
                    .fixedSize(horizontal: false, vertical: true)
            }.font(.system(size: 11)).foregroundStyle(palette.secondary).padding(.top, 1)
            Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
            connectionTest
            Button {
                advancedExpanded.toggle()
            } label: {
                Label(tr(.serviceAdvanced), systemImage: advancedExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.advanced")
            if advancedExpanded {
                generationOptions
                Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
                cacheOptions
            }
            Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
            CacheStatisticsView(language: editor.draft.language, palette: palette)
        }
    }

    private var connectionTest: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button(tr(test.stream == nil ? .serviceTest : .commonCancel)) {
                    if test.stream != nil { resetTest() } else { startTest() }
                }
                .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .testConnection))
                .focused($focusedAction, equals: .testConnection)
                .disabled(readTestKey == nil)
                .accessibilityIdentifier("settings.testConnection")
                if case .running = test {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(tr(.serviceTesting)).foregroundStyle(palette.secondary)
                        .accessibilityIdentifier("settings.testConnection.progress")
                } else if case .succeeded = test {
                    Label(tr(.serviceSuccess), systemImage: "checkmark.circle").foregroundStyle(.green)
                        .accessibilityIdentifier("settings.testConnection.success")
                }
            }
            if case .failed(let error) = test {
                Text(error.message(language: editor.draft.language))
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.testConnection.error")
            }
            Text(tr(.serviceCost)).font(.system(size: 11)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(tr(.serviceExamples)) {
                Text(tr(.serviceExamplesDetail)).font(.system(size: 11)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
        // Invalidate on the edit itself, before a subsequent Test click, and
        // avoid retaining another copy of the key for SwiftUI value comparison.
        .onReceive(editor.$draft.removeDuplicates().dropFirst()) { _ in resetTest() }
        .onReceive(editor.$apiKeyInput.dropFirst()) { _ in resetTest() }
        .onReceive(editor.$hasKey.removeDuplicates().dropFirst()) { _ in resetTest() }
        // Closing the retained settings window need not remove its hosting view.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if notification.object is SettingsWindow { resetTest() }
        }
        .onDisappear { resetTest() }
    }

    private func resetTest() {
        if case .idle = test { return }
        let stream = test.stream
        test = .idle
        stream?.cancel()
    }

    private func startTest() {
        guard let readTestKey else { return }
        resetTest()
        do {
            guard let prepared = try editor.prepareConnectionTest(readKey: readTestKey) else { return }
            let request = ModelRequest.connectionTest(configuration: prepared.configuration, apiKey: prepared.apiKey)
            let stream = ModelStream()
            test = .running(stream)
            try stream.start(request) { [weak stream] event in
                guard let stream, test.stream === stream else { return }
                switch event {
                case .delta: return
                case .completed: test = .succeeded
                case .failed(let error): test = .failed(error)
                }
            }
        } catch { test = .failed(AppError(catching: error)) }
    }

    private var cacheScopeDetail: L10n.Key {
        switch editor.draft.resultCache {
        case .off: .cacheOffDetail
        case .note: .cacheNoteDetail
        case .shared: .cacheSharedDetail
        }
    }

    private var cacheOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr(.cacheTitle)).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack {
                Text(tr(.cacheScope)).accessibilityHidden(true)
                Spacer()
                Picker(tr(.cacheScope), selection: $editor.draft.resultCache) {
                    Text(tr(.commonOff)).tag(ResultCacheMode.off)
                    Text(tr(.cacheNote)).tag(ResultCacheMode.note)
                    Text(tr(.cacheShared)).tag(ResultCacheMode.shared)
                }
                .labelsHidden().frame(width: 180)
                .accessibilityIdentifier("settings.resultCache")
            }
            Text(tr(cacheScopeDetail))
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.cache.scopeDetail")
            HStack {
                Text(tr(.cacheSharedPrefix)).accessibilityHidden(true)
                Spacer()
                Toggle(tr(.cacheSharedPrefix), isOn: $editor.draft.sharedDocumentPrefix)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("settings.sharedDocumentPrefix")
            }
            Text(tr(.cacheSharedPrefixDetail))
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if editor.draft.sharedDocumentPrefix {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(tr(.cacheShortText), isOn: $editor.draft.includeShortText)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("settings.includeShortText")
                    Text(tr(.cacheShortTextDetail))
                        .font(.system(size: 11)).foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }
        }
    }

    private var generationOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr(.generationTitle)).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack {
                Text(tr(.generationStream)).accessibilityHidden(true)
                Spacer()
                Toggle(tr(.generationStream), isOn: $editor.draft.streaming)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("settings.streaming")
            }
            if editor.draft.streaming && editor.draft.apiMode == .chatCompletions && !editor.draft.usesOfficialOpenAIAPI {
                HStack {
                    Text(tr(.generationStreamUsage)).accessibilityHidden(true)
                    Spacer()
                    Toggle(tr(.generationStreamUsage), isOn: $editor.draft.includeStreamUsage)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .accessibilityIdentifier("settings.includeStreamUsage")
                }
                Text(tr(.generationStreamUsageDetail))
                    .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            reasoningControls($editor.draft.reasoning, prefix: "settings")
            Text(tr(.effortDetail))
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reasoningControls(_ settings: Binding<ReasoningSettings>, prefix: String) -> some View {
        let effectiveThinking = editor.draft.allowsThinkingExtension ? settings.wrappedValue.effectiveThinking : .automatic
        return Group {
            if editor.draft.allowsThinkingExtension {
                HStack {
                    Text(tr(.generationThinking)).accessibilityHidden(true)
                    Spacer()
                    Picker(tr(.generationThinking), selection: Binding(
                        get: { effectiveThinking },
                        set: { settings.wrappedValue.thinking = $0 }
                    )) {
                        Text(tr(.generationDefault)).tag(ThinkingMode.automatic)
                        Text(tr(.commonOn)).tag(ThinkingMode.enabled)
                            .disabled(settings.wrappedValue.effort == .none)
                        Text(tr(.commonOff)).tag(ThinkingMode.disabled)
                    }
                    .labelsHidden().frame(width: 180)
                    .accessibilityIdentifier("\(prefix).thinking")
                }
            }
            HStack {
                Text(tr(.effortTitle)).accessibilityHidden(true)
                Spacer()
                Picker(tr(.effortTitle), selection: settings.effort) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                        Text(effort.title(language: editor.draft.language))
                            .tag(effort)
                            .disabled(effort == .none && effectiveThinking == .enabled)
                    }
                }
                .labelsHidden().frame(width: 180)
                .disabled(effectiveThinking == .disabled)
                .accessibilityIdentifier("\(prefix).reasoningEffort")
            }
        }
    }

    private func clearShortcut(_ shortcut: Binding<Shortcut>, label: String) -> some View {
        Button { shortcut.wrappedValue = .unbound } label: {
            Image(systemName: "xmark.circle").frame(width: 26, height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(shortcut.wrappedValue == .unbound)
            .help(tr(.presetShortcutClear)).accessibilityLabel(tr(.presetShortcutClear) + " · " + label)
    }

    private var presetsPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Button { restorePresets() } label: { Text(tr(.presetRestore)) }
                    .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .restore))
                    .focused($focusedAction, equals: .restore)
                    .help(tr(.presetRestoreDetail))
                    .accessibilityIdentifier("settings.preset.restore")
                Button { confirmingClear = true } label: { Text(tr(.presetClear)) }
                    .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .clear))
                    .focused($focusedAction, equals: .clear)
                    .disabled(editor.draft.presets.isEmpty)
                    .accessibilityIdentifier("settings.preset.clear")
                    .alert(tr(.presetClearTitle), isPresented: $confirmingClear) {
                        Button(tr(.commonCancel), role: .cancel) {}
                        Button(tr(.presetClear), role: .destructive) {
                            if editor.clearPresets() {
                                focusedField = nil
                                focusedAction = .undoDelete
                            }
                        }
                    } message: {
                        Text(tr(.presetClearDetail))
                    }
                Spacer()
                Button { addPreset() } label: { Label(tr(.presetAdd), systemImage: "plus") }
                    .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .add))
                    .focused($focusedAction, equals: .add)
                    .accessibilityIdentifier("settings.preset.add")
            }
            Text(editor.draft.presets.isEmpty ? tr(.presetEmptyDetail) : tr(.presetRestoreDetail))
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
            ForEach(editor.draft.presets) { preset in
                let presetBinding = binding(for: preset)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        TextField(tr(.presetName), text: presetBinding.name,
                            prompt: Text(tr(.presetName)).foregroundStyle(palette.secondary))
                            .font(.system(size: 13, weight: .medium))
                            .modifier(SettingsInputSurface(palette: palette, focused: focusedField == .presetName(preset.id)))
                            .focused($focusedField, equals: .presetName(preset.id))
                            .accessibilityLabel(tr(.presetName))
                            .accessibilityIdentifier("settings.preset.\(preset.id).name")
                        ShortcutRecorder(shortcut: presetBinding.shortcut, palette: palette, language: editor.draft.language, onRecordingChange: onRecordingChange)
                            .frame(width: 104, height: 36)
                            .accessibilityLabel(trFormat(.presetShortcutLabel, preset.name))
                            .accessibilityIdentifier("settings.preset.\(preset.id).shortcut")
                        clearShortcut(presetBinding.shortcut, label: preset.name)
                            .accessibilityIdentifier("settings.preset.\(preset.id).shortcut.clear")
                        Button { deletePreset(preset.id) } label: {
                            Image(systemName: "trash").frame(width: 16)
                        }.buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .deletePreset(preset.id)))
                            .focused($focusedAction, equals: .deletePreset(preset.id))
                            .help(tr(.presetDelete)).accessibilityLabel(trFormat(.presetDeleteLabel, preset.name))
                            .accessibilityIdentifier("settings.preset.\(preset.id).delete")
                    }
                    HStack(spacing: 6) {
                        Text(tr(.presetInstructions)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.secondary)
                        Spacer()
                        Button { _ = editor.movePreset(id: preset.id, by: -1) } label: {
                            Image(systemName: "arrow.up").frame(width: 16)
                        }.buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .movePresetUp(preset.id)))
                            .focused($focusedAction, equals: .movePresetUp(preset.id))
                            .disabled(!canMovePreset(preset.id, by: -1))
                            .help(tr(.presetMoveUp)).accessibilityLabel(trFormat(.presetMoveUpLabel, preset.name))
                            .accessibilityIdentifier("settings.preset.\(preset.id).moveUp")
                        Button { _ = editor.movePreset(id: preset.id, by: 1) } label: {
                            Image(systemName: "arrow.down").frame(width: 16)
                        }.buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .movePresetDown(preset.id)))
                            .focused($focusedAction, equals: .movePresetDown(preset.id))
                            .disabled(!canMovePreset(preset.id, by: 1))
                            .help(tr(.presetMoveDown)).accessibilityLabel(trFormat(.presetMoveDownLabel, preset.name))
                            .accessibilityIdentifier("settings.preset.\(preset.id).moveDown")
                    }
                    SettingsTextEditor(text: presetBinding.prompt, focused: focusBinding(for: .prompt(preset.id)),
                        palette: palette, label: trFormat(.presetInstructionsLabel, preset.name),
                        identifier: "settings.preset.\(preset.id).prompt")
                        .frame(height: 92).padding(8)
                        .modifier(SettingsFieldOutline(palette: palette, focused: focusedField == .prompt(preset.id)))
                    HStack(spacing: 22) {
                        Toggle(tr(.presetDirectInput), isOn: presetBinding.directInput)
                            .toggleStyle(.switch).controlSize(.small)
                            .help(tr(.presetDirectInputDetail))
                            .accessibilityLabel(trFormat(.presetDirectInputLabel, preset.name))
                            .accessibilityHint(tr(.presetDirectInputDetail))
                            .accessibilityIdentifier("settings.preset.\(preset.id).directInput")
                        HStack(spacing: 8) {
                            Text(tr(.presetCustomReasoning)).accessibilityHidden(true)
                            Toggle(tr(.presetCustomReasoning), isOn: presetBinding.customReasoning)
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .help(tr(.presetCustomReasoningDetail))
                                .accessibilityLabel(trFormat(.presetCustomReasoningLabel, preset.name))
                                .accessibilityHint(tr(.presetCustomReasoningDetail))
                                .accessibilityIdentifier("settings.preset.\(preset.id).customReasoning")
                        }
                    }
                    HStack(spacing: 10) {
                        Text(tr(.connectionModel)).accessibilityHidden(true)
                        let inherited = trFormat(.serviceInherit, editor.draft.model.trimmingCharacters(in: .whitespacesAndNewlines))
                        TextField(tr(.connectionModel), text: presetBinding.modelOverride, prompt: Text(""))
                            .overlay(alignment: .leading) {
                                if preset.modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   focusedField != .presetModel(preset.id) {
                                    Text(inherited).foregroundStyle(palette.secondary).lineLimit(1).truncationMode(.middle)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .modifier(SettingsInputSurface(palette: palette, focused: focusedField == .presetModel(preset.id)))
                            .focused($focusedField, equals: .presetModel(preset.id))
                            .accessibilityLabel(trFormat(.servicePresetModel, preset.name))
                            .help(inherited + "\n" + tr(.servicePresetHelp))
                            .accessibilityHint(inherited + "\n" + tr(.servicePresetHelp))
                            .accessibilityIdentifier("settings.preset.\(preset.id).model")
                    }
                    if preset.customReasoning {
                        reasoningControls(presetBinding.reasoning, prefix: "settings.preset.\(preset.id)")
                    }
                }.id(preset.id)
                if preset.id != editor.draft.presets.last?.id {
                    Rectangle().fill(palette.border).frame(height: 1).padding(.vertical, 1).allowsHitTesting(false)
                }
            }
            if !editor.draft.presets.isEmpty {
                Text(tr(.presetShortcutDetail))
                    .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deletedPresetNotice: some View {
        HStack(spacing: 10) {
            Text(editor.lastDeletedPreset.map { trFormat(.presetDeleted, $0.name) } ?? tr(.presetCleared))
                .font(.system(size: 12)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("settings.preset.deleted.notice")
            Button(tr(.presetUndoDelete)) { undoDeletePreset() }
                .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .undoDelete))
                .focused($focusedAction, equals: .undoDelete)
                .accessibilityIdentifier("settings.preset.undoDelete")
            Button { editor.dismissDeletedPreset() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).frame(width: 12)
            }
            .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .dismissDeleted))
            .focused($focusedAction, equals: .dismissDeleted)
            .help(tr(.presetDismissUndo)).accessibilityLabel(tr(.presetDismissUndo))
            .accessibilityIdentifier("settings.preset.dismissDeleted")
        }
        .padding(.horizontal, 28).padding(.vertical, 10)
        .background(palette.field)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false) }
    }

    private var selectionPane: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr(.readingPermission)).font(.system(size: 13, weight: .semibold))
                HStack(spacing: 12) {
                    Image(systemName: trusted ? "checkmark.circle.fill" : "lock.circle")
                        .font(.system(size: 24)).foregroundStyle(trusted ? palette.accent : palette.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trusted ? tr(.readingGranted) : tr(.readingPermissionRequired)).font(.system(size: 13, weight: .medium))
                        Text(tr(.readingPermissionDetail))
                            .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    }
                    Spacer(minLength: 4)
                    if !trusted {
                        Button(tr(.readingOpenSettings)) { requestPermission() }
                            .buttonStyle(SettingsButtonStyle(palette: palette, focused: focusedAction == .permission))
                            .focused($focusedAction, equals: .permission)
                    }
                }
            }
            Rectangle().fill(palette.border).frame(height: 1).allowsHitTesting(false)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr(.readingClipboard)).font(.system(size: 13, weight: .semibold))
                    Text(tr(.readingClipboardDetail))
                        .font(.system(size: 12)).foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle(tr(.readingClipboard), isOn: $editor.draft.copyFallback)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("settings.copyFallback")
            }
        }
    }

    private func field<Content: View>(_ name: String, detail: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 12, weight: .semibold))
            content()
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
    private func requestPermission() {
        SelectionReader.requestPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
    private func apiAction(_ mode: APIMode) -> Action { mode == .responses ? .apiResponses : .apiChatCompletions }
    private func focusBinding(for field: Field) -> Binding<Bool> {
        Binding { focusedField == field } set: { value in
            if value { focusedField = field }
            else if focusedField == field { focusedField = nil }
        }
    }
    private func binding(for snapshot: Preset) -> Binding<Preset> {
        Binding {
            editor.draft.presets.first { $0.id == snapshot.id } ?? snapshot
        } set: { value in
            // Native field editors may deliver one last edit after deletion or reordering.
            // Resolve the current index by identity and ignore edits to removed rows.
            guard let index = editor.draft.presets.firstIndex(where: { $0.id == snapshot.id }) else { return }
            editor.draft.presets[index] = value
        }
    }
    private func canMovePreset(_ id: UUID, by offset: Int) -> Bool {
        guard let index = editor.draft.presets.firstIndex(where: { $0.id == id }) else { return false }
        return editor.draft.presets.indices.contains(index + offset)
    }
    private func restorePresets() {
        guard let firstID = editor.restoreDefaultPresets().first else { return }
        newPresetID = firstID
        presetRevealRequest = UUID()
    }
    private func deletePreset(_ id: UUID) {
        guard editor.deletePreset(id: id) else { return }
        focusedField = nil
        focusedAction = .undoDelete
    }
    private func undoDeletePreset() {
        guard let id = editor.undoDeletePreset() else { return }
        focusedAction = nil
        newPresetID = id
        presetRevealRequest = UUID()
    }
    private func addPreset() {
        guard let id = editor.addPreset() else { return }
        section = .presets
        newPresetID = id
        presetRevealRequest = UUID()
    }
}

typealias SettingsPalette = MacAppSettingsPalette

@MainActor private struct CacheStatisticsView: View {
    let language: AppLanguage
    let palette: SettingsPalette
    @ObservedObject private var cache = ModelCache.shared
    @FocusState private var resetFocused: Bool
    @State private var sessionOnly = false

    init(language: AppLanguage, palette: SettingsPalette) {
        self.language = language
        self.palette = palette
    }

    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: language) }

    var body: some View {
        let stats = sessionOnly ? cache.sessionStatistics : cache.statistics
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr(.usageTitle)).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Picker(tr(.usagePeriod), selection: $sessionOnly) {
                    Text(tr(.usageAllTime)).tag(false)
                    Text(tr(.usageSession)).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                .accessibilityIdentifier("settings.cache.period")
                Spacer()
                Button(tr(.usageReset)) { cache.reset() }
                    .buttonStyle(SettingsButtonStyle(palette: palette, focused: resetFocused))
                    .focused($resetFocused)
                    .accessibilityIdentifier("settings.cache.reset")
            }
            Grid(horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow {
                    metric(.usageLocalHits, stats.localHits.formatted(), "localHits")
                    metric(.usageCombined, stats.coalescedRequests.formatted(), "coalescedRequests")
                }
                GridRow {
                    metric(.usageRequests, stats.completedRequests.formatted(), "completedRequests")
                    metric(.usageHitRate, stats.hitRate?.formatted(.percent.precision(.fractionLength(1))), "hitRate")
                }
                GridRow {
                    metric(.usageInputTokens, stats.inputTokens?.formatted(), "inputTokens")
                    metric(.usageOutputTokens, stats.outputTokens?.formatted(), "outputTokens")
                }
                GridRow {
                    metric(.usageMeasuredInput, stats.cachedTokens == nil ? nil : stats.measuredInput.formatted(), "measuredInput")
                    metric(.usageCachedTokens, stats.cachedTokens?.formatted(), "cachedTokens")
                }
                GridRow {
                    metric(.usageFirstText, stats.averageFirstTextMS.map { L10n.format(.usageMilliseconds, $0.formatted(), language: language) }, "firstText")
                    metric(.usageDuration, stats.averageDurationMS.map { L10n.format(.usageMilliseconds, $0.formatted(), language: language) }, "duration")
                }
            }
            Text(tr(.usageDetail))
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metric(_ label: L10n.Key, _ value: String?, _ identifier: String) -> some View {
        HStack {
            Text(tr(label)).foregroundStyle(palette.secondary)
            Spacer(minLength: 4)
            Text(value ?? "—").monospacedDigit()
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(tr(label))
        .accessibilityValue(value ?? "—")
        .accessibilityIdentifier("settings.cache." + identifier)
    }
}

private struct SettingsButtonStyle: ButtonStyle {
    let palette: SettingsPalette
    var focused = false
    var selected = false
    var segmented = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        let fill = selected ? palette.segmentSelected : configuration.isPressed ? palette.pressed : hovered && enabled ? palette.hover : segmented ? Color.clear : palette.field
        return configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).frame(minHeight: 36)
            .foregroundStyle(palette.text)
            .background(fill, in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius)
                .strokeBorder(focused ? palette.accent : segmented ? .clear : palette.border, lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

private struct SettingsFieldOutline: ViewModifier {
    let palette: SettingsPalette
    var focused = false
    func body(content: Content) -> some View {
        content
            .foregroundStyle(palette.text)
            .background(palette.field, in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius)
                .strokeBorder(focused ? palette.accent : palette.border, lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false))
    }
}

private struct SettingsInputSurface: ViewModifier {
    let palette: SettingsPalette
    var focused = false
    func body(content: Content) -> some View {
        content.padding(.horizontal, 11).padding(.vertical, 10)
            .modifier(SettingsFieldOutline(palette: palette, focused: focused))
    }
}
