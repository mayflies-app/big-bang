import XCTest
@testable import BigBangCore

@MainActor private final class LanguageSink {
    var configuration: Configuration
    var writes = 0
    var keyWrites = 0
    var didSaveKey: (() -> Void)?
    var fail = false
    init(_ configuration: Configuration = Configuration(language: .simplifiedChinese)) { self.configuration = configuration }
    func editor(saveDelay: Duration = .seconds(30)) -> SettingsEditor {
        SettingsEditor(configuration: configuration, saveDelay: saveDelay, save: { candidate, key in
            if self.fail { throw AppError.literal("保存失败") }
            self.configuration = candidate; self.writes += 1
            if !key.isEmpty {
                self.keyWrites += 1
                self.didSaveKey?()
            }
        }, deleteKey: {})
    }
}

func historicalPrompt(version: Int, name: String, language: AppLanguage) throws -> String {
    let history = LocalizationResources.catalog(language: language.rawValue, table: "PresetHistory", bundle: L10n.resourceBundle)
    let prefix = name == "assistant" ? "" : try XCTUnwrap(history["v\(version).singleTurn"]) + "\n\n"
    return prefix + (try XCTUnwrap(history["v\(version).\(name)"]))
}

final class LocalizationTests: XCTestCase {
    override func tearDown() { L10n.currentLanguage = .simplifiedChinese; super.tearDown() }

