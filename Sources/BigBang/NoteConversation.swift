import AppKit
import BigBangCore

/// Builds the outline from open notes. Closed turns survive only in their descendants' histories.
@MainActor final class NoteConversation: ObservableObject {
    struct Row: Identifiable {
        let id: UUID
        let question: String?
        let depth: Int
        let open: Bool
        let fork: Int?
        let canForkElsewhere: Bool
    }

    private struct Member {
        weak var window: StickyWindow?
    }

    @Published private var members: [Member] = []

    func attach(_ child: StickyWindow, to parent: StickyWindow, input: FollowUpInput) {
        let origin = parent.model.reading
        let path: [NoteReading.Answer]
        if case .branch(let count) = origin.context {
            path = Array((origin.ancestors + [origin.answer]).prefix(count + 1))
        } else {
            // A follow-up scoped to just the answer or a selection starts a new conversation.
            path = [origin.isFollowUp ? NoteReading.Answer() : origin.answer]
        }
        child.model.reading.ancestors = path
        child.model.reading.followUp = input
        child.model.reading.sentTo = origin.questionDestination
        child.model.draft = input.question
        for note in [parent, child] where note.model.conversation !== self {
            note.model.conversation = self
            members.append(Member(window: note))
        }
    }

    func detach(_ model: StickyModel) {
        members.removeAll { $0.window == nil || $0.window?.model === model }
        model.conversation = nil
        for member in members {
            if let other = member.window?.model, other.reading.showBranches, !hasBranches(for: other) {
                other.reading.showBranches = false
            }
        }
    }

    func hasBranches(for model: StickyModel) -> Bool {
        if model.activeQuestion != nil && !model.reading.ancestors.isEmpty { return true }
        return members.contains { member in
            guard let other = member.window?.model, other.activeQuestion != nil else { return false }
            return other.reading.ancestors.first == model.reading.answer
        }
    }

    func reveal(_ id: UUID) {
        guard let note = members.compactMap(\.window).first(where: { $0.model.reading.answerID == id }) else { return }
        note.revealForReading()
    }

    /// Prefer the current branch, then any open note whose history includes this turn.
    func ask(from id: UUID, in model: StickyModel) {
        let others = members.compactMap { $0.window?.model }.filter { $0 !== model }
        for candidate in [model] + others where candidate.hasCompleteResult && !candidate.reading.asking {
            guard let input = candidate.activeQuestion else { continue }
            let path = candidate.reading.ancestors
            if candidate.reading.answerID == id {
                candidate.forkQuestion?(input.history.count + 1)
                return
            }
            // A root note can have several material scopes. Never infer one from a sibling.
            if let index = path.firstIndex(where: { $0.id == id }), index > 0 || candidate === model {
                candidate.forkQuestion?(index)
                return
            }
        }
    }

    /// Answer IDs link branches locally and never enter prompts, cache keys or preferences.
    func rows(for model: StickyModel) -> [Row] {
        var children: [UUID: [NoteReading.Answer]] = [:]
        var parent: [UUID: UUID] = [:]
        var titles: [UUID: String] = [:]
        var open = Set<UUID>()
        var available = Set<UUID>()
        for member in members {
            guard let note = member.window?.model else { continue }
            let reading = note.reading
            open.insert(reading.answerID)
            guard let input = note.activeQuestion, reading.ancestors.count == input.history.count + 1 else { continue }
            let path = reading.ancestors + [reading.answer]
            if note !== model, note.hasCompleteResult, !reading.asking {
                available.formUnion(path.dropFirst().map(\.id))
            }
            for index in reading.ancestors.indices {
                let source = path[index].id, target = path[index + 1]
                guard parent[target.id] == nil else { continue }
                parent[target.id] = source
                children[source, default: []].append(target)
                titles[target.id] = index < input.history.count ? input.history[index].question : input.question
            }
        }

        let reading = model.reading
        var root = reading.answerID
        while let previous = parent[root] { root = previous }
        guard children[root] != nil else { return [] }
        var forks: [UUID: Int] = [:]
        if model.activeQuestion != nil, model.hasCompleteResult {
            for (index, answer) in (reading.ancestors + [reading.answer]).enumerated() {
                forks[answer.id] = index
            }
        }
        var rows: [Row] = []
        var stack = [(root, 0)]
        while let (id, depth) = stack.popLast() {
            rows.append(Row(id: id, question: titles[id], depth: depth, open: open.contains(id),
                            fork: forks[id], canForkElsewhere: available.contains(id)))
            // Push newest first so siblings still appear oldest first after a parent closes.
            for child in (children[id] ?? []).sorted(by: { $0.created > $1.created }) {
                stack.append((child.id, depth + 1))
            }
        }
        return rows
    }
}
