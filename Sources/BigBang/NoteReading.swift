import AppKit
import BigBangCore

/// A child owns a copy of its input. A question keeps only the fields explicitly
/// selected by the reader, never the parent window or its remaining results.
enum NoteAction {
    case process(Preset, String)
    case draft(Preset, String)
    case question(FollowUpInput)

    var preset: Preset {
        switch self {
        case .process(let preset, _), .draft(let preset, _): preset
        case .question(let input): input.preset
        }
    }

    var text: String {
        switch self {
        case .process(_, let text), .draft(_, let text): text
        case .question(let input): input.text
        }
    }

    var needsReview: Bool {
        if case .draft = self { return true }
        return false
    }
}

struct NoteDestination: Equatable {
    let endpoint: String
    let mode: APIMode
    let model: String
    private let credentialRevision: UUID?
    init(_ configuration: Configuration, credentialRevision: UUID? = nil) {
        endpoint = configuration.apiBaseURL
        mode = configuration.apiMode
        model = configuration.model
        self.credentialRevision = credentialRevision
    }
    var service: String {
        guard let url = URL(string: endpoint), let host = url.host else { return endpoint }
        return host + (url.port.map { ":\($0)" } ?? "")
    }
}

/// Only the current result owns a renderer and a live request. A retry can
/// temporarily keep the prior answer within the same budget as inactive tabs.
struct NoteReading {
    struct Result: Identifiable {
        let preset: Preset
        let model: String
        let output: String
        let state: L10n.Key
        let following: Bool
        let position: StickyReadingPosition?
        var id: UUID { preset.id }
    }

    enum Replacement: Equatable {
        case retry
        case select(UUID)
    }

    var showSource = false
    var allowsRemoteImages = false
    var question = ""
    var selection: String?
    var context = FollowUpInput.Context.both
    var questionDestination: NoteDestination?
    var asking: Bool { questionDestination != nil }
    var problem: AppError?
    var generatedBy: Preset?
    var modelName = ""
    var followUp: FollowUpInput?
    var isFollowUp: Bool { followUp != nil }
    private(set) var revision = UUID()
    private(set) var saved: [Result] = []
    private(set) var order: [UUID] = []
    private(set) var enabled = true
    private(set) var previous: Result?
    private(set) var blocked: Replacement?

    mutating func setEnabled(_ newValue: Bool) {
        enabled = newValue
        if !enabled {
            saved.removeAll()
            order.removeAll()
            previous = nil
            if blocked != nil { dismissProblem() }
        }
    }

    mutating func dismissProblem() {
        problem = nil
        blocked = nil
    }

    mutating func cancelQuestion() {
        questionDestination = nil
        question = ""
        selection = nil
        dismissProblem()
    }

    mutating func remove(_ id: UUID) {
        guard saved.contains(where: { $0.id == id }) else { return }
        saved.removeAll { $0.id == id }
        order.removeAll { $0 == id }
        dismissProblem()
    }

    mutating func completed() { previous = nil }

    /// Validate before looking up credentials or interrupting the current request.
    /// Confirmation applies to exactly one target and is consumed synchronously.
    mutating func canReplace(_ current: Result?, with id: UUID) -> Bool {
        guard enabled, let current else { return true }
        let remaining = saved.filter { $0.id != id && $0.id != current.id }
        guard remaining.count < 7,
              remaining.reduce(current.output.utf8.count, { $0 + $1.output.utf8.count }) <= 4 * 1024 * 1024 else {
            blocked = current.id == id ? .retry : .select(id)
            problem = AppError(.readingLimit)
            return false
        }
        return true
    }

    mutating func transition(from current: Result?, to id: UUID, discard: Bool = false) -> Bool {
        guard discard || canReplace(current, with: id) else { return false }
        saved.removeAll { $0.id == id || $0.id == current?.id }
        previous = nil
        if enabled, !discard, let current {
            if current.id == id {
                previous = current
            } else {
                saved.append(current)
                if !order.contains(current.id) { order.append(current.id) }
            }
        }
        order = order.filter { item in saved.contains { $0.id == item } || item == id }
        if enabled && !order.contains(id) { order.append(id) }
        cancelQuestion()
        revision = UUID()
        return true
    }
}

extension StickyModel {
    var hasCompleteResult: Bool {
        !running && !output.isEmpty && (state == .statusCompleted || state == .statusCached)
    }

    var canRecoverResult: Bool {
        !running && !awaitingInput && !capturingSelection && reading.previous != nil &&
            (state == .statusFailed || state == .statusStopped)
    }

    func resultSnapshot(position: StickyReadingPosition?) -> NoteReading.Result? {
        guard !awaitingInput else { return nil }
        guard hasCompleteResult else { return reading.previous }
        return .init(preset: reading.generatedBy ?? preset, model: reading.modelName, output: output, state: state,
                     following: autoScroll, position: position ?? restoredReadingPosition)
    }

