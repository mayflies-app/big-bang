import XCTest
@testable import BigBangCore

final class CompactPresetTests: XCTestCase {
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
