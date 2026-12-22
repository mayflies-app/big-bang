import Foundation
import XCTest
import BigBangCore

final class BundleMetadataTests: XCTestCase {
    func testLocalizedAppMetadataAndEnglishFallback() throws {
        // SwiftPM's core module bundle excludes the app's Info.plist and its translations.
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        func read(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: resources.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }

        let info = try read("Info.plist")
        XCTAssertEqual(info["CFBundleDevelopmentRegion"] as? String, "en")
        let languages = try XCTUnwrap(info["CFBundleLocalizations"] as? [String])
        XCTAssertEqual(Set(languages), Set(AppLanguage.allCases.map(\.rawValue)))
        let english = try read("en.lproj/InfoPlist.strings")
        let chinese = try read("zh-Hans.lproj/InfoPlist.strings")
        XCTAssertEqual(Set(english.keys), Set(chinese.keys))
        for key in ["CFBundleName", "CFBundleDisplayName"] {
            XCTAssertEqual(english[key] as? String, "Big Bang")
            XCTAssertEqual(chinese[key] as? String, "大爆炸")
        }
        XCTAssertEqual(info["CFBundleName"] as? String, "BigBang")
        for key in ["CFBundleDisplayName", "NSAccessibilityUsageDescription"] {
            let fallback = try XCTUnwrap(english[key] as? String)
            let translation = try XCTUnwrap(chinese[key] as? String)
            XCTAssertEqual(info[key] as? String, fallback)
            XCTAssertFalse(fallback.isEmpty)
            XCTAssertFalse(translation.isEmpty)
            XCTAssertNotEqual(fallback, translation)
        }
    }
}
