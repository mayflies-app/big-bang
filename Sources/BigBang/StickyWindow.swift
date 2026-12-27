import AppKit
import SwiftUI
import BigBangCore
import BigBangNetworking
import BigBangSelection

@MainActor final class StickyModel: ObservableObject {
    @Published private(set) var preset: Preset
    @Published private(set) var availablePresets: [Preset] = []
    @Published private(set) var source: String
    @Published var draft = ""
    @Published var conversation: NoteConversation?
    @Published var reading = NoteReading() {
        didSet {
            // Other notes can navigate here or offer to fork from this path.
            // Refresh their outline on availability changes, never on token deltas.
            if reading.answerID != oldValue.answerID || reading.asking != oldValue.asking {
                conversation?.objectWillChange.send()
            }
        }
    }
    @Published var destination: NoteDestination?
    var openResult: ((UUID) -> Void)?
    var openChild: ((NoteAction) throws -> Void)?
    var recoverResult: (() -> Void)?
    var confirmReplacement: (() -> Void)?
    var beginQuestion: (() -> Void)?
    var forkQuestion: ((Int) -> Void)?
    var ask: (() -> Void)?
    var continueResult: ((UUID, Bool) -> Void)?
    var readingHeightChanged: ((CGFloat) -> Void)?
    @Published var captureHint: L10n.Key?
    @Published private(set) var awaitingInput: Bool {
        didSet { if awaitingInput != oldValue { conversation?.objectWillChange.send() } }
    }
    @Published private(set) var capturingSelection: Bool
    var canSubmit: Bool { !capturingSelection && NoteInput.hasContent(draft) }
    @Published var output = ""
    lazy var outputPasteboard = NSPasteboard.general
    @Published var state: L10n.Key = .statusPreparing {
        didSet {
            if state == .statusCompleted || state == .statusCached { conversation?.objectWillChange.send() }
        }
    }
    @Published var running = false
    @Published var error: AppError?
    @Published var pinned = true
    @Published var autoScroll = true
    @Published var preserveRestoredFollowing = false
    @Published private(set) var restoredReadingPosition: StickyReadingPosition?
    @Published var contentOverflows = false
    @Published var language = L10n.currentLanguage
    private struct ResultSnapshot {
        let preset: Preset
        let source: String
        let output: String
        let state: L10n.Key
        let error: AppError?
        let autoScroll: Bool
        let readingPosition: StickyReadingPosition?
    }
    @Published private var resultBeforeEditing: ResultSnapshot?
    var canReturnToResult: Bool { resultBeforeEditing != nil }
    var displayedState: String { L10n.string(capturingSelection ? .statusReading : state, language: language) }
    var displayedError: String? { error?.message(language: language) }
    var windowTitle: String { L10n.format(.noteTitle, displayedPresetName, language: language) }
    var displayedPresetName: String { name(for: preset) }
    func name(for preset: Preset) -> String {
        if preset.id == reading.followUp?.preset.id { return L10n.string(.followUpTitle, language: language) }
        guard let builtIn = preset.builtIn else { return preset.name }
        guard AppLanguage.allCases.contains(where: { language in
            Preset.defaults(for: language).contains { $0.builtIn == builtIn && $0.name.utf8.elementsEqual(preset.name.utf8) }
        }) else { return preset.name }
        return Preset.defaults(for: language).first(where: { $0.builtIn == builtIn })?.name ?? preset.name
    }
    private let cacheScope = UUID()
    fileprivate var retrying = false
    var submit: (() -> Void)?
    var editInput: (() -> Void)?
    var cancelEdit: (() -> Void)?
    var retry: (() -> Void)?
    var selectPreset: ((UUID) -> Void)?
    var close: (() -> Void)?
    var escape: (() -> Void)?
    var pin: ((Bool) -> Void)?
    var contentHeightChanged: ((CGFloat) -> Void)?
    var outputAttached: ((StickyMarkdownWebView) -> Void)?
    init(preset: Preset, source: String, capturingSelection: Bool = false) {
        self.preset = preset; self.source = source
        self.capturingSelection = capturingSelection
        awaitingInput = !capturingSelection && !NoteInput.hasContent(source)
    }
    func finishCapture(needsInput: Bool = false) {
        awaitingInput = needsInput
        capturingSelection = false
    }
    func beginManualInput() { awaitingInput = true }
    func acceptInput(_ text: String, followUp: FollowUpInput? = nil) {
        captureHint = nil
        resultBeforeEditing = nil
        clearReadingRestoration()
        let enabled = reading.enabled
        if followUp == nil { conversation?.detach(self) }
        let ancestors = reading.ancestors
        reading = NoteReading()
        reading.followUp = followUp
        if followUp != nil { reading.ancestors = ancestors }
        reading.setEnabled(enabled)
        source = text
        draft = ""
        awaitingInput = false
    }
    func editResult(readingPosition: StickyReadingPosition? = nil) {
        guard !awaitingInput && !capturingSelection else { return }
        // A partial result can be restored, but its cancelled request must stay stopped.
        if running { stop() } else { ModelCache.shared.cancel(note: cacheScope) }
        resultBeforeEditing = ResultSnapshot(preset: preset, source: source, output: output,
                                            state: state, error: error, autoScroll: autoScroll,
                                            readingPosition: readingPosition)
        // Keep the historical preset for Back to Result, but preview what Submit will use.
        if let current = availablePresets.first(where: { $0.id == preset.id }) { preset = current }
        clearReadingRestoration()
        reading.dismissProblem()
        draft = reading.followUp?.question ?? source
        output = ""
        error = nil
        autoScroll = true
        contentOverflows = false
        awaitingInput = true
    }
    func restoreResult() {
        guard awaitingInput, let result = resultBeforeEditing else { return }
        preset = result.preset
        source = result.source
        output = result.output
        state = result.state
        error = result.error
        autoScroll = result.autoScroll
        restoredReadingPosition = result.readingPosition
        preserveRestoredFollowing = result.readingPosition != nil && !result.autoScroll
        draft = ""
        awaitingInput = false
        resultBeforeEditing = nil
        reading.dismissProblem()
    }
    func restorePosition(_ position: StickyReadingPosition?) {
        restoredReadingPosition = position
        preserveRestoredFollowing = position != nil && !autoScroll
    }
    func clearReadingRestoration() {
        restoredReadingPosition = nil
        preserveRestoredFollowing = false
    }
    func updatePresets(_ presets: [Preset]) {
        availablePresets = presets
        if let current = presets.first(where: { $0.id == preset.id }) { preset = current }
    }
    /// A question belongs to this input even before a response is cached.
    /// It is never offered as a global command or a target in another note.
    func inputPresets(_ saved: [Preset]) -> [Preset] {
        guard var question = reading.followUp?.preset else { return saved }
        question.name = name(for: question)
        return saved + [question]
    }
    func usePreset(_ preset: Preset) { self.preset = preset }
    func start(configuration: Configuration, key: String) {
        clearReadingRestoration()
        reading.generatedBy = preset
        reading.modelName = preset.effectiveModel(in: configuration)
        language = configuration.language
        autoScroll = true
        contentOverflows = false
        output = ""; error = nil; state = .statusConnecting; running = true
        do {
            let request = ModelRequest(text: source, preset: preset, configuration: configuration, apiKey: key,
                                       followUp: reading.followUp)
            let cached = try ModelCache.shared.start(request, note: cacheScope, refresh: retrying) { [weak self] event in
                guard let self, self.running else { return }
                switch event {
                case .delta(let text):
                    if self.output.isEmpty { self.state = .statusGenerating }
                    self.output += text
                case .completed:
                    self.reading.completed()
                    self.running = false
                    self.state = .statusCompleted
                case .failed(let message): self.running = false; self.state = .statusFailed; self.error = message
                }
            }
            if let cached {
                reading.completed()
                output = cached
                running = false
                state = .statusCached
            }
        } catch { running = false; state = .statusFailed; self.error = AppError(catching: error) }
    }
    func closeSession() {
        stop()
        ModelCache.shared.close(note: cacheScope)
        conversation?.detach(self)
        reading = NoteReading()
        resultBeforeEditing = nil
    }
    func stop() { ModelCache.shared.cancel(note: cacheScope); running = false; state = .statusStopped }
}

