import XCTest
import BigBangCore
import BigBangTestSupport
@testable import BigBangNetworking

final class RuntimeLocalizationTests: XCTestCase {
    func testLiteralFailuresAreNeverInterpretedAsResourceKeysOrTranslations() {
        for literal in ["api.keyInvalid", "API 密钥无效。请在「设置 → 模型服务」中核对密钥。",
                        "The API request failed (HTTP 503). Check the service status."] {
            let error = AppError.literal(literal)
            for language in AppLanguage.allCases {
                XCTAssertEqual(error.message(language: language), literal)
            }
        }
    }

    @MainActor func testStreamFailuresFollowDisplayLanguageAfterDelivery() async throws {
        let fixture = try SSEFixture(paceForInteraction: false)
        defer { fixture.stop() }
        for mode in APIMode.allCases {
            for language in AppLanguage.allCases {
                let failure = try await collectFailure("plain401", mode: mode, language: language, fixture: fixture)
                XCTAssertEqual(failure, AppError(.apiKeyInvalid))
                XCTAssertEqual(failure.message(language: .english), "Invalid API key. Check it in Settings → Model Service.")
                XCTAssertEqual(failure.message(language: .simplifiedChinese), "API 密钥无效。请在「设置 → 模型服务」中核对密钥。")

                let unavailable = try await collectFailure("transport-error-large-503", mode: mode, language: language, fixture: fixture)
                XCTAssertEqual(unavailable.message(language: .english), "The API request failed (HTTP 503). Check the service status.")
                XCTAssertEqual(unavailable.message(language: .simplifiedChinese), "API 请求失败（HTTP 503），请检查服务状态。")
                XCTAssertEqual(unavailable.message(language: .english), "The API request failed (HTTP 503). Check the service status.")

                let incomplete = try await collectFailure("incomplete", mode: mode, language: language, fixture: fixture)
                if mode == .chatCompletions {
                    XCTAssertEqual(incomplete.message(language: .simplifiedChinese), "回答已达到输出上限。请让模型简短回答，或分段处理原文。")
                    XCTAssertEqual(incomplete.message(language: .english), "The answer reached the output limit. Ask for a shorter answer or split the text into sections.")
                } else {
                    XCTAssertEqual(incomplete, AppError(.apiIncomplete))
                }
            }
        }
    }

    @MainActor private func collectFailure(_ scenario: String, mode: APIMode,
                                           language: AppLanguage, fixture: SSEFixture) async throws -> AppError {
        let stream = ModelStream()
        var configuration = Configuration()
        configuration.language = language
        configuration.apiBaseURL = fixture.baseURL
        configuration.apiMode = mode
        configuration.model = "test-model"
        let terminal = expectation(description: "localized terminal event")
        var failure: AppError?
        try stream.start(.init(text: scenario, instructions: "Test", configuration: configuration, apiKey: "local-test-key")) { event in
            switch event {
            case .failed(let error): failure = error; terminal.fulfill()
            case .completed: XCTFail("Expected failure"); terminal.fulfill()
            case .delta: break
            }
        }
        await fulfillment(of: [terminal], timeout: 5)
        stream.cancel()
        return try XCTUnwrap(failure)
    }
}
