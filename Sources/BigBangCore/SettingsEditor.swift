import Foundation
import Combine
import CryptoKit

/// Valid edits are persisted automatically; temporary invalid input keeps the last valid configuration.
@MainActor public final class SettingsEditor: ObservableObject {
    @Published public var draft: Configuration {
        didSet {
            guard !savingPresetTransaction, oldValue != draft else { return }
            let immediate = oldValue.searchShortcut != draft.searchShortcut ||
                oldValue.copyFallback != draft.copyFallback || oldValue.apiMode != draft.apiMode || oldValue.language != draft.language ||
                oldValue.resultCache != draft.resultCache || oldValue.sharedDocumentPrefix != draft.sharedDocumentPrefix ||
                oldValue.includeShortText != draft.includeShortText ||
                oldValue.streaming != draft.streaming || oldValue.reasoningEffort != draft.reasoningEffort ||
                oldValue.includeStreamUsage != draft.includeStreamUsage || oldValue.thinking != draft.thinking ||
                !oldValue.presets.elementsEqual(draft.presets) {
                    $0.id == $1.id && $0.shortcut == $1.shortcut && $0.directInput == $1.directInput &&
                        $0.customReasoning == $1.customReasoning && $0.reasoning == $1.reasoning
                }
            if immediate { flush() } else { scheduleSave() }
        }
    }
    @Published public var apiKeyInput = "" {
        didSet {
            guard !clearingKeyInput, oldValue != apiKeyInput else { return }
            // Re-entering even the same key is an explicit replacement. The
            // Keychain item may have been changed or removed by another app.
            if oldValue.isEmpty { savedKeyDigest = nil }
            pendingKeyFailure = nil
            scheduleSave()
        }
    }
    @Published public var hasKey: Bool {
        didSet {
            if !hasKey && apiKeyInput.isEmpty { savedKeyDigest = nil }
        }
    }
    @Published public var failure: AppError?
    public var error: String? { failure?.message(language: draft.language) }
    @Published public private(set) var lastDeletedPreset: Preset?
    private let save: (Configuration, String) throws -> Void
    private let deleteKey: () throws -> Void
    private let saveDelay: Duration
    private var pending: Task<Void, Never>?
    private var saved: Configuration
    // Session-only comparison after the retained settings window clears its secure field.
    private var savedKeyDigest: SHA256.Digest?
    private var pendingKeyFailure: AppError?
    private var clearingKeyInput = false
    private var savingPresetTransaction = false
    @Published private var clearedPresets: [Preset] = []
    public var canUndoClear: Bool { !clearedPresets.isEmpty && draft.presets.isEmpty }
    private var deletedPresetIndex: Int?
    /// Only this exact, unedited default may be replaced when undoing the pending deletion.
    private var restoredDeletedPreset: Preset?