struct StickyView: View {
    static let headerHeight: CGFloat = 44
    @ObservedObject var model: StickyModel
    @ObservedObject private var clipboardAccess = ClipboardAccessGate.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false
    @State private var copyFeedback: Task<Void, Never>?
    @State private var errorRevealRequest = UUID()
    private var showsReadingBar: Bool {
        !model.awaitingInput && !model.capturingSelection && !model.source.isEmpty && model.submit != nil
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                StickyPresetPicker(model: model)
                    .frame(height: 32)
                if model.running {
                    ProgressView().controlSize(.mini).frame(width: 14, height: 14).padding(.leading, 5)
                        .accessibilityLabel(model.displayedState)
                } else if !model.awaitingInput && !model.capturingSelection &&
                            !model.output.isEmpty && model.error == nil && (model.state == .statusStopped || model.state == .statusCached) {
                    Text(model.displayedState)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize().padding(.leading, 5)
                        .accessibilityLabel(model.displayedState)
                        .accessibilityIdentifier(model.state == .statusStopped ? "sticky.stopped-state" : "sticky.cached-state")
                }
                if let error = model.displayedError {
                    Button { errorRevealRequest = UUID() } label: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(nsColor: .systemRed))
                            .frame(width: MacAppDesignTokens.symbolButtonExtent, height: MacAppDesignTokens.symbolButtonExtent)
                            .contentShape(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
                    }
                    .buttonStyle(StickyActionStyle(selected: false))
                    .help(error)
                    .accessibilityLabel(L10n.format(.noteFailureLabel, error, language: model.language))
                    .accessibilityIdentifier("sticky.error-state")
                }
                Spacer(minLength: 4)
                if !showsReadingBar || model.reading.asking { JumpToLatest(model: model) }
                icon(copied ? "checkmark" : "doc.on.doc", help: copied ? .noteCopied : .menuCopy) {
                    guard !clipboardAccess.isBusy else { return }
                    model.outputPasteboard.clearContents()
                    guard model.outputPasteboard.setString(model.output, forType: .string) else {
                        copied = false
                        return
                    }
                    copied = true
                    copyFeedback?.cancel()
                    copyFeedback = Task { @MainActor in
                        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                        copied = false
                    }
                }.disabled(model.output.isEmpty || clipboardAccess.isBusy)
                if !model.awaitingInput && !model.capturingSelection {
                    icon("arrow.uturn.backward", help: model.reading.isFollowUp ? .followUpEdit : .noteEditInput) {
                        model.editInput?()
                    }.disabled(model.editInput == nil || model.reading.asking)
                    if model.running {
                        icon("stop.fill", help: .noteStop) { model.stop() }
                    } else {
                        icon("arrow.clockwise", help: .noteRetry) { model.retry?() }.disabled(model.retry == nil || model.reading.asking)
                    }
                }
                icon(model.pinned ? "pin.fill" : "pin", help: model.pinned ? .noteUnpin : .notePin, selected: model.pinned) {
                    model.pinned.toggle(); model.pin?(model.pinned)
                }
                icon("xmark", help: .noteClose) { model.close?() }
            }.padding(.leading, 18).padding(.trailing, 10).frame(height: Self.headerHeight)
            Rectangle().fill(Color(nsColor: colorScheme == .dark ? .white : .black).opacity(colorScheme == .dark ? 0.16 : 0.13))
                .frame(height: 1).padding(.horizontal, 18)
                .accessibilityHidden(true).allowsHitTesting(false)
            Group {
                if showsReadingBar {
                    NoteReadingBar(model: model)
                } else {
                    Color.clear.frame(height: 0)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { model.readingHeightChanged?($0) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.awaitingInput {
                            StickyInputView(model: model)
                        } else if model.output.isEmpty && model.error == nil {
                            Text(model.displayedState).font(.system(size: 13)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if !model.output.isEmpty {
                            StickyMarkdownView(text: model.output, dark: colorScheme == .dark, language: model.language,
                                               onSelection: { model.preserveRestoredFollowing = false; model.autoScroll = false },
                                               close: { model.escape?() }, toggleFollowing: { model.autoScroll.toggle() },
                                               following: model.autoScroll, readingPosition: model.restoredReadingPosition,
                                               onUserScroll: { model.preserveRestoredFollowing = false },
                                               onWindowAttached: { model.outputAttached?($0) },
                                               allowsRemoteImages: model.reading.allowsRemoteImages,
                                               documentID: model.reading.revision)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let error = model.displayedError {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Color(nsColor: .systemRed))
                                .textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.red.opacity(0.06), in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
                                .padding(.top, 12)
                                .accessibilityIdentifier("sticky.error-detail")
                                .id("error")
                        }
                        // Include bottom padding in the scroll target so following lands at the true bottom.
                        Color.clear.frame(height: showsReadingBar ? 14 : 31).id("end")
                    }.padding(.horizontal, 18).padding(.top, showsReadingBar ? 9 : 12)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { model.contentHeightChanged?($0) }
                }
                // Until the panel reaches its height limit, a layout pass can briefly
                // put new text beyond the old viewport. Keep that pass from inserting
                // a scroller gutter or moving the text before the panel catches up.
                .scrollIndicators(model.contentOverflows ? .automatic : .never)
                .scrollDisabled(!model.contentOverflows)
                .modifier(OutputFollowing(follow: $model.autoScroll,
                                          preserveRestoredFollowing: $model.preserveRestoredFollowing,
                                          canScroll: model.contentOverflows) {
                    proxy.scrollTo("end", anchor: .bottom)
                })
                .contextMenu { Toggle(L10n.string(.noteFollowOutput, language: model.language), isOn: $model.autoScroll) }
                .onChange(of: model.output) { _, _ in
                    if copied { copyFeedback?.cancel(); copied = false }
                    if model.autoScroll && model.contentOverflows { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: errorRevealRequest) { _, _ in
                    guard model.error != nil else { return }
                    // Explicit navigation must not change the reader's follow setting.
                    model.preserveRestoredFollowing = true
                    proxy.scrollTo("error", anchor: .top)
                }

            }
        }.foregroundStyle(.primary)
            .onChange(of: model.running) { _, running in
                if running { model.autoScroll = true; copyFeedback?.cancel(); copied = false }
            }
            .onChange(of: model.preset.id) { _, _ in copyFeedback?.cancel(); copied = false }
            .onChange(of: model.awaitingInput) { _, editing in
                if editing { copyFeedback?.cancel(); copied = false }
            }
            .onDisappear { copyFeedback?.cancel() }
    }
    private func icon(_ name: String, help: L10n.Key, selected: Bool = false, action: @escaping () -> Void) -> some View {
        let label = L10n.string(help, language: model.language)
        return Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .medium))
                .frame(width: 14, height: 14)
                .frame(width: MacAppDesignTokens.symbolButtonExtent, height: MacAppDesignTokens.symbolButtonExtent).contentShape(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
        }.buttonStyle(StickyActionStyle(selected: selected))
            .help(label).accessibilityLabel(label)
            .accessibilityIdentifier("sticky." + (name.hasPrefix("pin") ? "pin" :
                (name == "checkmark" || name == "doc.on.doc" ? "copy" : name)))
    }
}

