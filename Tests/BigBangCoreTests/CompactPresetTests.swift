import XCTest
@testable import BigBangCore

final class CompactPresetTests: XCTestCase {
    private func upgraded(_ source: Configuration, version: Int) throws -> Configuration {
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        body["presetPromptVersion"] = version == 0 ? nil : version
        return try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: body))
    }

    func testBothPreviousCatalogsMigrateWithoutRecreatingDeletedDefaults() throws {
        for language in AppLanguage.allCases {
            for version in [0, 1] {
                let namespace = version == 0 ? "preset.legacy" : "preset.v1"
                func oldPrompt(_ name: String) -> String {
                    let prefix = name == "assistant" ? "" : L10n.string(namespace + ".singleTurn", language: language) + "\n\n"
                    return prefix + L10n.string(namespace + "." + name + ".instructions", language: language)
                }
                var settings = Configuration(language: language)
                settings.presets.remove(at: 1)
                settings.presets[0].customReasoning = true
                settings.presets[0].reasoning.effort = .none
                let expected = settings
                for index in settings.presets.indices {
                    settings.presets[index].prompt = oldPrompt(try XCTUnwrap(settings.presets[index].builtIn).rawValue)
                }
                settings.presets[2].shortcut = .init(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
                let old = Preset(id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                                 name: language == .english ? "📊 Visualize" : "📊 可视化",
                                 prompt: oldPrompt("visualize"), shortcut: .init(keyCode: 21, modifiers: 6144, label: "⌃⌥4"),
                                 builtIn: .visualize)
                settings.presets.insert(old, at: 0)
                XCTAssertEqual(try upgraded(settings, version: version), expected)

                settings.presets[0].customReasoning = true
                settings.presets[1].prompt += " "
                settings.presets.append(Preset(name: "Custom", prompt: "Keep", shortcut: Preset.defaults[3].shortcut))
                let saved = try upgraded(settings, version: version)
                try saved.validate()
                var customized = settings.presets[0]
                customized.builtIn = nil
                XCTAssertEqual(saved.presets[0], customized)
                XCTAssertEqual(saved.presets[1].prompt, settings.presets[1].prompt)
                XCTAssertEqual(saved.presets[3].shortcut, settings.presets[3].shortcut)
                XCTAssertEqual(saved.presets.last, settings.presets.last)
                XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(saved)), saved)
            }
        }
    }

    @MainActor func testClearAllAndUndoAreAtomicAndPreserveCustomizations() throws {
        var saved = Configuration(language: .english)
        saved.presets[0].prompt = "Keep my prompt"
        saved.presets[1].reasoning.effort = .medium
        let original = saved
        var fail = true
        let editor = SettingsEditor(configuration: saved, save: { candidate, _ in
            if fail { throw ValidationError("fixture") }
            saved = candidate
        }, deleteKey: {})
        XCTAssertFalse(editor.clearPresets())
        XCTAssertEqual(editor.draft, original)
        fail = false
        XCTAssertTrue(editor.clearPresets())
        XCTAssertTrue(saved.presets.isEmpty)
        XCTAssertTrue(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(saved)).presets.isEmpty)
        fail = true
        XCTAssertNil(editor.undoDeletePreset())
        XCTAssertTrue(editor.canUndoClear)
        fail = false
        XCTAssertEqual(editor.undoDeletePreset(), original.presets[0].id)
        XCTAssertEqual(saved, original)
        XCTAssertTrue(editor.clearPresets())
        XCTAssertNotNil(editor.addPreset())
        XCTAssertFalse(editor.canUndoClear)
        XCTAssertNil(editor.undoDeletePreset())
        XCTAssertEqual(saved.presets.count, 1)
    }
}
