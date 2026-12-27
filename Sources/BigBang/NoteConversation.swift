import AppKit
import BigBangCore

/// A navigation index, not a second transcript cache. Closing a leaf removes it.
/// A closed ancestor remains available only through a descendant's chosen history.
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
            // Deliberately narrowing to an answer or a selection starts a new root.
            // No prior question may reappear as an apparent ancestor of that material.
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
        note.window?.makeKeyAndOrderFront(nil)
    }

    /// Prefer the path currently being read. For a different limb, use the
    /// window that owns it, or a descendant that still carries the chosen turn.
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

    /// Rebuild the connected outline on demand from at most eight windows.
    /// Local answer IDs never enter a prompt, a cache key, or a persisted setting.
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
            // Push newest first so the oldest sibling is visited first,
            // regardless of which surviving window contributed its path.
            for child in (children[id] ?? []).sorted(by: { $0.created > $1.created }) {
                stack.append((child.id, depth + 1))
            }
        }
        return rows
    }
}
