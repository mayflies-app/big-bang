import XCTest
import Combine
@testable import BigBangCore

@MainActor private final class SettingsSink {
    var configuration = Configuration(language: .simplifiedChinese)
    var key = "existing-key"
    var writes = 0
    var keyWrites = 0
    var didSave: ((String) -> Void)?
    var fail = false
    func save(_ configuration: Configuration, _ key: String) throws {
        if fail { throw AppError.literal("保存失败") }
        try configuration.validate()
        self.configuration = configuration; writes += 1
        if !key.isEmpty { self.key = key; keyWrites += 1 }
        didSave?(key)
    }
    func editor() -> SettingsEditor {
        SettingsEditor(configuration: configuration, hasKey: true, saveDelay: .milliseconds(30),
                       save: save, deleteKey: { self.key = "" })
    }
}

final class SettingsEditorTests: XCTestCase {
    @MainActor func testConnectionTestCommitsLatestSettingsBeforeReadingCredential() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        form.draft.apiBaseURL = " https://gateway.example/v1/// "
        form.draft.model = " new-global "
        form.apiKeyInput = " replacement\n"
        let prepared = try XCTUnwrap(form.prepareConnectionTest {
            XCTAssertEqual(sink.configuration.apiBaseURL, "https://gateway.example/v1")
            XCTAssertEqual(sink.configuration.model, "new-global")
            XCTAssertEqual(sink.keyWrites, 1)
            return sink.key
        })
        XCTAssertEqual(prepared.configuration, sink.configuration)
        XCTAssertEqual(prepared.apiKey, "replacement")
        XCTAssertFalse(form.hasUnsavedChanges)
        XCTAssertThrowsError(try form.prepareConnectionTest { "older" }) {
            XCTAssertEqual($0 as? AppError, AppError(.serviceKeyChanged))
        }
        form.apiKeyInput = ""
        form.apiKeyInput = "replacement"
        _ = try form.prepareConnectionTest { sink.key }
        XCTAssertEqual(sink.keyWrites, 2)
        form.deleteCredential()
        let anonymous = try XCTUnwrap(form.prepareConnectionTest { sink.key })
        XCTAssertEqual(anonymous.apiKey, "")
    }

    @MainActor func testConnectionTestRejectsInvalidDraftOrFailedSaveBeforeCredentialRead() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        func unexpectedRead() -> String { XCTFail("Must not read a prior credential"); return sink.key }
        for invalid in ["    ", "two tokens", "first\r\nsecond", "a\u{0}b"] {
            form.apiKeyInput = invalid
            XCTAssertNil(try form.prepareConnectionTest(readKey: unexpectedRead))
            XCTAssertEqual(form.failure, AppError(.validationAPIKey))
            XCTAssertTrue(form.hasUnsavedChanges)
        }
        form.apiKeyInput = "replacement"
        form.draft.model = ""
        XCTAssertNil(try form.prepareConnectionTest(readKey: unexpectedRead))
        XCTAssertEqual(form.failure, AppError(.validationModelRequired))
        form.draft.model = "new-global"
        sink.fail = true
        XCTAssertNil(try form.prepareConnectionTest(readKey: unexpectedRead))
        XCTAssertTrue(form.hasUnsavedChanges)
        XCTAssertEqual(sink.writes, 0)
        XCTAssertEqual(sink.key, "existing-key")
    }

    @MainActor func testPresetTransactionsKeepNewEndpointWithPendingCredentialUntilSuccessfulRetry() throws {
        let originalLanguage = L10n.currentLanguage
        defer { L10n.currentLanguage = originalLanguage }
        let sink = SettingsSink()
        let form = sink.editor()
        let originalURL = sink.configuration.apiBaseURL
        let newURL = "https://gateway.example/v1"
        form.draft.apiBaseURL = newURL
        form.apiKeyInput = "replacement"
        let added = try XCTUnwrap(form.addPreset())
        XCTAssertTrue(sink.configuration.presets.contains { $0.id == added })
        XCTAssertEqual(sink.configuration.apiBaseURL, originalURL)
        XCTAssertEqual(sink.keyWrites, 0)

        form.apiKeyInput = "two tokens"
        form.flush()
        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertEqual(sink.configuration.language, .english)
        XCTAssertEqual(sink.configuration.apiBaseURL, originalURL)
        XCTAssertEqual(form.failure, AppError(.validationAPIKey))
        sink.fail = true
        XCTAssertFalse(form.deletePreset(id: added))
        XCTAssertEqual(form.failure, AppError.literal("保存失败"))
        sink.fail = false
        XCTAssertTrue(form.movePreset(id: added, by: -1))
        XCTAssertEqual(form.failure, AppError(.validationAPIKey))

        form.apiKeyInput = "replacement"
        sink.fail = true
        form.flush()
        sink.fail = false
        XCTAssertTrue(form.deletePreset(id: added))
        XCTAssertEqual(form.failure, AppError.literal("保存失败"))
        XCTAssertEqual(sink.configuration.apiBaseURL, originalURL)
        XCTAssertEqual(sink.key, "existing-key")
        XCTAssertEqual(form.draft.apiBaseURL, newURL)
        XCTAssertEqual(form.apiKeyInput, "replacement")

        form.flush()
        XCTAssertNil(form.failure)
        XCTAssertEqual(sink.configuration, form.draft)
        XCTAssertEqual(sink.key, "replacement")
        XCTAssertEqual(sink.keyWrites, 1)
    }

    @MainActor func testModelOverrideFollowsPresetAcrossReorderAndUndoAndClearsToGlobal() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        let id = form.draft.presets[0].id
        form.draft.presets[0].modelOverride = "  other-model  "
        XCTAssertTrue(form.movePreset(id: id, by: 1))
        XCTAssertTrue(form.deletePreset(id: id))
        XCTAssertEqual(form.undoDeletePreset(), id)
        let reopened = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(sink.configuration))
        XCTAssertEqual(reopened.presets[1].id, id)
        XCTAssertEqual(reopened.presets[1].modelOverride, "other-model")
        XCTAssertEqual(reopened.presets[0].modelOverride, "")
        form.draft.presets[1].modelOverride = "  "
        form.flush()
        XCTAssertEqual(sink.configuration.presets[1].modelOverride, "")
        XCTAssertEqual(sink.configuration.presets[1].effectiveModel(in: reopened), reopened.model)
        XCTAssertFalse(form.hasUnsavedChanges)
    }

    @MainActor func testTypingSavesLatestValueOnceWithoutSaveButton() async {
        let sink = SettingsSink()
        let form = sink.editor()
        let saved = expectation(description: "The latest typed settings are saved")
        saved.assertForOverFulfill = true
        sink.didSave = { _ in saved.fulfill() }
        form.draft.model = "first"
        form.draft.model = "second"
        form.draft.presets[0].prompt = "最新提示词"
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(sink.writes, 1)
        XCTAssertEqual(sink.configuration.model, "second")
        XCTAssertEqual(sink.configuration.presets[0].prompt, "最新提示词")
        XCTAssertEqual(sink.keyWrites, 0)
    }
    @MainActor func testSwitchAndRecordedShortcutApplyImmediately() {
        let sink = SettingsSink()
        let form = sink.editor()
        form.draft.copyFallback = false
        XCTAssertFalse(sink.configuration.copyFallback)
        form.draft.apiMode = .chatCompletions
        XCTAssertEqual(sink.configuration.apiMode, .chatCompletions)
        form.draft.streaming = false
        XCTAssertFalse(sink.configuration.streaming)
        form.draft.reasoningEffort = .medium
        XCTAssertEqual(sink.configuration.reasoningEffort, .medium)
        form.draft.thinking = .enabled
        XCTAssertEqual(sink.configuration.thinking, .enabled)
        form.draft.presets[0].shortcut = .init(keyCode: 22, modifiers: 6144, label: "⌃⌥6")
        XCTAssertEqual(sink.configuration.presets[0].shortcut.keyCode, 22)
    }
    @MainActor func testPresetReasoningPersistsByIdentityAndCanBeTemporarilyDisabled() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        let previousLanguage = L10n.currentLanguage
        defer { L10n.currentLanguage = previousLanguage }
        let id = form.draft.presets[0].id
        XCTAssertTrue(form.draft.presets.allSatisfy { !$0.customReasoning })
        form.draft.presets[0].customReasoning = true
        XCTAssertTrue(sink.configuration.presets[0].customReasoning)
        form.draft.presets[0].reasoning.effort = .high
        XCTAssertEqual(sink.configuration.presets[0].reasoning.effort, .high)
        form.draft.presets[0].reasoning.thinking = .enabled
        XCTAssertEqual(sink.configuration.presets[0].reasoning.thinking, .enabled)
        form.draft.presets[0].customReasoning = false
        XCTAssertFalse(sink.configuration.presets[0].customReasoning)
        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertTrue(form.movePreset(id: id, by: 1))
        XCTAssertTrue(form.deletePreset(id: id))
        XCTAssertEqual(form.undoDeletePreset(), id)
        form.draft.presets[1].customReasoning = true
        let saved = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(sink.configuration))
        XCTAssertEqual(saved.presets[1].reasoning.effort, .high)
        XCTAssertEqual(saved.presets[1].reasoning.thinking, .enabled)
        XCTAssertEqual(saved.presets.filter(\.customReasoning).map(\.id), [id])
        XCTAssertEqual(saved.reasoningEffort, .automatic)
        XCTAssertFalse(saved.presets[1].directInput)
        XCTAssertNotNil(form.addPreset())
        XCTAssertEqual(sink.configuration.presets.last?.customReasoning, false)
    }

    @MainActor func testDirectInputSwitchSavesImmediatelyAndPreservesOverrides() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        let previousLanguage = L10n.currentLanguage
        defer { L10n.currentLanguage = previousLanguage }
        let assistantIndex = try XCTUnwrap(form.draft.presets.firstIndex { $0.builtIn == .assistant })
        let translationID = form.draft.presets[0].id
        XCTAssertTrue(form.draft.presets[assistantIndex].directInput)
        form.draft.presets[0].directInput = true
        form.draft.presets[assistantIndex].directInput = false
        XCTAssertEqual(sink.writes, 2)
        XCTAssertEqual(sink.configuration.presets.filter(\.directInput).map(\.id), [translationID])

        XCTAssertTrue(form.changeLanguage(to: .english))
        XCTAssertTrue(form.movePreset(id: translationID, by: 1))
        let reopened = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(sink.configuration))
        XCTAssertEqual(reopened.presets[1].id, translationID)
        XCTAssertEqual(reopened.presets.filter(\.directInput).map(\.id), [translationID])
        XCTAssertEqual(reopened.presets.first { $0.builtIn == .assistant }?.directInput, false)
    }
    @MainActor func testInvalidEditPreservesSavedSettingsAndRecovers() async {
        let sink = SettingsSink()
        let form = sink.editor()
        let rejected = expectation(description: "An invalid endpoint reports a validation error")
        rejected.assertForOverFulfill = true
        let errorObservation = form.$failure.dropFirst().compactMap { $0 }.sink { _ in rejected.fulfill() }
        defer { errorObservation.cancel() }
        form.draft.apiBaseURL = "https://"
        await fulfillment(of: [rejected], timeout: 2)
        XCTAssertEqual(sink.configuration.apiBaseURL, "https://api.openai.com/v1")
        XCTAssertNotNil(form.error)
        XCTAssertEqual(sink.writes, 0)
        XCTAssertEqual(sink.keyWrites, 0)
        let recovered = expectation(description: "The corrected endpoint is saved")
        recovered.assertForOverFulfill = true
        sink.didSave = { _ in recovered.fulfill() }
        form.draft.apiBaseURL = "https://example.com/proxy/v1/"
        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertEqual(sink.configuration.apiBaseURL, "https://example.com/proxy/v1")
        XCTAssertEqual(sink.writes, 1)
        XCTAssertEqual(sink.keyWrites, 0)
        XCTAssertNil(form.error)
    }
    @MainActor func testCloseFlushesOnceAndClearsSavedKeyTextWithoutLosingChangeDetection() throws {
        let sink = SettingsSink()
        let form = sink.editor()
        form.draft.model = "custom-model"
        form.apiKeyInput = " new-key\n"
        form.finishEditing()
        XCTAssertEqual(sink.configuration.model, "custom-model")
        XCTAssertEqual(sink.key, "new-key")
        XCTAssertTrue(form.apiKeyInput.isEmpty)
        XCTAssertTrue(form.hasKey)
        XCTAssertFalse(form.hasUnsavedChanges)
        form.draft.copyFallback = false
        XCTAssertEqual(sink.keyWrites, 1)
        form.finishEditing()
        XCTAssertEqual(sink.writes, 2)
        XCTAssertThrowsError(try form.prepareConnectionTest { "unexpected-key" }) {
            XCTAssertEqual($0 as? AppError, AppError(.serviceKeyChanged))
        }
        sink.key = ""
        form.hasKey = false
        form.flush()
        XCTAssertEqual(sink.keyWrites, 1)
        XCTAssertTrue(try XCTUnwrap(form.prepareConnectionTest { sink.key }).apiKey.isEmpty)
        form.apiKeyInput = "new-key"
        let verified = try XCTUnwrap(form.prepareConnectionTest { sink.key })
        XCTAssertEqual(sink.keyWrites, 2)
        XCTAssertEqual(verified.apiKey, "new-key")
    }
    @MainActor func testClosePreservesFailedReplacementForRetry() {
        let sink = SettingsSink()
        let form = sink.editor()
        sink.fail = true
        form.apiKeyInput = " replacement "
        form.finishEditing()
        XCTAssertNotNil(form.failure)
        XCTAssertTrue(form.hasUnsavedChanges)
        XCTAssertEqual(form.apiKeyInput, " replacement ")
        XCTAssertEqual(sink.key, "existing-key")
        sink.fail = false
        form.finishEditing()
        XCTAssertNil(form.failure)
        XCTAssertEqual(sink.key, "replacement")
        XCTAssertTrue(form.apiKeyInput.isEmpty)
        XCTAssertEqual(sink.keyWrites, 1)
    }
    @MainActor func testDeleteFailureKeepsCredentialAndPendingReplacement() {
        let sink = SettingsSink()
        let failure = AppError(.errorKeychain, "-1")
        let form = SettingsEditor(configuration: sink.configuration, hasKey: true,
                                  save: sink.save, deleteKey: { throw failure })
        form.apiKeyInput = "replacement"
        form.deleteCredential()
        XCTAssertEqual(form.failure, failure)
        XCTAssertTrue(form.hasKey)
        XCTAssertEqual(form.apiKeyInput, "replacement")
        XCTAssertEqual(sink.key, "existing-key")
        XCTAssertEqual(sink.keyWrites, 0)
    }
    @MainActor func testDeleteKeyDoesNotRestoreItFromPendingTyping() async {
        let sink = SettingsSink()
        let form = sink.editor()
        let keySaved = expectation(description: "Deleting the credential prevents pending key writes")
        keySaved.isInverted = true
        sink.didSave = { key in if !key.isEmpty { keySaved.fulfill() } }
        form.apiKeyInput = "pending-key"
        form.deleteCredential()
        // This is an absence check, not a deadline for successful autosave completion.
        await fulfillment(of: [keySaved], timeout: 0.09)
        form.flush()
        form.draft.apiMode = .chatCompletions
        XCTAssertEqual(sink.key, "")
        XCTAssertEqual(sink.keyWrites, 0)
        XCTAssertFalse(form.hasKey)
        XCTAssertTrue(form.apiKeyInput.isEmpty)
        XCTAssertEqual(sink.writes, 1)
    }
    @MainActor func testFailedSaveCanBeRetriedAndReopenedStateMatchesSavedValue() {
        let sink = SettingsSink()
        let form = sink.editor()
        sink.fail = true
        form.draft.model = "new-model"; form.flush()
        XCTAssertNotNil(form.error)
        XCTAssertEqual(sink.configuration.model, "gpt-4.1-mini")
        sink.fail = false; form.flush()
        XCTAssertNil(form.error)
        XCTAssertEqual(sink.editor().draft.model, "new-model")
    }
}
