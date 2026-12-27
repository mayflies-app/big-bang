import AppKit
import SwiftUI
import BigBangCore

/// Keep navigation in the fixed toolbar, outside the selectable document.
struct JumpToLatest: View {
    @ObservedObject var model: StickyModel

    var body: some View {
        if model.contentOverflows && !model.autoScroll && !model.awaitingInput && !model.output.isEmpty {
            let title = L10n.string(.noteJumpToLatest, language: model.language)
            Button { model.autoScroll = true } label: {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26, height: 22)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help(title).accessibilityLabel(title)
            .accessibilityIdentifier("sticky.follow-latest")
        }
    }
}

/// Use the same model resolution as the request. Follow-up always uses
/// the global model, even if the displayed answer came from an override.
struct NoteDestinationLabel: View {
    let destination: NoteDestination
    var preset: Preset? = nil
    var body: some View {
        let model = preset?.effectiveModel(defaultModel: destination.model) ?? destination.model
        let detail = [destination.endpoint, destination.mode.title, model].joined(separator: " · ")
        Text(verbatim: destination.service + " · " + model)
            .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .accessibilityIdentifier("reading.destination")
            .accessibilityLabel(Text(verbatim: detail))
            .help(detail)
    }
}

/// Keep the header and the measured panel height in the same layout pass.
/// An animated disclosure can finish resizing the panel after its height was clamped.
private struct ReadingDisclosure: View {
    @ObservedObject var model: StickyModel
    let key: L10n.Key
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                Text(L10n.string(key, language: model.language))
            }.frame(minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .foregroundStyle(expanded ? Color.accentColor : Color(nsColor: .labelColor))
        .accessibilityValue(L10n.string(expanded ? .commonOn : .commonOff, language: model.language))
    }
}

struct NoteReadingBar: View {
    @ObservedObject var model: StickyModel
    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: model.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.reading.asking {
                FollowUpComposer(model: model)
            } else {
                actions
                if let conversation = model.conversation, model.reading.showBranches {
                    BranchOutline(model: model, conversation: conversation)
                } else if model.reading.showSource {
                    NoteSourceView(model: model, input: model.reading.followUp)
                }
                if !model.reading.saved.isEmpty { ResultTabs(model: model) }
                if model.canRecoverResult {
                    Button { model.recoverResult?() } label: {
                        Label(tr(.readingRecover), systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("reading.recover")
                }
            }
            if let problem = model.reading.problem {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(verbatim: problem.message(language: model.language))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.reading.dismissProblem() } label: {
                        Image(systemName: "xmark").frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(tr(.readingDismiss))
                }
                .foregroundStyle(Color(nsColor: .systemRed))
                if let review = model.reading.review {
                    NoteDestinationLabel(destination: review.destination,
                                         preset: model.availablePresets.first { $0.id == review.presetID })
                }
                if let blocked = model.reading.blocked {
                    Button(tr(blocked == .retry ? .readingReplace : .readingDiscard), role: .destructive) {
                        model.confirmReplacement?()
                    }
                    .accessibilityIdentifier("reading.discard")
                }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18).padding(.top, 6)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            ReadingDisclosure(model: model, key: .readingSource, expanded: model.reading.showSource) {
                model.reading.showBranches = false
                model.reading.showSource.toggle()
            }
            .accessibilityIdentifier("reading.source")
            if let conversation = model.conversation {
                BranchButton(model: model, conversation: conversation)
            }
            if !model.reading.modelName.isEmpty {
                Text(verbatim: model.reading.modelName)
                    .font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .help(model.reading.modelName).layoutPriority(-1)
                    .accessibilityIdentifier("reading.model")
            }
            Spacer(minLength: 0)
            JumpToLatest(model: model)
            if model.hasCompleteResult && model.openChild != nil {
                Button { model.beginQuestion?() } label: {
                    Label(tr(.followUpTitle), systemImage: "bubble.left")
                        .frame(minHeight: 22).contentShape(Rectangle())
                }
                .fixedSize().foregroundStyle(Color(nsColor: .labelColor))
                .accessibilityIdentifier("reading.ask")
            }
            Menu {
                if model.hasCompleteResult && model.openChild != nil && !model.availablePresets.isEmpty {
                    processMenu(.readingEntire, selection: false)
                    processMenu(.readingSelection, selection: true)
                    Divider()
                }
                Toggle(tr(.readingImages), isOn: $model.reading.allowsRemoteImages)
                    .help(tr(.readingRemoteWarning))
                if !model.reading.saved.isEmpty {
                    Menu(tr(.readingRemove)) {
                        ForEach(model.resultChoices.filter { $0.id != model.preset.id }) { choice in
                            Button(choice.title) { model.reading.remove(choice.id) }
                        }
                    }
                }
            } label: {
                Label(tr(.readingActions), systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityIdentifier("reading.actions")
        }
        .frame(height: 22)
        .buttonStyle(.plain)
        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
    }

    private func processMenu(_ title: L10n.Key, selection: Bool) -> some View {
        Menu(tr(title)) {
            ForEach(PresetChoice.choices(model.availablePresets, showShortcuts: false)) { preset in
                Button(preset.title) { model.continueResult?(preset.id, selection) }
            }
        }
    }
}

private struct BranchButton: View {
    @ObservedObject var model: StickyModel
    @ObservedObject var conversation: NoteConversation