    func showSaved(_ result: NoteReading.Result, position: StickyReadingPosition?, discard: Bool = false) {
        guard !awaitingInput, !capturingSelection, !reading.asking else { return }
        let current = canRecoverResult && result.id == preset.id ? nil : resultSnapshot(position: position)
        guard reading.transition(from: current, to: result.id, discard: discard) else { return }
        stop()
        usePreset(result.preset)
        reading.generatedBy = result.preset
        reading.modelName = result.model
        output = result.output
        error = nil
        state = result.state
        autoScroll = result.following
        restorePosition(result.position)
    }
}

extension StickyWindow {
    func configureReading(configuration: @escaping () -> Configuration, credentialRevision: @escaping () -> UUID?) {
        func currentDestination() -> NoteDestination {
            NoteDestination(configuration(), credentialRevision: credentialRevision())
        }
        model.recoverResult = { [weak self] in
            guard let self, self.model.canRecoverResult, let previous = self.model.reading.previous else { return }
            self.model.showSaved(previous, position: nil)
            self.setLanguage(to: self.model.language)
        }
        model.beginQuestion = { [weak self] in
            self?.withResultSelection { note, selection in
                note.model.reading.selection = selection
                note.model.reading.context = selection != nil ? .selection : note.model.reading.isFollowUp ? .result : .both
                let destination = currentDestination()
                note.model.destination = destination
                note.model.reading.questionDestination = destination
                note.window?.makeKeyAndOrderFront(nil)
            }
        }
        model.ask = { [weak self] in
            guard let self, self.model.reading.asking, self.model.hasCompleteResult,
                  let open = self.model.openChild else { return }
            if let editor = self.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return }
            do {
                let reading = self.model.reading
                let latest = currentDestination()
                guard reading.questionDestination == latest else {
                    self.model.destination = latest
                    self.model.reading.questionDestination = latest
                    throw AppError(.inputServiceChanged)
                }
                let input = try FollowUpInput(context: reading.context, question: reading.question,
                                              source: self.model.source, result: self.model.output,
                                              selection: reading.selection, language: self.model.language)
                try open(.question(input))
                self.model.reading.cancelQuestion()
            } catch {
                let problem = AppError(catching: error)
                self.model.reading.problem = problem.key == .inputTooLarge ? AppError(.followUpTooLarge) : problem
            }
        }
        model.continueResult = { [weak self] id, selected in
            guard let self, self.model.hasCompleteResult, !self.model.reading.asking,
                  let preset = configuration().presets.first(where: { $0.id == id }) else { return }
            self.model.reading.dismissProblem()
            @MainActor func process(_ note: StickyWindow, _ text: String?) {
                do {
                    guard configuration().presets.contains(preset) else { throw AppError(.inputPresetChanged) }
                    let input = try FollowUpInput.validatedMaterial(text)
                    let review = selected || preset.directInput || preset.builtIn == .assistant
                    try note.model.openChild?(review ? .draft(preset, input) : .process(preset, input))
                } catch { note.model.reading.problem = AppError(catching: error) }
            }
            if selected { self.withResultSelection(process) }
            else { process(self, self.model.output) }
        }
    }

    /// The DOM is asynchronous. A tap queued for one tab must not act on a
    /// replacement, even if both results contain exactly the same text.
    private func withResultSelection(_ action: @escaping (StickyWindow, String?) -> Void) {
        guard model.hasCompleteResult, !model.reading.asking, !queryingResultSelection else { return }
        let revision = model.reading.revision
        model.reading.dismissProblem()
        // A toolbar button may own focus while the document still has a range.
        // Never widen a selection to the entire answer if the snapshot failed.
        guard let view = outputView, view.isShowing(documentID: revision),
              view.renderedSource.utf8.elementsEqual(model.output.utf8) else {
            model.reading.problem = AppError(.readingNotReady)
            return
        }
        queryingResultSelection = true
        Task { @MainActor [weak self, weak view] in
            guard let self else { return }
            defer { self.queryingResultSelection = false }
            guard let view, revision == self.model.reading.revision else { return }
            let selection = try? await view.selectionSnapshot()
            guard self.window?.isVisible == true, view.window === self.window,
                  revision == self.model.reading.revision, self.model.hasCompleteResult,
                  !self.model.reading.asking, !self.model.awaitingInput else { return }
            guard let selection, view.isShowing(documentID: revision),
                  view.renderedSource.utf8.elementsEqual(self.model.output.utf8) else {
                self.model.reading.problem = AppError(.readingNotReady)
                return
            }
            action(self, selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : selection)
        }
    }
}