    public init(configuration: Configuration, hasKey: Bool = false, saveDelay: Duration = .milliseconds(300),
                save: @escaping (Configuration, String) throws -> Void, deleteKey: @escaping () throws -> Void) {
        draft = configuration; saved = configuration; self.hasKey = hasKey
        self.saveDelay = saveDelay; self.save = save; self.deleteKey = deleteKey
    }
    private func scheduleSave() {
        pending?.cancel()
        pending = Task { @MainActor [weak self, saveDelay] in
            do { try await Task.sleep(for: saveDelay) } catch { return }
            self?.flush()
        }
    }
    private func normalizedDraft() throws -> Configuration {
        var candidate = draft
        candidate.model = candidate.model.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.apiBaseURL = try APIEndpoint(candidate.apiBaseURL).normalizedURL
        for index in candidate.presets.indices where !candidate.presets[index].modelOverride.isEmpty {
            candidate.presets[index].modelOverride = candidate.presets[index].modelOverride
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return candidate
    }
    private var trimmedKey: String { apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func keyDigest(_ key: String) -> SHA256.Digest { SHA256.hash(data: Data(key.utf8)) }
    private var pendingKey: Bool {
        !apiKeyInput.isEmpty && (trimmedKey.isEmpty || keyDigest(trimmedKey) != savedKeyDigest)
    }
    public var hasUnsavedChanges: Bool {
        pendingKey || (try? normalizedDraft()) != saved
    }
    /// Only test a persisted configuration. An invalid replacement must never fall back to the previous key.
    public func prepareConnectionTest(readKey: () throws -> String) throws -> (configuration: Configuration, apiKey: String)? {
        flush()
        guard failure == nil else { return nil }
        let key = try readKey()
        guard hasKey == !key.isEmpty, savedKeyDigest == nil || savedKeyDigest == keyDigest(key) else {
            throw AppError(.serviceKeyChanged)
        }
        return (saved, key)
    }
    public func flush() {
        do { try saveChanges() }
        catch {
            let problem = AppError(catching: error)
            pendingKeyFailure = pendingKey ? problem : nil
            failure = problem
        }
    }
    private func saveChanges() throws {
        pending?.cancel(); pending = nil
        var candidate = try normalizedDraft()
        let needsKey = pendingKey
        let deferService = savingPresetTransaction && needsKey
        if deferService {
            // Never send the previous credential to a draft endpoint while its replacement is pending.
            var transaction = saved
            transaction.presets = candidate.presets
            transaction.language = candidate.language
            candidate = transaction
        }
        try candidate.validate()
        let keyChanged = !deferService && needsKey
        let key = keyChanged ? trimmedKey : ""
        if keyChanged {
            guard !key.isEmpty else { throw AppError(.validationAPIKey) }
            try ModelRequest.validateAPIKey(key)
        }
        if candidate != saved || keyChanged {
            try save(candidate, key)
            saved = candidate
            if keyChanged { savedKeyDigest = keyDigest(key); hasKey = true }
        }
        // A preset retry clears its own failure, even if a separate key save is still pending.
        if !deferService { pendingKeyFailure = nil }
        failure = pendingKeyFailure
    }
    public func finishEditing() {
        flush()
        if !pendingKey { clearKeyInput() }
    }
    private func clearKeyInput() {
        guard !apiKeyInput.isEmpty else { return }
        clearingKeyInput = true
        apiKeyInput = ""
        clearingKeyInput = false
    }
    @discardableResult public func addPreset() -> UUID? {
        let preset = Preset(name: L10n.string(.presetNewName, language: draft.language),
                            prompt: L10n.string(.presetNewInstructions, language: draft.language), shortcut: .unbound)
        var candidate = draft
        candidate.presets.append(preset)
        return persistPresetTransaction(candidate) ? preset.id : nil
    }
    @discardableResult public func clearPresets() -> Bool {
        let previous = draft.presets
        guard !previous.isEmpty else { return false }
        var candidate = draft
        candidate.presets = []
        guard persistPresetTransaction(candidate) else { return false }
        dismissDeletedPreset()
        clearedPresets = previous
        return true
    }

    /// Deletes one preset and retains its complete contents and position for a single undo.
    @discardableResult public func deletePreset(id: UUID) -> Bool {
        guard let index = draft.presets.firstIndex(where: { $0.id == id }) else { return false }
        var candidate = draft
        let deleted = candidate.presets.remove(at: index)
        guard persistPresetTransaction(candidate) else { return false }
        restoredDeletedPreset = nil
        deletedPresetIndex = index
        lastDeletedPreset = deleted
        return true
    }
    /// Restores the last deletion without replacing later edits or remapping its original shortcut.
    @discardableResult public func undoDeletePreset() -> UUID? {
        if canUndoClear {
            var candidate = draft
            candidate.presets = clearedPresets
            guard persistPresetTransaction(candidate) else { return nil }
            return candidate.presets.first?.id
        }
        guard let preset = lastDeletedPreset, let index = deletedPresetIndex else { return nil }
        var candidate = draft
        if let existingIndex = candidate.presets.firstIndex(where: { $0.id == preset.id }) {
            guard let restoredDeletedPreset, candidate.presets[existingIndex] == restoredDeletedPreset else {
                failure = AppError(.presetAlreadyExists)
                return nil
            }
            candidate.presets.remove(at: existingIndex)
        }
        if preset.shortcut != .unbound,
           candidate.searchShortcut.identity == preset.shortcut.identity ||
            candidate.presets.contains(where: { $0.shortcut.identity == preset.shortcut.identity }) {
            failure = AppError(.presetShortcutTaken)
            return nil
        }
        candidate.presets.insert(preset, at: min(index, candidate.presets.count))
        guard persistPresetTransaction(candidate) else { return nil }
        dismissDeletedPreset()
        return preset.id
    }
    public func dismissDeletedPreset() {
        clearedPresets = []
        lastDeletedPreset = nil
        deletedPresetIndex = nil
        restoredDeletedPreset = nil
    }
    private func persistPresetTransaction(_ candidate: Configuration) -> Bool {
        do { try candidate.validate() } catch { failure = AppError(catching: error); return false }
        let previousDraft = draft
        savingPresetTransaction = true
        defer {
            savingPresetTransaction = false
            // A preset save must leave credential text to its own debounce, including after rollback.
            if pendingKey { scheduleSave() }
        }
        draft = candidate
        do { try saveChanges() }
        catch {
            draft = previousDraft
            failure = AppError(catching: error)
            return false
        }
        if !candidate.presets.isEmpty && !clearedPresets.isEmpty { clearedPresets = [] }
        return true
    }
    /// Updates only untouched default content; identity, order, shortcuts, and custom edits survive.
    @discardableResult public func changeLanguage(to language: AppLanguage) -> Bool {
        guard language != draft.language else { return true }
        var candidate = draft
        let previousDefaults = Preset.defaults(for: draft.language)
        let nextDefaults = Preset.defaults(for: language)
        func localized(_ preset: Preset) -> Preset {
            guard let builtIn = preset.builtIn,
                  let oldDefault = previousDefaults.first(where: { $0.builtIn == builtIn }),
                  let newDefault = nextDefaults.first(where: { $0.builtIn == builtIn }) else { return preset }
            var result = preset
            if preset.name.utf8.elementsEqual(oldDefault.name.utf8) { result.name = newDefault.name }
            if preset.prompt.utf8.elementsEqual(oldDefault.prompt.utf8) { result.prompt = newDefault.prompt }
            return result
        }
        // Only a still-pristine restored default may be overwritten on undo.
        // Establish that before translating, when an edit is still distinguishable.
        let replaceable = restoredDeletedPreset.flatMap { draft.presets.contains($0) ? localized($0) : nil }
        candidate.presets = candidate.presets.map(localized)
        candidate.language = language
        guard persistPresetTransaction(candidate) else { return false }
        lastDeletedPreset = lastDeletedPreset.map(localized)
        clearedPresets = clearedPresets.map(localized)
        restoredDeletedPreset = replaceable
        L10n.currentLanguage = language
        return true
    }
    /// Adds only missing defaults, preserving every existing preset and its edits.
    @discardableResult public func restoreDefaultPresets() -> [UUID] {
        var candidate = draft
        var added: [UUID] = []
        var restoredPendingDeletion: Preset?
        var occupied = Set(candidate.presets.map { $0.shortcut.identity } + [candidate.searchShortcut.identity])
        for var preset in Preset.defaults(for: candidate.language) {
            guard !candidate.presets.contains(where: { $0.builtIn == preset.builtIn || $0.id == preset.id }) else { continue }
            if occupied.contains(preset.shortcut.identity) {
                preset.shortcut = .unbound
            }
            occupied.insert(preset.shortcut.identity)
            candidate.presets.append(preset); added.append(preset.id)
            if preset.id == lastDeletedPreset?.id { restoredPendingDeletion = preset }
        }
        guard !added.isEmpty else { return [] }
        guard persistPresetTransaction(candidate) else { return [] }
        if let restoredPendingDeletion { restoredDeletedPreset = restoredPendingDeletion }
        return added
    }
    /// Moves an existing preset by one place and persists the complete order atomically.
    @discardableResult public func movePreset(id: UUID, by distance: Int) -> Bool {
        guard distance == -1 || distance == 1,
              let index = draft.presets.firstIndex(where: { $0.id == id }) else { return false }
        let destination = index + distance
        guard draft.presets.indices.contains(destination) else { return false }
        var candidate = draft
        candidate.presets.swapAt(index, destination)
        return persistPresetTransaction(candidate)
    }
    public func deleteCredential() {
        pending?.cancel(); pending = nil
        do {
            try deleteKey()
            clearKeyInput()
            hasKey = false
            flush()
        } catch { failure = AppError(catching: error) }
    }
    deinit { pending?.cancel() }
}