    var body: some View {
        if conversation.hasBranches(for: model) {
            let title = L10n.string(.followUpBranches, language: model.language)
            Button {
                model.reading.showSource = false
                model.reading.showBranches.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                    if let input = model.activeQuestion {
                        Text(L10n.format(.followUpTurn, String(input.history.count + 1), language: model.language))
                            .monospacedDigit()
                    }
                }
                .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
            }
            .fixedSize()
            .foregroundStyle(model.reading.showBranches ? Color.accentColor : Color(nsColor: .labelColor))
            .help(title)
            .accessibilityLabel(title)
            .accessibilityValue(model.reading.showBranches ? L10n.string(.commonOn, language: model.language)
                                                           : L10n.string(.commonOff, language: model.language))
            .accessibilityIdentifier("reading.branches")
        }
    }
}

private struct BranchOutline: View {
    @ObservedObject var model: StickyModel
    @ObservedObject var conversation: NoteConversation
    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: model.language) }

    var body: some View {
        let rows = conversation.rows(for: model)
        if !rows.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { item in
                            row(item).id(item.id)
                        }
                    }
                    .padding(4)
                }
                .frame(height: min(CGFloat(rows.count) * 28 + 6, 146))
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .onAppear { proxy.scrollTo(model.reading.answerID, anchor: .center) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(tr(.followUpBranches))
            .accessibilityIdentifier("reading.branchOutline")
        }
    }

    private func row(_ item: NoteConversation.Row) -> some View {
        let current = item.id == model.reading.answerID
        let canFork = item.fork != nil || item.canForkElsewhere
        let title = item.question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? tr(.followUpInitial)
        let hint = if current { tr(.followUpCollapse) }
            else if item.open { tr(.followUpReveal) }
            else if canFork { tr(.followUpForkOnly) }
            else { tr(.followUpForkUnavailable) }
        return HStack(spacing: 6) {
            Button {
                if current { model.reading.showBranches = false }
                else if item.open { conversation.reveal(item.id) }
                else { conversation.ask(from: item.id, in: model) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.depth == 0 ? "doc.text" : "arrow.turn.down.right")
                        .font(.system(size: 11)).frame(width: 14)
                    Text(verbatim: title)
                        .lineLimit(1).truncationMode(.tail)
                        .fontWeight(current ? .semibold : .regular)
                    Spacer(minLength: 2)
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    } else if item.open {
                        Image(systemName: "rectangle.on.rectangle").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, CGFloat(min(7, item.depth)) * 12)
                .frame(height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.open && !canFork)
            .help(Text(verbatim: hint + "\n" + title))
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityHint(hint)
            .accessibilityIdentifier("reading.branch." + item.id.uuidString)
            .accessibilityAddTraits(current ? .isSelected : [])
            if canFork {
                Button { conversation.ask(from: item.id, in: model) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.bubble")
                        if current || !item.open { Text(tr(.followUpFork)) }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .frame(minWidth: 22, minHeight: 24).contentShape(Rectangle())
                }
                .fixedSize().buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .help(Text(verbatim: tr(.followUpFork) + "\n" + title))
                .accessibilityLabel(tr(.followUpFork))
                .accessibilityValue(Text(verbatim: title))
                .accessibilityIdentifier("reading.fork." + (item.fork.map(String.init) ?? item.id.uuidString))
            }
        }
        .padding(.horizontal, 7)
        .foregroundStyle(current ? Color.accentColor : Color(nsColor: .labelColor))
        .background(current ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }
}