/// Keep the editable surface and its footer in the note's existing content column.
private struct StickyInputView: View {
    @ObservedObject var model: StickyModel
    @ObservedObject private var clipboardAccess = ClipboardAccessGate.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var inputFocused = true
    @State private var showAttachments = false
    private var palette: SettingsPalette { .init(dark: colorScheme == .dark) }
    private var editorFocus: Binding<Bool> {
        Binding(get: { inputFocused }, set: { inputFocused = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let prompt = L10n.string(model.captureHint ?? (model.reading.isFollowUp ? .followUpEditHint : .inputPlaceholder),
                                     language: model.language)
            VStack(alignment: .leading, spacing: 4) {
                Text(prompt)
                    .font(.system(size: 12)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let destination = model.destination {
                    NoteDestinationLabel(destination: destination,
                                         effectiveModel: model.preset.effectiveModel(defaultModel: destination.model))
                }
            }
            if let followUp = model.reading.followUp {
                DisclosureGroup(L10n.string(.followUpMaterial, language: model.language), isExpanded: $showAttachments) {
                    NoteSourceView(model: model, input: followUp, includeQuestion: false)
                }.font(.system(size: 12))
            }
            SettingsTextEditor(text: $model.draft, focused: editorFocus, palette: palette,
                               label: prompt,
                               identifier: "sticky.input", onSubmit: { model.submit?() })
                .frame(height: 148).padding(.horizontal, 11).padding(.vertical, 12)
                .background(palette.field.opacity(colorScheme == .dark ? 0.5 : 0.75),
                            in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius)
                    .strokeBorder(editorFocus.wrappedValue ? palette.accent.opacity(0.85) : palette.border,
                                  lineWidth: editorFocus.wrappedValue ? 1.5 : 1)
                    .allowsHitTesting(false))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if model.canReturnToResult {
                        Button { model.cancelEdit?() } label: {
                            Text(L10n.string(.noteBackToResult, language: model.language))
                                .padding(.horizontal, 4).frame(minHeight: 28)
                                .contentShape(Rectangle())
                        }
                            .buttonStyle(.borderless).controlSize(.large)
                            .font(.system(size: 12)).foregroundStyle(palette.secondary)
                            .help(L10n.string(.inputDiscardHint, language: model.language))
                            .accessibilityHint(L10n.string(.inputDiscardHint, language: model.language))
                            .accessibilityIdentifier("sticky.cancel-edit")
                    }
                    if clipboardAccess.isBusy {
                        Text(L10n.string(.statusRestoringClipboard, language: model.language))
                            .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button { model.submit?() } label: {
                    HStack(spacing: 8) {
                        Text(L10n.string(.inputSubmit, language: model.language))
                        Text("⌘↩").opacity(0.8)
                    }.font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
                .disabled(!model.canSubmit)
                .help(L10n.string(.inputSubmitHint, language: model.language))
                .accessibilityLabel(L10n.string(.inputSubmit, language: model.language))
                .accessibilityHint(L10n.string(.inputSubmitHint, language: model.language))
                .accessibilityIdentifier("sticky.submit")
            }
        }.foregroundStyle(palette.text)
    }
}

/// A native popup retains menu tracking, keyboard navigation, and VoiceOver behavior.
private struct StickyPresetPicker: NSViewRepresentable {
    @ObservedObject var model: StickyModel
    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        button.menu?.autoenablesItems = false
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityIdentifier("sticky.preset")
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        let editing = model.awaitingInput || model.capturingSelection
        let canReturnToQuestion = model.reading.followUp.map { $0.preset.id != model.preset.id } ?? false
        let enabled = !model.reading.asking && model.selectPreset != nil && (!model.availablePresets.isEmpty || canReturnToQuestion)
        // Streaming output does not change the popup. Compare Swift values before
        // bridging menu items, titles and UUIDs through AppKit.
        guard coordinator.presets != model.availablePresets || coordinator.current != model.preset ||
              coordinator.language != model.language || coordinator.editing != editing || button.isEnabled != enabled else { return }
        coordinator.presets = model.availablePresets
        coordinator.current = model.preset
        coordinator.language = model.language
        coordinator.editing = editing
        var presets = model.inputPresets(model.availablePresets)
        let index = presets.firstIndex { $0.id == model.preset.id }
        // Keep a deleted current preset visible until the user chooses another one.
        if index == nil { presets.insert(model.preset, at: 0) }
        presets[index ?? 0].name = model.displayedPresetName
        button.removeAllItems()
        for preset in PresetChoice.choices(presets, showShortcuts: false) {
            let current = preset.id == model.preset.id
            let item = NSMenuItem(title: preset.title, action: nil, keyEquivalent: "")
            item.representedObject = preset.id
            item.isEnabled = !current || index != nil
            button.menu?.addItem(item)
        }
        button.selectItem(at: index ?? 0)
        button.isEnabled = enabled
        button.setAccessibilityLabel(L10n.string(.noteSwitchPreset, language: model.language))
        button.toolTip = L10n.string(editing ? .inputChoosePreset : .noteApplyPreset, language: model.language)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        // With left-aligned text, the extra width separates the title from the native arrow.
        let naturalWidth = nsView.intrinsicContentSize.width + 6
        return CGSize(width: min(naturalWidth, proposal.width ?? naturalWidth), height: 32)
    }
    @MainActor final class Coordinator: NSObject {
        let model: StickyModel
        var presets: [Preset] = []
        var current: Preset?
        var language: AppLanguage?
        var editing = false
        init(model: StickyModel) { self.model = model }
        @objc func choose(_ sender: NSPopUpButton) {
            guard let id = sender.selectedItem?.representedObject as? UUID else { return }
            model.selectPreset?(id)
            // A failed credential read leaves the current preset and output in place.
            sender.selectItem(at: sender.itemArray.firstIndex { $0.representedObject as? UUID == model.preset.id } ?? 0)
        }
    }
}

private struct StickyActionStyle: ButtonStyle {
    var selected: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label
            .foregroundStyle(Color(nsColor: .labelColor).opacity(enabled ? (selected || hovering ? 0.9 : 0.58) : 0.22))
            .background(.primary.opacity(configuration.isPressed ? 0.13 : (hovering && enabled ? 0.07 : (selected ? 0.04 : 0))),
                        in: RoundedRectangle(cornerRadius: MacAppDesignTokens.controlRadius))
            .onHover { hovering = $0 }
    }
}

