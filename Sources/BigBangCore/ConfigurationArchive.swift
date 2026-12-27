import Foundation

/// Preserve the historical tag until the enclosing configuration supplies its language and version.
struct ArchivedPreset: Decodable {
    let value: Preset
    private let retired: Bool

    private enum CodingKeys: String, CodingKey { case id, name, prompt, shortcut, builtIn, directInput, customReasoning, reasoning, modelOverride }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let identifier = try values.decodeIfPresent(String.self, forKey: .builtIn)
        retired = identifier == "visualize"
        let kind: Preset.BuiltIn?
        if let identifier, !retired {
            guard let current = Preset.BuiltIn(rawValue: identifier) else {
                throw DecodingError.dataCorruptedError(forKey: .builtIn, in: values, debugDescription: "Unknown built-in preset")
            }
            kind = current
        } else {
            kind = nil
        }
        var preset = try Preset(
            id: values.decode(UUID.self, forKey: .id),
            name: values.decode(String.self, forKey: .name),
            prompt: values.decode(String.self, forKey: .prompt),
            shortcut: values.decode(Shortcut.self, forKey: .shortcut),
            builtIn: kind,
            directInput: values.decodeIfPresent(Bool.self, forKey: .directInput))
        preset.modelOverride = try values.decodeIfPresent(String.self, forKey: .modelOverride) ?? ""
        preset.customReasoning = try values.decodeIfPresent(Bool.self, forKey: .customReasoning) ?? false
        preset.reasoning = try values.decodeIfPresent(ReasoningSettings.self, forKey: .reasoning) ?? ReasoningSettings()
        value = preset
    }

    static func restore(_ archived: [Self], upgradingFrom version: Int?,
                        language: AppLanguage, searchShortcut: Shortcut) -> [Preset] {
        guard let version else { return archived.map(\.value) }
        // Only exact historical values may replace persisted text. Never fall back to another language.
        let history = LocalizationResources.catalog(language: language.rawValue, table: "PresetHistory", bundle: L10n.resourceBundle)
        guard let boundary = history["v\(version).singleTurn"] else { return archived.map(\.value) }
        let defaults = Preset.defaults(for: language)
        let oldAssistantKey = Shortcut(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
        let occupied = Set(archived.map(\.value.shortcut.identity) + [searchShortcut.identity])
        return archived.compactMap { entry in
            let saved = entry.value
            if entry.retired {
                guard let name = history["visualize.name"], let task = history["v\(version).visualize"] else { return saved }
                let original = Preset(id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                                      name: name, prompt: boundary + "\n\n" + task,
                                      shortcut: .init(keyCode: 21, modifiers: 6144, label: "⌃⌥4"))
                return saved == original ? nil : saved
            }
            guard let kind = saved.builtIn, let task = history["v\(version).\(kind.rawValue)"],
                  let current = defaults.first(where: { $0.builtIn == kind && $0.id == saved.id }) else { return saved }
            var updated = saved
            let previousPrompt = kind == .assistant ? task : boundary + "\n\n" + task
            if saved.prompt.utf8.elementsEqual(previousPrompt.utf8) { updated.prompt = current.prompt }
            if kind == .assistant, saved.shortcut == oldAssistantKey, !occupied.contains(current.shortcut.identity) {
                updated.shortcut = current.shortcut
            }
            return updated
        }
    }
}