struct NoteSourceView: View {
    @ObservedObject var model: StickyModel
    let input: FollowUpInput?
    var includeQuestion = true
    var through: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let input {
                    if includeQuestion { field(.followUpQuestion, text: input.question) }
                    ForEach(input.attachments, id: \.field) { item in
                        switch item.field {
                        case .source: field(.readingSource, text: item.text)
                        case .result: field(.readingResultLabel, text: item.text)
                        case .selection: field(.readingSelected, text: item.text)
                        }
                    }
                    let count = through ?? input.history.count
                    ForEach(0..<min(count, input.history.count), id: \.self) { index in
                        let turn = input.history[index]
                        pair(index + 1, question: turn.question, answer: turn.answer)
                    }
                    if count > input.history.count {
                        pair(count, question: input.question, answer: model.output)
                    }
                } else {
                    Text(verbatim: model.source).accessibilityIdentifier("reading.original")
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: through != nil || (includeQuestion && input?.history.isEmpty == false) ? 160 : 106)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(Color.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            Capsule().fill(Color.accentColor.opacity(0.50)).frame(width: 2).padding(.vertical, 5)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
    }

    private func pair(_ number: Int, question: String, answer: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 4) {
                Text(L10n.format(.followUpTurn, String(number), language: model.language))
                    .fontWeight(.semibold).foregroundStyle(Color.accentColor)
                Text(L10n.string(.followUpQuestion, language: model.language))
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: question).accessibilityIdentifier("reading.historyQuestion.\(number)")
            field(.followUpAnswer, text: answer)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reading.turn.\(number)")
    }

    private func field(_ title: L10n.Key, text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.string(title, language: model.language)).fontWeight(.medium).foregroundStyle(.secondary)
            Text(verbatim: text).accessibilityIdentifier("reading." + title.rawValue)
        }
    }
}

extension StickyModel {
    var resultChoices: [PresetChoice] {
        // Number by saved order first, then display the tabs in reading order.
        var items = inputPresets(availablePresets)
        for var snapshot in reading.saved.map(\.preset) + [preset] where !items.contains(where: { $0.id == snapshot.id }) {
            snapshot.name = name(for: snapshot)
            items.append(snapshot)
        }
        let choices = PresetChoice.choices(items, showShortcuts: false)
        return reading.order.compactMap { id in choices.first { $0.id == id } }
    }
}

private struct ResultTabs: View {
    @ObservedObject var model: StickyModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(model.resultChoices) { choice in
                        let active = choice.id == model.preset.id
                        let saved = model.reading.saved.first { $0.id == choice.id }
                        let engine = saved?.model ?? model.reading.modelName
                        let original = saved?.preset ?? model.reading.generatedBy ?? model.preset
                        let title = model.name(for: original) == choice.name ? choice.title : model.name(for: original)
                        Button { model.openResult?(choice.id) } label: {
                            Text(verbatim: choice.title)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 132)
                                .fontWeight(active ? .medium : .regular)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.065), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("reading.tab." + choice.id.uuidString)
                        .accessibilityLabel(L10n.format(.readingSwitchResult, choice.title, language: model.language))
                        .help(engine.isEmpty ? title : title + " · " + engine)
                        .contextMenu {
                            if !active {
                                Button(L10n.format(.readingRemoveOne, choice.title, language: model.language)) {
                                    model.reading.remove(choice.id)
                                }
                            }
                        }
                        .id(choice.id)
                    }
                }
            }
            .frame(height: 28)
            .onChange(of: model.preset.id, initial: true) { _, id in proxy.scrollTo(id) }
        }
    }
}