private struct OutputFollowing: ViewModifier {
    @Binding var follow: Bool
    @Binding var preserveRestoredFollowing: Bool
    let canScroll: Bool
    let scrollToEnd: () -> Void
    private struct Position: Equatable {
        let offset: CGFloat
        let height: CGFloat
        let viewportHeight: CGFloat
        let visibleBottom: CGFloat
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollGeometryChange(for: Position.self, of: {
                    Position(offset: $0.contentOffset.y, height: $0.contentSize.height,
                             viewportHeight: $0.visibleRect.height, visibleBottom: $0.visibleRect.maxY)
                }) { old, new in
                    guard canScroll else { return }
                    if old.height != new.height || old.viewportHeight != new.viewportHeight {
                        // Growing output must not be mistaken for scrolling away from the bottom.
                        if follow { scrollToEnd() }
                    } else if preserveRestoredFollowing {
                        // Restoring reading state or revealing an error is not a reader scroll.
                        return
                    } else if new.visibleBottom >= new.height - 24 {
                        follow = true
                    } else if new.offset < old.offset - 0.5 {
                        follow = false
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .tracking || phase == .interacting || phase == .decelerating {
                        preserveRestoredFollowing = false
                    }
                }
                .onChange(of: follow) { _, enabled in
                    if enabled { preserveRestoredFollowing = false; if canScroll { scrollToEnd() } }
                }
                .onChange(of: canScroll) { _, enabled in if enabled && follow { scrollToEnd() } }
        } else {
            content
                .onChange(of: follow) { _, enabled in if enabled && canScroll { scrollToEnd() } }
                .onChange(of: canScroll) { _, enabled in if enabled && follow { scrollToEnd() } }
        }
    }
}

