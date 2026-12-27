import XCTest
@testable import BigBangCore

final class CacheConfigurationTests: XCTestCase {
    @MainActor func testLegacyDefaultsAndImmediatePersistence() async throws {
        var saved = try JSONDecoder().decode(Configuration.self, from: Data("{}".utf8))
        XCTAssertEqual(saved.resultCache, .note)
        XCTAssertFalse(saved.sharedDocumentPrefix)
        XCTAssertFalse(saved.includeShortText)
        XCTAssertFalse(saved.includeStreamUsage)
        let editor = SettingsEditor(configuration: saved, save: { saved = $0; XCTAssertTrue($1.isEmpty) }, deleteKey: {})
        editor.draft.resultCache = .shared
        XCTAssertEqual(saved.resultCache, .shared)
        editor.draft.sharedDocumentPrefix = true
        XCTAssertTrue(saved.sharedDocumentPrefix)
        editor.draft.includeShortText = true
        XCTAssertTrue(saved.includeShortText)
        editor.draft.includeStreamUsage = true
        XCTAssertTrue(saved.includeStreamUsage)
        XCTAssertEqual(try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(saved)), saved)
    }
}
