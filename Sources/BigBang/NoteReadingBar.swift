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

struct NoteReadingBar: View {
    @ObservedObject var model: StickyModel
    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: model.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.reading.asking {
                FollowUpComposer(model: model)
            } else {
                actions
                if model.reading.showSource {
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
            Button { model.reading.showSource.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.reading.showSource ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                    Text(tr(.readingSource))
                }.frame(minHeight: 22).contentShape(Rectangle())
            }
            .fixedSize()
            .foregroundStyle(model.reading.showSource ? Color.accentColor : Color(nsColor: .labelColor))
            .accessibilityIdentifier("reading.source")
            .accessibilityValue(model.reading.showSource ? tr(.commonOn) : tr(.commonOff))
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

struct NoteSourceView: View {
    @ObservedObject var model: StickyModel
    let input: FollowUpInput?
    var includeQuestion = true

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
                } else {
                    Text(verbatim: model.source).accessibilityIdentifier("reading.original")
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: 106).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(Color.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            Capsule().fill(Color.accentColor.opacity(0.50)).frame(width: 2).padding(.vertical, 5)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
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
    @Environment(\.colorScheme) private var scheme
    private func tr(_ key: L10n.Key) -> String { L10n.string(key, language: model.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker(tr(.readingInclude), selection: $model.reading.context) {
                    if !model.reading.isFollowUp {
                        Text(tr(.readingBoth)).tag(FollowUpInput.Context.both)
                        Text(tr(.readingSource)).tag(FollowUpInput.Context.source)
                    }
                    Text(tr(.readingResult)).tag(FollowUpInput.Context.result)
                    if model.reading.selection != nil {
                        Text(tr(.readingSelected)).tag(FollowUpInput.Context.selection)
                    }
                }
                .accessibilityIdentifier("reading.context")
                Button(tr(.commonCancel)) { model.escape?() }
                    .accessibilityIdentifier("reading.cancel")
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