final class StickyPanel: NSPanel, TextEditorFocusWindow {
    let textEditorFocus = TextEditorWindowFocus()
    static let cornerRadius: CGFloat = 16
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onEscape: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        // Leave composition and its candidate panel to the native input method.
        if isKeyWindow, event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true, let onEscape {
            if !event.isARepeat { onEscape() }
            return
        }
        super.sendEvent(event)
    }

    override func performClose(_ sender: Any?) { close() }

    override func close() {
        textEditorFocus.beginClose()
        defer { textEditorFocus.endClose() }
        super.close()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performClose(_:)) { return isKeyWindow }
        return super.validateMenuItem(menuItem)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // This panel can own keyboard focus while another app owns the menu bar.
        if isKeyWindow, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func roundWindowFrame() {
        // Clip AppKit's frame as well as the glass, including the active-window outline.
        guard let frame = contentView?.superview else { return }
        frame.wantsLayer = true
        frame.layer?.cornerRadius = Self.cornerRadius
        frame.layer?.masksToBounds = true
        invalidateShadow()
    }
    override func becomeKey() {
        super.becomeKey()
        roundWindowFrame()
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        textEditorFocus.prepareToShow()
        roundWindowFrame()
        super.makeKeyAndOrderFront(sender)
        SettingsEditingTextView.requestFocus(in: contentView)
    }
}