    func testFirstLaunchUsesFirstSupportedPreferredLanguage() {
        XCTAssertEqual(AppLanguage.preferred(in: ["fr-FR", "zh-Hant-TW", "en-US"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.preferred(in: ["de-DE", "en_GB", "zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.preferred(in: ["fr", "ja"]), .english)
        XCTAssertEqual(AppLanguage.preferred(in: []), .english)
        XCTAssertEqual(AppLanguage.preferred(in: ["zh-Hans-CN"]), .simplifiedChinese)
        let firstLaunch = Configuration()
        XCTAssertEqual(firstLaunch.language, AppLanguage.preferred(in: Locale.preferredLanguages))
        XCTAssertEqual(firstLaunch.presets, Preset.defaults(for: firstLaunch.language))
    }

    func testLanguageSelectionPersistsAndReloadKeepsEditedPresets() throws {
        for language in AppLanguage.allCases {
            var configuration = Configuration(language: language)
            configuration.presets[0].name = "User title"
            configuration.presets[1].prompt = "User instructions"
            configuration.presets.reverse()
            XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(configuration)), configuration)
        }
        let english = try JSONDecoder().decode(Configuration.self, from: Data("{\"language\":\"en\"}".utf8))
        XCTAssertEqual(english.presets, Preset.defaults(for: .english))
    }

    func testDefaultsKeepIdentityAndUseLanguageSpecificInstructions() {
        let chinese = Preset.defaults(for: .simplifiedChinese)
        let english = Preset.defaults(for: .english)
        XCTAssertEqual(chinese, Preset.defaults)
        XCTAssertEqual(chinese.map(\.id), english.map(\.id))
        XCTAssertEqual(chinese.map(\.builtIn), english.map(\.builtIn))
        XCTAssertEqual(chinese.map(\.shortcut), english.map(\.shortcut))
        XCTAssertEqual(english.map(\.name), ["🌐 Translate", "💡 Explain", "📝 Summarize", "🤖 Assistant"])
        XCTAssertTrue(english[0].prompt.contains("Simplified Chinese"))
        XCTAssertTrue(english[0].prompt.contains("English"))
        XCTAssertTrue(english[1].prompt.contains("in English"))
        XCTAssertTrue(english[2].prompt.contains("in English"))
    }

    func testSourcePresetsUseOneSharedBoundaryAndOneTask() throws {
        for language in AppLanguage.allCases {
            let boundary = L10n.string(.promptSingleTurn, language: language)
            for preset in Preset.defaults(for: language) where preset.builtIn != .assistant {
                let kind = try XCTUnwrap(preset.builtIn)
                let tasks: [Preset.BuiltIn: L10n.Key] = [
                    .translate: .promptTranslate, .explain: .promptExplain,
                    .summarize: .promptSummarize
                ]
                let task = L10n.string(try XCTUnwrap(tasks[kind]), language: language)
                XCTAssertEqual(preset.prompt, boundary + "\n\n" + task)
            }
        }
    }

    func testUnversionedPromptsUpgradeOnlyExactBuiltInMatches() throws {
        for language in AppLanguage.allCases {
            var current = Configuration(language: language)
            current.presets.reverse()
            current.presets[0].directInput.toggle()
            current.presets[1].name = "Edited"
            current.presets[2].shortcut = .init(keyCode: 28, modifiers: 6144, label: "⌃⌥8")
            var old = current
            for index in old.presets.indices {
                let kind = try XCTUnwrap(old.presets[index].builtIn)
                let legacy = try historicalPrompt(version: 0, name: kind.rawValue, language: language)
                XCTAssertNotEqual(legacy, current.presets[index].prompt)
                old.presets[index].prompt = legacy
            }
            // A copied prompt without a built-in identity and even a whitespace-only edit must survive.
            let custom = Preset(name: "Copy", prompt: old.presets[0].prompt,
                                shortcut: .init(keyCode: 26, modifiers: 6144, label: "⌃⌥7"))
            current.presets.append(custom)
            old.presets.append(custom)
            func loadLegacy(_ configuration: Configuration) throws -> Configuration {
                let data = try JSONEncoder().encode(configuration)
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                object.removeValue(forKey: "presetPromptVersion")
                return try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: object))
            }
            XCTAssertEqual(try loadLegacy(old), current)
            // Re-entering a previous prompt in the new app is an intentional edit.
            XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(old)), old)
            old.presets[1].prompt += " "
            current.presets[1].prompt = old.presets[1].prompt
            XCTAssertEqual(try loadLegacy(old), current)
        }
    }

    func testAssistantUsesStandaloneInstructionsForDirectRequests() throws {
        for language in AppLanguage.allCases {
            let assistant = try XCTUnwrap(Preset.defaults(for: language).first { $0.builtIn?.rawValue == "assistant" })
            XCTAssertEqual(assistant.prompt, L10n.string(.promptAssistant, language: language))
            XCTAssertFalse(assistant.prompt.contains(L10n.string(.promptSingleTurn, language: language)))
        }
    }

    func testLocalizationUsesExplicitLanguageAndErrorsTranslateDynamically() throws {
        XCTAssertEqual(L10n.string(.validationModelRequired, language: .english), "Enter a model name.")
        XCTAssertEqual(AppError.literal("app.name").localizedDescription, "app.name")
        let error = AppError(.errorKeychain, "100% 中文")
        XCTAssertEqual(error.message(language: .simplifiedChinese), "钥匙串操作失败（100% 中文）。请检查系统钥匙串授权。")
        L10n.currentLanguage = .english
        XCTAssertEqual(error.localizedDescription, "Keychain operation failed (100% 中文). Check your Keychain permissions.")
        XCTAssertEqual(L10n.format(.apiStatus, "503", language: .english),
                       "The API request failed (HTTP 503). Check the service status.")
        L10n.currentLanguage = .simplifiedChinese
        XCTAssertEqual(error.localizedDescription, "钥匙串操作失败（100% 中文）。请检查系统钥匙串授权。")
    }

    func testShortcutErrorsResolveSpecialKeysAtDisplayTime() {
        for (code, stored, chinese): (UInt32, String, String) in [
            (114, "⌃⌥Help", "⌃⌥帮助"), (10, "⌃⌥Key 10", "⌃⌥按键 10"),
            (10, "⌃⌥Help", "⌃⌥Help"), (10, "⌃⌥Key 11", "⌃⌥Key 11"), (114, "⌃⌥Aide", "⌃⌥Aide")
        ] {
            let shortcut = Shortcut(keyCode: code, modifiers: 0x1800, label: stored)
            let error = AppError.shortcutRegistration(shortcut, -1)
            XCTAssertEqual(error.key, .errorShortcut)
            XCTAssertEqual(shortcut.displayLabel(language: .simplifiedChinese), chinese)
            XCTAssertEqual(error.message(language: .simplifiedChinese),
                           L10n.format(.errorShortcut, chinese, "-1", language: .simplifiedChinese))
            XCTAssertEqual(error.message(language: .english),
                           L10n.format(.errorShortcut, stored, "-1", language: .english))
            XCTAssertEqual(shortcut.label, stored)
        }
    }

    func testLanguageNamesAndReasoningLevelsUseDisplayText() {
        XCTAssertEqual(AppLanguage.english.title, "English")
        XCTAssertEqual(AppLanguage.simplifiedChinese.title, "简体中文")
        let levels = ReasoningEffort.allCases
        XCTAssertEqual(levels.map { $0.title(language: .english) },
                       ["Service Default", "Off", "Minimal", "Low", "Medium", "High", "Extra High", "Maximum"])
        XCTAssertEqual(levels.map { $0.title(language: .simplifiedChinese) },
                       ["服务默认", "关闭推理", "最低", "低", "中", "高", "极高", "最高"])
    }

    func testSourceTablesDeclareEachKeyOnceInBothLanguages() throws {
        // Property-list decoding collapses duplicate keys, so inspect the source declarations too.
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/BigBangCore/Resources")
        for table in ["Localizable", "PresetHistory"] {
            for language in AppLanguage.allCases {
                let url = resources.appendingPathComponent("\(language.rawValue).lproj/\(table).strings")
                let source = try String(contentsOf: url, encoding: .utf8)
                let keys = source.matches(of: #/(?m)^\s*"([^"]+)"\s*=/#).map { String($0.1) }
                let catalog = LocalizationResources.catalog(language: language.rawValue, table: table, bundle: L10n.resourceBundle)
                XCTAssertEqual(keys, catalog.keys.sorted(), url.lastPathComponent)
            }
        }
    }

    func testResourceCatalogsHaveMatchingKeysAndFormatArguments() throws {
        let english = LocalizationResources.catalog(language: "en", bundle: L10n.resourceBundle)
        let chinese = LocalizationResources.catalog(language: "zh-Hans", bundle: L10n.resourceBundle)
        XCTAssertEqual(Set(english.keys), Set(L10n.Key.allCases.map(\.rawValue)))
        for (key, value) in english {
            XCTAssertNotNil(key.range(of: #"^[a-z][a-zA-Z0-9]*\.[a-z][a-zA-Z0-9]*$"#, options: .regularExpression), key)
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertFalse(chinese[key, default: ""].isEmpty, key)
            XCTAssertNil(value.range(of: #"\p{Han}"#, options: .regularExpression), key)
        }
        XCTAssertEqual(Set(english.keys), Set(chinese.keys))
        for language in AppLanguage.allCases {
            let history = LocalizationResources.catalog(language: language.rawValue, table: "PresetHistory", bundle: L10n.resourceBundle)
            XCTAssertEqual(history.count, 13)
            for version in 0...1 {
                for name in ["assistant", "translate", "explain", "summarize", "visualize"] {
                    XCTAssertFalse(try historicalPrompt(version: version, name: name, language: language).isEmpty)
                }
            }
        }
        XCTAssertEqual(english["general.language"], "Interface Language")
        XCTAssertEqual(chinese["general.language"], "界面语言")
        XCTAssertEqual(L10n.string(.builtinTranslate, language: .english), "🌐 Translate")
        for language in AppLanguage.allCases {
            let preview = L10n.string(.demoOutput, language: language)
            XCTAssertEqual(preview.components(separatedBy: "\n\n").count, 4)
            XCTAssertTrue(preview.hasPrefix("**"))
        }
        let placeholder = try NSRegularExpression(pattern: #"%(?:[0-9]+\$)?[-+ #0]*[0-9]*(?:\.[0-9]+)?[hlLzjt]*[@diuoxXfFeEgGaAcCsSp]"#)
        func arguments(_ value: String) -> [String] {
            placeholder.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap {
                Range($0.range, in: value).map { String(value[$0]) }
            }
        }
        for key in english.keys {
            XCTAssertEqual(arguments(english[key]!), arguments(chinese[key]!), key)
        }
    }

    @MainActor func testLanguageSwitchPersistsImmediatelyAndRoundTripRestoresDefaults() {
        let sink = LanguageSink(); let form = sink.editor()
        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertEqual(sink.writes, 1)
        XCTAssertEqual(sink.configuration.language, .english)
        XCTAssertEqual(sink.configuration.presets, Preset.defaults(for: .english))
        XCTAssertTrue(form.changeLanguage(to: .simplifiedChinese))
        XCTAssertEqual(sink.configuration.presets, Preset.defaults)
        XCTAssertEqual(sink.writes, 2)
        XCTAssertTrue(form.changeLanguage(to: .simplifiedChinese))
        XCTAssertEqual(sink.writes, 2)
    }

    @MainActor func testSwitchPreservesEditedFieldsCustomPresetsIDsShortcutsAndOrder() {
        var configuration = Configuration(language: .simplifiedChinese)
        configuration.presets[0].name = "保留名称"
        configuration.presets[1].prompt = "保留指令"
        let explanationID = configuration.presets[1].id
        configuration.presets[2].shortcut = .init(keyCode: 22, modifiers: 6144, label: "⌃⌥6")
        configuration.presets.reverse()
        let custom = Preset(name: "自定义", prompt: "自定义指令", shortcut: .init(keyCode: 28, modifiers: 6144, label: "⌃⌥8"))
        configuration.presets.insert(custom, at: 1)
        let sink = LanguageSink(configuration); let form = sink.editor()
        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertEqual(form.draft.presets.map(\.id), configuration.presets.map(\.id))
        XCTAssertEqual(form.draft.presets.map(\.shortcut), configuration.presets.map(\.shortcut))
        XCTAssertEqual(form.draft.presets[1], custom)
        XCTAssertEqual(form.draft.presets.last?.name, "保留名称")
        XCTAssertEqual(form.draft.presets.last?.prompt, Preset.defaults(for: .english)[0].prompt)
        let explanation = form.draft.presets.first { $0.id == explanationID }
        XCTAssertEqual(explanation?.prompt, "保留指令")
        XCTAssertEqual(explanation?.name, "💡 Explain")
        XCTAssertTrue(form.changeLanguage(to: .simplifiedChinese))
        XCTAssertEqual(form.draft.presets, configuration.presets)
    }

    @MainActor func testFailedSwitchRollsBackAndPendingKeyResumesAfterRetry() async throws {
        let sink = LanguageSink(); let form = sink.editor(saveDelay: .milliseconds(30))
        let keySaved = expectation(description: "The pending key is saved after the language switch retry")
        keySaved.assertForOverFulfill = true
        sink.didSaveKey = { keySaved.fulfill() }
        form.apiKeyInput = "pending-key"
        sink.fail = true
        XCTAssertFalse(form.changeLanguage(to: .english))
        XCTAssertEqual(form.draft, Configuration(language: .simplifiedChinese))
        XCTAssertEqual(sink.configuration, Configuration(language: .simplifiedChinese))
        XCTAssertNotNil(form.error)
        XCTAssertEqual(sink.keyWrites, 0)
        sink.fail = false
        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertEqual(sink.writes, 1)
        XCTAssertEqual(sink.keyWrites, 0)
        await fulfillment(of: [keySaved], timeout: 2)
        XCTAssertEqual(sink.keyWrites, 1)
        XCTAssertEqual(sink.writes, 2)
        XCTAssertEqual(sink.configuration.language, .english)
    }

    @MainActor func testEnglishRecoveryUsesEnglishDefaultsAndAvoidsShortcutCollision() {
        var configuration = Configuration(language: .simplifiedChinese); configuration.language = .english
        configuration.presets = [Preset(name: "Custom", prompt: "Custom", shortcut: Preset.defaults[0].shortcut)]
        let sink = LanguageSink(configuration); let form = sink.editor()
        XCTAssertEqual(form.restoreDefaultPresets().count, Preset.defaults.count)
        XCTAssertEqual(Array(form.draft.presets.suffix(Preset.defaults.count)).map(\.name), Preset.defaults(for: .english).map(\.name))
        XCTAssertEqual(Array(form.draft.presets.suffix(Preset.defaults.count)).map(\.prompt), Preset.defaults(for: .english).map(\.prompt))
        XCTAssertNoThrow(try form.draft.validate())
        XCTAssertTrue(form.restoreDefaultPresets().isEmpty)
    }

    @MainActor func testInvalidDraftRejectsLanguageSwitchWithoutPartialReplacement() {
        let sink = LanguageSink(); let form = sink.editor()
        form.draft.model = ""
        let before = form.draft
        XCTAssertFalse(form.changeLanguage(to: .english))
        XCTAssertEqual(form.draft, before)
        XCTAssertEqual(sink.configuration, Configuration(language: .simplifiedChinese))
        XCTAssertEqual(sink.writes, 0)
    }
}
