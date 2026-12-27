import XCTest
@testable import BigBangCore

final class CompactPresetTests: XCTestCase {
    private func upgraded(_ source: Configuration, version: Int, firstBuiltIn: String? = nil) throws -> Configuration {
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        body["presetPromptVersion"] = version == 0 ? nil : version
        if let firstBuiltIn {
            var presets = try XCTUnwrap(body["presets"] as? [[String: Any]])
            presets[0]["builtIn"] = firstBuiltIn
            body["presets"] = presets
        }
        return try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: body))
    }

    func testBothPreviousCatalogsMigrateWithoutRecreatingDeletedDefaults() throws {
        for language in AppLanguage.allCases {
            for version in [0, 1] {
                var settings = Configuration(language: language)
                settings.presets.remove(at: 1)
                settings.presets[0].customReasoning = true
                settings.presets[0].reasoning.effort = .none
                let expected = settings
                for index in settings.presets.indices {
                    settings.presets[index].prompt = try historicalPrompt(version: version, name: XCTUnwrap(settings.presets[index].builtIn).rawValue, language: language)
                }
                settings.presets[2].shortcut = .init(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
                let old = Preset(id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                                 name: language == .english ? "📊 Visualize" : "📊 可视化",
                                 prompt: try historicalPrompt(version: version, name: "visualize", language: language), shortcut: .init(keyCode: 21, modifiers: 6144, label: "⌃⌥4"))
                settings.presets.insert(old, at: 0)
                XCTAssertEqual(try upgraded(settings, version: version, firstBuiltIn: "visualize"), expected)
                // An untagged custom preset can match every historical field, including its UUID.
                XCTAssertEqual(try upgraded(settings, version: version).presets.first, old)

                settings.presets[0].customReasoning = true
                settings.presets[1].prompt += " "
                settings.presets.append(Preset(name: "Custom", prompt: "Keep", shortcut: Preset.defaults[3].shortcut))
                let saved = try upgraded(settings, version: version, firstBuiltIn: "visualize")
                try saved.validate()
                XCTAssertEqual(saved.presets[0], settings.presets[0])
                XCTAssertEqual(saved.presets[1].prompt, settings.presets[1].prompt)
                XCTAssertEqual(saved.presets[3].shortcut, settings.presets[3].shortcut)
                XCTAssertEqual(saved.presets.last, settings.presets.last)
                XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(saved)), saved)
            }
        }
    }

    func testMigrationPreservesCanonicallyEquivalentEdits() throws {
        for version in [0, 1] {
            var settings = Configuration(language: .simplifiedChinese)
            let retired = try historicalPrompt(version: version, name: "visualize", language: settings.language)
            let translate = try historicalPrompt(version: version, name: "translate", language: settings.language)
            settings.presets[0].prompt = translate.replacingOccurrences(of: "处理", with: "处\u{F9E4}")
            settings.presets.insert(Preset(
                id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                name: "📊 可视化", prompt: retired.replacingOccurrences(of: "流程", with: "\u{F9CA}程"),
                shortcut: .init(keyCode: 21, modifiers: 6144, label: "⌃⌥4")), at: 0)
            for (original, edited) in zip([retired, translate], settings.presets) {
                XCTAssertEqual(original, edited.prompt)
                XCTAssertFalse(original.utf8.elementsEqual(edited.prompt.utf8))
            }
            let saved = try upgraded(settings, version: version, firstBuiltIn: "visualize")
            XCTAssertEqual(saved.presets.map { Array($0.prompt.utf8) }, settings.presets.map { Array($0.prompt.utf8) })
        }
    }

    func testPresetEqualityDetectsChangesToStoredText() {
        for field in [\Preset.name, \Preset.prompt, \Preset.modelOverride, \Preset.shortcut.label] {
            var original = Preset.defaults[0]
            original[keyPath: field] = "流程"
            var edited = original
            edited[keyPath: field] = "\u{F9CA}程"
            XCTAssertNotEqual(original, edited)
        }
    }

    func testUnsupportedArchiveVersionsCannotBeRewrittenAsCurrent() {
        for version in [-1, 3] {
            XCTAssertThrowsError(try upgraded(Configuration(), version: version)) { error in
                guard case DecodingError.dataCorrupted(let context) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(context.codingPath.last?.stringValue, "presetPromptVersion")
            }
        }
    }

    func testAssistantMigrationRespectsSearchShortcut() throws {
        var settings = Configuration(language: .english)
        settings.searchShortcut = settings.presets[3].shortcut
        settings.presets[3].shortcut = .init(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
        try settings.validate()
        let saved = try upgraded(settings, version: 1)
        XCTAssertEqual(saved, settings)
        try saved.validate()
    }

    func testCurrentArchivePreservesRetiredPresetAsCustomAndRejectsUnknownKinds() throws {
        var settings = Configuration(language: .english)
        settings.presets[0].builtIn = nil
        settings.presets[0].modelOverride = "custom-model"
        let saved = try upgraded(settings, version: 2, firstBuiltIn: "visualize")
        XCTAssertEqual(saved, settings)
        XCTAssertThrowsError(try upgraded(settings, version: 2, firstBuiltIn: "unknown"))
    }

    @MainActor func testClearAllAndUndoAreAtomicAndPreserveCustomizations() throws {
        var saved = Configuration(language: .english)
        saved.presets[0].prompt = "Keep my prompt"
        saved.presets[1].reasoning.effort = .medium
        let original = saved
        var fail = true
        let editor = SettingsEditor(configuration: saved, save: { candidate, _ in
            if fail { throw AppError.literal("fixture") }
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