private struct FollowUpComposer: View {
    @ObservedObject var model: StickyModel
    @State private var focused = true
    @State private var showingContext = false
    @Environment(\.colorScheme) private var scheme
    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: model.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker(tr(.readingInclude), selection: $model.reading.context) {
                    if let input = model.activeQuestion {
                        let depth = input.history.count + 1
                        Text(depth == 1 ? tr(.followUpContinueFirst) :
                            L10n.format(.followUpContinue, String(depth), language: model.language))
                            .tag(NoteReading.Context.branch(depth))
                        ForEach(input.history.indices.reversed(), id: \.self) { index in
                            Text(L10n.format(.followUpBranchAfter, String(index + 1), language: model.language))
                                .tag(NoteReading.Context.branch(index + 1))
                        }
                        Text(tr(.followUpOnlyInitial)).tag(NoteReading.Context.branch(0))
                        Divider()
                    } else if !model.reading.isFollowUp {
                        Text(tr(.readingBoth)).tag(NoteReading.Context.both)
                        Text(tr(.readingSource)).tag(NoteReading.Context.source)
                    }
                    Text(tr(model.reading.isFollowUp ? .followUpOnlyResult : .readingResult)).tag(NoteReading.Context.result)
                    if model.reading.selection != nil {
                        Text(tr(.readingSelected)).tag(NoteReading.Context.selection)
                    }
                }
                .accessibilityIdentifier("reading.context")
                Button(tr(.commonCancel)) { model.escape?() }
                    .accessibilityIdentifier("reading.cancel")
            }
            if case .branch(let count) = model.reading.context, let input = model.activeQuestion {
                ReadingDisclosure(model: model, key: .followUpHistory, expanded: showingContext) {
                    showingContext.toggle()
                }
                .accessibilityIdentifier("reading.contextPreview")
                if showingContext {
                    NoteSourceView(model: model, input: input, includeQuestion: false, through: count)
                        .id(count)
                }
            }
            if model.reading.context == .selection, let selection = model.reading.selection {
                Text(verbatim: selection).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
                    .accessibilityIdentifier("reading.selection")
            }
            SettingsTextEditor(text: $model.reading.question, focused: $focused,
                               palette: .init(dark: scheme == .dark), label: tr(.followUpPlaceholder),
                               identifier: "reading.question", placeholder: tr(.followUpPlaceholder), onSubmit: { model.ask?() })
                .frame(height: 60).padding(8)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
                    focused ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor)
                ).allowsHitTesting(false))
            HStack {
                if let destination = model.destination {
                    NoteDestinationLabel(destination: destination)
                }
                Spacer(minLength: 4)
                Button { model.ask?() } label: {
                    HStack(spacing: 6) {
                        Text(tr(.readingSend))
                        Text("⌘↩").opacity(0.8)
                    }
                }
                .buttonStyle(.borderedProminent).fixedSize()
                .disabled(model.reading.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(tr(.readingSend)).help(tr(.inputSubmitHint))
                .accessibilityIdentifier("reading.send")
            }
        }
        .padding(.bottom, 6)
        .onChange(of: model.reading.context) { _, _ in model.reading.dismissProblem() }
        .onChange(of: model.reading.question) { _, _ in
            if model.reading.problem?.key == .followUpTooLarge || model.reading.problem?.key == .followUpEmpty {
                model.reading.dismissProblem()
            }
        }
    }
}