@MainActor final class StickyWindow: NSWindowController, NSWindowDelegate {
    static let width: CGFloat = 390
    static let minimumHeight: CGFloat = 120
    static let maximumHeight: CGFloat = 520
    let model: StickyModel
    let hostingView: NSHostingView<StickyView>
    var onClose: (() -> Void)?
    private var readingHeight: CGFloat = 0
    private var documentHeight: CGFloat = 0
    private var pendingResize: Task<Void, Never>?
    private var outputFocusRequest: UUID?
    var queryingResultSelection = false
    private weak var outputFocusResponder: NSResponder?
    var cancelCapture: (() -> Void)?
    var endSourceObservation: (() -> Void)?
    private(set) var captureCancelled = false
    private var automaticFrame: NSRect?
    private var revealingUnpinnedNote = false
    init(preset: Preset, source: String, capturingSelection: Bool = false,
         beside parent: NSWindow? = nil, anchor: NSPoint? = nil) {
        model = StickyModel(preset: preset, source: source, capturingSelection: capturingSelection)
        hostingView = NSHostingView(rootView: StickyView(model: model))
        // The measured reading bar and document set the panel size together.
        // SwiftUI's intermediate minimum height would move it before placement runs.
        hostingView.sizingOptions = []
        let initialHeight: CGFloat = model.awaitingInput ? 320 : Self.minimumHeight
        let panel = StickyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: initialHeight),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = model.windowTitle
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: Self.width, height: Self.minimumHeight)
        panel.maxSize = NSSize(width: Self.width, height: Self.maximumHeight)
        panel.contentView = GlassSurface.wrap(hostingView, cornerRadius: StickyPanel.cornerRadius)
        panel.roundWindowFrame()
        super.init(window: panel)
        panel.delegate = self
        model.close = { [weak self] in self?.window?.close() }
        model.escape = { [weak self] in self?.handleEscape() }
        panel.onEscape = model.escape
        model.pin = { [weak self] value in
            self?.revealingUnpinnedNote = false
            self?.window?.level = value ? .floating : .normal
        }
        model.outputAttached = { [weak self] view in self?.restoreOutputFocus(in: view) }
        model.contentHeightChanged = { [weak self] height in
            self?.documentHeight = height
            self?.scheduleResize()
        }
        model.readingHeightChanged = { [weak self] height in
            self?.readingHeight = height
            self?.scheduleResize()
        }
        let mouse = anchor ?? NSEvent.mouseLocation
        let screen = parent?.screen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
        let placement = Self.placement(in: visible, excluding: panel)
        let frame = placement.initial(size: panel.frame.size, pointer: mouse, parent: parent?.frame)
        panel.setFrameOrigin(frame.origin)
        automaticFrame = panel.frame
    }

    private static func placement(in visible: NSRect, excluding panel: NSWindow) -> NotePlacement {
        let order = NSWindow.windowNumbers(options: []) ?? []
        let frames = order.reversed().compactMap { number -> NSRect? in
            guard let other = NSApp.window(withWindowNumber: number.intValue) as? StickyPanel,
                  other !== panel, other.isVisible, !other.isMiniaturized else { return nil }
            return other.frame
        }
        return NotePlacement(visible: visible, occupied: frames, headerHeight: StickyView.headerHeight)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    func setLanguage(to language: AppLanguage) {
        model.language = language
        window?.title = model.windowTitle
    }
    func updateConfiguration(_ configuration: Configuration) {
        model.reading.setEnabled(configuration.resultCache != .off)
        model.destination = NoteDestination(configuration)
        model.updatePresets(configuration.presets)
        setLanguage(to: configuration.language)
    }
    /// Retry, edited submissions and preset selection use the latest saved service settings.
    func configureProcessing(configuration: @escaping () -> Configuration,
                             credentialRevision: @escaping () -> UUID? = { nil },
                             readKey: @escaping () throws -> String,
                             start: @escaping @MainActor (StickyWindow, Configuration, String) -> Void = {
                                 $0.model.start(configuration: $1, key: $2)
                             }) {
        func restart(_ sticky: StickyWindow, preset: Preset, configuration snapshot: Configuration, input: String? = nil,
                     discard: Bool = false) {
            let model = sticky.model
            do {
                let destination = NoteDestination(snapshot, credentialRevision: credentialRevision())
                let targetModel = preset.effectiveModel(in: snapshot)
                if model.reading.needsReview(for: destination, preset: preset) {
                    let review = NoteReading.Review(destination: destination, presetID: preset.id, model: targetModel,
                                                    editing: input != nil)
                    guard model.reading.review == review else {
                        model.reading.dismissProblem()
                        model.reading.review = review
                        model.destination = destination
                        if input != nil { model.error = AppError(.inputServiceChanged) }
                        else { model.reading.problem = AppError(.inputServiceChanged) }
                        return
                    }
                } else if model.reading.review != nil {
                    model.reading.dismissProblem()
                }
                let current = input == nil ? model.resultSnapshot(position: sticky.readingPosition()) : nil
                let editedQuestion: FollowUpInput?
                if let input {
                    guard NoteInput.hasContent(input) else { return }
                    guard input.utf8.count <= SelectionCapture.maximumInputBytes else {
                        throw AppError(.inputTooLarge)
                    }
                    editedQuestion = try model.reading.followUp?.replacingQuestion(with: input)
                } else {
                    // A separate discard confirmation must not consume the destination review.
                    guard discard || model.reading.canReplace(current, with: preset.id) else { return }
                    editedQuestion = nil
                }
                model.reading.dismissProblem()
                try snapshot.validate()
                let key = try readKey()
                let latest = configuration()
                let latestDestination = NoteDestination(latest, credentialRevision: credentialRevision())
                let latestPreset = latest.presets.first { $0.id == preset.id }
                guard latestDestination == destination, (latestPreset ?? preset).effectiveModel(in: latest) == targetModel else {
                    model.destination = latestDestination
                    throw AppError(.inputServiceChanged)
                }
                guard latestPreset == snapshot.presets.first(where: { $0.id == preset.id }) else {
                    throw AppError(.inputPresetChanged)
                }
                try ModelRequest.validateAPIKey(key)
                guard !snapshot.requiresAPIKey || !key.isEmpty else {
                    throw AppError(.apiKeyRequired)
                }
                guard input != nil || model.reading.transition(from: current, to: preset.id, discard: discard) else { return }
                model.stop()
                model.clearReadingRestoration()
                if let input { model.acceptInput(editedQuestion?.text ?? input, followUp: editedQuestion) }
                model.reading.sentTo = destination
                model.usePreset(preset)
                sticky.setLanguage(to: snapshot.language)
                start(sticky, snapshot, key)
            } catch {
                let problem = AppError(catching: error)
                model.error = problem.key == .inputTooLarge && model.reading.isFollowUp ? AppError(.followUpTooLarge) : problem
            }
        }
        model.submit = { [weak self] in
            guard let self, self.model.awaitingInput, !self.model.capturingSelection else { return }
            self.cancelOutputFocus()
            // Leave composition with the native input method until the user commits it.
            if let editor = self.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return }
            let latest = configuration()
            let preset = latest.presets.first { $0.id == self.model.preset.id } ?? self.model.preset
            restart(self, preset: preset, configuration: latest, input: self.model.draft)
        }
        func replace(_ sticky: StickyWindow, _ action: NoteReading.Replacement, discard: Bool = false) {
            let model = sticky.model
            guard !model.reading.asking, !model.awaitingInput, !model.capturingSelection else { return }
            sticky.cancelOutputFocus()
            let latest = configuration()
            switch action {
            case .retry:
                let preset = latest.presets.first { $0.id == model.preset.id } ?? model.preset
                model.retrying = true
                defer { model.retrying = false }
                restart(sticky, preset: preset, configuration: latest, discard: discard)
            case .select(let id):
                guard id != model.preset.id else { return }
                if let saved = model.reading.saved.first(where: { $0.id == id }) {
                    model.showSaved(saved, position: sticky.readingPosition(), discard: discard)
                    sticky.setLanguage(to: model.language)
                } else if let preset = model.inputPresets(latest.presets).first(where: { $0.id == id }) {
                    restart(sticky, preset: preset, configuration: latest, discard: discard)
                }
            }
        }
        model.retry = { [weak self] in if let self { replace(self, .retry) } }
        model.openResult = { [weak self] id in
            guard let self, self.model.reading.saved.contains(where: { $0.id == id }) else { return }
            replace(self, .select(id))
        }
        model.confirmReplacement = { [weak self] in
            guard let self, let action = self.model.reading.blocked else { return }
            replace(self, action, discard: true)
        }
        model.editInput = { [weak self] in
            guard let self, !self.model.reading.asking, !self.model.awaitingInput, !self.model.capturingSelection else { return }
            self.cancelOutputFocus()
            self.model.editResult(readingPosition: self.readingPosition() ?? self.model.restoredReadingPosition)
            self.window?.makeKeyAndOrderFront(nil)
        }
        model.cancelEdit = { [weak self] in
            guard let self, self.model.canReturnToResult else { return }
            self.prepareOutputFocus()
            self.model.restoreResult()
            if self.model.output.isEmpty { self.cancelOutputFocus() }
            self.setLanguage(to: self.model.language)
        }
        model.selectPreset = { [weak self] id in
            guard let self, !self.model.reading.asking, id != self.model.preset.id else { return }
            self.cancelOutputFocus()
            let latest = configuration()
            guard let preset = self.model.inputPresets(latest.presets).first(where: { $0.id == id }) else { return }
            if self.model.awaitingInput || self.model.capturingSelection {
                self.model.usePreset(preset)
                self.setLanguage(to: latest.language)
            } else {
                replace(self, .select(id))
            }
        }
        configureReading(configuration: configuration, credentialRevision: credentialRevision)
        updateConfiguration(configuration())
    }
    /// Editing detaches the web view. Both commands and native checks must
    /// resolve the currently mounted document, never a previously displayed tab.
    var outputView: StickyMarkdownWebView? {
        func find(in root: NSView) -> StickyMarkdownWebView? {
            if let view = root as? StickyMarkdownWebView { return view }
            for child in root.subviews {
                if let view = find(in: child) { return view }
            }
            return nil
        }
        return find(in: hostingView)
    }
    func readingPosition() -> StickyReadingPosition? {
        guard let view = outputView, view.isShowing(documentID: model.reading.revision) else { return nil }
        return view.readingPosition(following: model.autoScroll)
    }
    /// An explicit branch switch can target an unpinned note underneath a pinned one.
    /// Bring it to the same level only while it has keyboard focus. Keep the user's
    /// pin choice and the position of both notes intact.
    func revealForReading() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        revealingUnpinnedNote = window.isKeyWindow && !model.pinned
        updateReadingLevel(window)
    }

    private func updateReadingLevel(_ window: NSWindow) {
        guard revealingUnpinnedNote, window.isKeyWindow else { return }
        let covered = NSApp.windows.contains {
            $0 !== window && $0 is StickyPanel && $0.isVisible && $0.level == .floating &&
                $0.frame.intersects(window.frame)
        }
        let level: NSWindow.Level = covered ? .floating : .normal
        if window.level != level {
            window.level = level
            window.orderFront(nil)
        }
    }

    private func handleEscape() {
        if model.reading.asking {
            prepareOutputFocus()
            model.reading.cancelQuestion()
            if let view = outputView { restoreOutputFocus(in: view) }
            else { cancelOutputFocus() }
        } else if model.canReturnToResult {
            model.cancelEdit?()
        } else if model.reading.showBranches {
            model.reading.showBranches = false
        } else if model.reading.problem != nil {
            model.reading.dismissProblem()
        } else {
            window?.close()
        }
    }
    private func prepareOutputFocus() {
        cancelOutputFocus()
        guard let window, window.isKeyWindow else { return }
        outputFocusRequest = UUID()
        outputFocusResponder = window.firstResponder
    }
    private func cancelOutputFocus() {
        outputFocusRequest = nil
        outputFocusResponder = nil
    }
    private func restoreOutputFocus(in view: StickyMarkdownWebView) {
        guard let request = outputFocusRequest else { return }
        // Transfer once after attachment, independently of asynchronous diagram layout.
        // Keep the window out of the queued capture; close/key changes retire the request.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, self.outputFocusRequest == request, let view else { return }
            let expectedResponder = self.outputFocusResponder
            self.cancelOutputFocus()
            guard !self.model.awaitingInput, !self.model.reading.asking, let window = self.window,
                  window.isVisible, window.isKeyWindow, view.window === window,
                  (window as? StickyPanel)?.textEditorFocus.allowsFocus == true else { return }
            // Removing the input editor naturally leaves the panel as responder.
            // A newer focus choice in the same window takes precedence over this return.
            let responder = window.firstResponder
            guard responder == nil || responder === window || responder === expectedResponder else { return }
            window.makeFirstResponder(view)
        }
    }
    private func scheduleResize() {
        pendingResize?.cancel()
        pendingResize = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.resizeForOutput(self.documentHeight)
        }
    }
    private func resizeForOutput(_ contentHeight: CGFloat) {
        guard let window else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let limit = min(Self.maximumHeight, max(Self.minimumHeight, visible.height - 40))
        let height = min(limit, max(Self.minimumHeight, ceil(contentHeight + readingHeight + StickyView.headerHeight + 1)))
        if abs(window.frame.height - height) > 0.5 {
            // Once the user moves a note, subsequent token updates must respect that choice.
            let automatic = automaticFrame == window.frame
            let placement = Self.placement(in: visible, excluding: window)
            let frame = placement.resized(window.frame, height: height, limit: limit, automatic: automatic)
            window.setFrame(frame, display: true)
            automaticFrame = automatic ? window.frame : nil
            // A composer can first intersect a pinned neighbor after layout.
            updateReadingLevel(window)
        }
        // Publish scrolling only after the panel has its final size. Scrolling is
        // needed for genuine overflow at the screen/window limit, never for growth.
        let overflows = contentHeight > height - readingHeight - StickyView.headerHeight - 1
        if model.contentOverflows != overflows { model.contentOverflows = overflows }
        outputView?.hostLayoutDidChange(height: contentHeight)
    }
    private func focusedOutput() throws -> StickyMarkdownWebView {
        guard let window, window.isKeyWindow,
              let view = outputView, view.isOutputFocused, view.documentID == model.reading.revision else {
            throw AppError(.selectionSelectInNote)
        }
        return view
    }
    /// Reads only the active rendered selection, never the note's original input.
    /// Production hotkeys take a fresh DOM snapshot to avoid selection IPC races.
    func selectedOutputTextSnapshot() async throws -> String {
        let view = try focusedOutput()
        let revision = model.reading.revision
        let selected = try await view.selectionSnapshot()
        guard view.window === window, window?.isKeyWindow == true, view.isOutputFocused,
              revision == model.reading.revision, view.documentID == revision else {
            throw SelectionCaptureError.focusChanged
        }
        return try validateSelection(selected)
    }
    private func validateSelection(_ selected: String) throws -> String {
        guard NoteInput.hasContent(selected) else {
            throw AppError(.selectionNoteEmpty)
        }
        guard selected.utf8.count <= SelectionCapture.maximumInputBytes else {
            throw AppError(.selectionTooLarge)
        }
        return selected
    }
    func stopObservingSource() {
        endSourceObservation?()
        endSourceObservation = nil
    }
    func cancelSelectionCapture() {
        captureCancelled = true
        cancelCapture?()
        stopObservingSource()
    }
    func beginManualInput() {
        guard model.capturingSelection, !model.awaitingInput, window?.isVisible == true else { return }
        cancelSelectionCapture()
        // Once the reader has returned, only credential lookup or final AX
        // validation can still be pending. Neither owns the pasteboard.
        if cancelCapture == nil { model.finishCapture(needsInput: true) }
        else { model.beginManualInput() }
        if window?.isKeyWindow != true { window?.makeKeyAndOrderFront(nil) }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        beginManualInput()
    }
    func windowWillClose(_ notification: Notification) {
        cancelOutputFocus()
        cancelSelectionCapture()
        pendingResize?.cancel(); pendingResize = nil
        outputView?.dispose()
        model.closeSession(); onClose?()
    }
    func windowDidResize(_ notification: Notification) { (window as? StickyPanel)?.roundWindowFrame() }
    func windowDidResignKey(_ notification: Notification) {
        cancelOutputFocus()
        if revealingUnpinnedNote {
            revealingUnpinnedNote = false
            window?.level = .normal
        }
    }
}
