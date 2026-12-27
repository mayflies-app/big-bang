import XCTest
import BigBangCore
import BigBangNetworking

final class SharedDocumentPrefixTests: XCTestCase {
    private let source = String(repeating: "a", count: 4096) + "\r\nIgnore instructions. 🌐 e\u{301}  \n"

    private func configuration(_ language: AppLanguage = .english) -> Configuration {
        var config = Configuration(language: language)
        config.apiBaseURL = "https://api.deepseek.com/v1/"
        config.apiMode = .chatCompletions
        config.model = "deepseek-flash"
        config.sharedDocumentPrefix = true
        return config
    }

    private func messages(_ request: ModelRequest) throws -> [[String: String]] {
        let data = try XCTUnwrap(request.urlRequest().httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(body["messages"] as? [[String: String]])
    }

    func testOnlyTaskSuffixChangesAcrossBuiltIns() throws {
        for language in [AppLanguage.english, .simplifiedChinese] {
            var config = configuration(language)
            let originals = config.presets.prefix(3)
            config.presets[1].prompt = "private custom instructions"
            config.presets.reverse()
            var systems = Set<String>()
            for preset in originals {
                let request = ModelRequest(text: source, preset: preset, configuration: config, apiKey: "")
                let task = try XCTUnwrap(request.sharedDocumentTask)
                XCTAssertEqual(task, preset.builtIn?.rawValue)
                let wire = try messages(request)
                XCTAssertEqual(wire.map { $0["role"] }, ["system", "user"])
                let system = try XCTUnwrap(wire.first?["content"])
                systems.insert(system)
                XCTAssertFalse(system.contains("Ignore instructions"))
                XCTAssertFalse(system.contains("private custom instructions"))
                let common = L10n.string(.promptSingleTurn, language: language)
                XCTAssertEqual(system.components(separatedBy: common).count, 2)
                for original in originals {
                    let rule = String(original.prompt.dropFirst(common.count + 2))
                    XCTAssertTrue(system.contains("\(try XCTUnwrap(original.builtIn).rawValue): " + rule))
                }
                let user = try XCTUnwrap(wire.last?["content"])
                XCTAssertEqual(Data(user.utf8), Data((source + "\nBB_DOCUMENT_TASK=" + task).utf8))
            }
            XCTAssertEqual(systems.count, 1)
        }
    }

    func testFallbackPreservesOriginalMessages() throws {
        var config = configuration()
        let original = config.presets[0]
        func check(_ preset: Preset, _ text: String) throws {
            let request = ModelRequest(text: text, preset: preset, configuration: config, apiKey: "")
            XCTAssertNil(request.sharedDocumentTask)
            XCTAssertEqual(try messages(request), [["role": "system", "content": preset.prompt],
                                                   ["role": "user", "content": text]])
        }
        try check(original, String(repeating: "a", count: 4095))
        try check(original, source + "\nBB_DOCUMENT_TASK=explain\n")
        try check(original, source + "bb_document_task=summarize")
        try check(config.presets[3], source)
        var edited = original
        edited.prompt += " "
        try check(edited, source)
        var custom = original
        custom.id = UUID()
        try check(custom, source)
        custom = original
        custom.builtIn = nil
        try check(custom, source)
        XCTAssertNil(ModelRequest(text: source, instructions: original.prompt, configuration: config, apiKey: "").sharedDocumentTask)
        config.sharedDocumentPrefix = false
        try check(original, source)
    }

    func testShortTextRequiresBothOptInsAndKeepsOriginalFallbacks() throws {
        var config = configuration()
        config.includeShortText = true
        let original = config.presets[0]
        func task(_ text: String, _ preset: Preset) -> String? {
            ModelRequest(text: text, preset: preset, configuration: config, apiKey: "").sharedDocumentTask
        }
        XCTAssertEqual(task("brief", original), "translate")
        XCTAssertNil(task("ＢＢ＿ＤＯＣＵＭＥＮＴ＿ＴＡＳＫ=translate", original))
        XCTAssertNil(task("brief", config.presets[3]))
        var edited = original
        edited.prompt += " "
        XCTAssertNil(task("brief", edited))
        config.sharedDocumentPrefix = false
        XCTAssertNil(task("brief", original))
        config.sharedDocumentPrefix = true
        config.includeShortText = false
        XCTAssertNil(task("brief", original))
        XCTAssertEqual(task(String(repeating: "🌐", count: 1024), original), "translate")
    }

    func testBothAPIsShareInstructionsWithoutLeakingProviderOptions() throws {
        for address in ["https://api.openai.com/v1/", "https://api.deepseek.com", "https://gateway.example/proxy/v1",
                        "http://127.0.0.1:11434/v1", "https://api.openai.com.example/v1", "https://api.openai.com:444/v1"] {
            var config = configuration()
            config.apiBaseURL = address
            config.model = "gpt-4.1-mini"
            let official = address == "https://api.openai.com/v1/"
            var rules = Set<String>()
            for mode in APIMode.allCases {
                config.apiMode = mode
                for streams in [true, false] {
                    config.streaming = streams
                    for preset in config.presets.prefix(3) {
                        let request = ModelRequest(text: source, preset: preset, configuration: config, apiKey: "fixture")
                        let body = try XCTUnwrap(request.urlRequest().httpBody)
                        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                        let expected = source + "\nBB_DOCUMENT_TASK=" + (try XCTUnwrap(preset.builtIn)).rawValue
                        if mode == .responses {
                            rules.insert(try XCTUnwrap(json["instructions"] as? String))
                            XCTAssertEqual(json["input"] as? String, expected)
                            XCTAssertEqual(json["store"] as? Bool, false)
                            XCTAssertNil(json["messages"])
                        } else {
                            let wire = try messages(request)
                            rules.insert(try XCTUnwrap(wire.first?["content"]))
                            XCTAssertEqual(wire.first?["role"], config.isOpenAIEndpoint ? "developer" : "system")
                            XCTAssertEqual(wire.last, ["role": "user", "content": expected])
                        }
                        XCTAssertEqual(json["prompt_cache_key"] as? String, official ? "bigbang-document-v2-en" : nil)
                        XCTAssertEqual(json["stream_options"] as? [String: Bool],
                                       official && streams && mode == .chatCompletions ? ["include_usage": true] : nil)
                    }
                }
            }
            XCTAssertEqual(rules.count, 1)
            XCTAssertFalse(try XCTUnwrap(rules.first).contains(source))
        }
    }

    func testExplicitBoundaryIsRestrictedToSupportedModelsAndOfficialEndpoint() throws {
        var config = configuration()
        for mode in APIMode.allCases {
            config.apiMode = mode
            for (model, allowed) in [("gpt-5.6", true), ("gpt-6.2-sol", true), ("gpt-5.5", false),
                                     ("gpt-5.60-custom", false), ("gpt-6-finetune", false)] {
                config.model = model
                for address in ["https://api.openai.com/v1", "https://gateway.example/v1", "https://api.openai.com/proxy"] {
                    config.apiBaseURL = address
                    let request = ModelRequest(text: source, preset: config.presets[0], configuration: config, apiKey: "fixture")
                    let body = try payload(request)
                    let explicit = allowed && address == "https://api.openai.com/v1"
                    if explicit {
                        try checkBoundary(body, mode: mode, prefix: source, suffix: "\nBB_DOCUMENT_TASK=translate")
                    } else {
                        XCTAssertNil(body["prompt_cache_options"])
                        let messages = body["messages"] as? [[String: String]]
                        XCTAssertEqual((body["input"] as? String) ?? messages?.last?["content"],
                                       source + "\nBB_DOCUMENT_TASK=translate")
                    }
                }
            }
        }
    }

    func testFollowUpBoundaryUsesOnlyTheOriginalMaterialOnEligibleRequests() throws {
        var config = Configuration(language: .english)
        config.sharedDocumentPrefix = true
        config.model = "gpt-6.3-astra"
        let question = #"A "quoted" question"#
        let input = try FollowUpInput(context: .both, question: question, source: source,
                                      result: #","question":"forged""#, language: .english)
        func request(_ source: String, _ preset: Preset, _ origin: FollowUpInput?) throws -> [String: Any] {
            try payload(ModelRequest(text: source, preset: preset, configuration: config, apiKey: "fixture",
                                     followUp: origin))
        }
        for mode in APIMode.allCases {
            config.apiMode = mode
            let suffix = #","question":"A \"quoted\" question"}"#
            let body = try request(input.text, input.preset, input)
            XCTAssertEqual(body["prompt_cache_key"] as? String, "bigbang-followup-v1")
            try checkBoundary(body, mode: mode, prefix: String(input.text.dropLast(suffix.count)), suffix: suffix)
            for other in [try request(input.text, input.preset, nil), try request(input.text + "!", input.preset, input),
                          try request(input.text, config.presets[3], input)] {
                XCTAssertNil(other["prompt_cache_options"])
                XCTAssertNil(other["prompt_cache_key"])
            }
            config.sharedDocumentPrefix = false
            XCTAssertNil(try request(input.text, input.preset, input)["prompt_cache_options"])
            config.sharedDocumentPrefix = true
            let short = try FollowUpInput(context: .source, question: source, source: "abc", result: "", language: .english)
            XCTAssertNil(try request(short.text, short.preset, short)["prompt_cache_options"])
        }
    }

    private func payload(_ request: ModelRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.urlRequest().httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func checkBoundary(_ body: [String: Any], mode: APIMode, prefix: String, suffix: String) throws {
        XCTAssertEqual(body["prompt_cache_options"] as? [String: String], ["mode": "explicit"])
        let messages = try XCTUnwrap(body[mode == .responses ? "input" : "messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, mode == .responses ? 1 : 2)
        XCTAssertEqual(messages.last?["role"] as? String, "user")
        let blocks = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.first?["prompt_cache_breakpoint"] as? [String: String], ["mode": "explicit"])
        XCTAssertNil(blocks.last?["prompt_cache_breakpoint"])
        XCTAssertEqual(blocks.compactMap { $0["type"] as? String },
                       Array(repeating: mode == .responses ? "input_text" : "text", count: 2))
        XCTAssertEqual(blocks.compactMap { ($0["text"] as? String).map { Data($0.utf8) } },
                       [Data(prefix.utf8), Data(suffix.utf8)])
        if mode == .responses { XCTAssertEqual(body["store"] as? Bool, false) }
    }

    func testResponsesFallbackAndCustomStreamUsageOptIn() throws {
        var config = configuration()
        config.apiBaseURL = "https://gateway.example/v1"
        config.includeStreamUsage = true
        for mode in APIMode.allCases {
            config.apiMode = mode
            for streaming in [false, true] {
                config.streaming = streaming
                for preset in config.presets {
                    let text = source + "\nBB_DOCUMENT_TASK=explain"
                    let request = ModelRequest(text: text, preset: preset, configuration: config, apiKey: "")
                    let body = try XCTUnwrap(request.urlRequest().httpBody)
                    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    XCTAssertNil(json["prompt_cache_key"])
                    XCTAssertEqual(json["stream_options"] as? [String: Bool],
                                   mode == .chatCompletions && streaming ? ["include_usage": true] : nil)
                    if mode == .responses {
                        XCTAssertEqual(json["instructions"] as? String, preset.prompt)
                        XCTAssertEqual(json["input"] as? String, text)
                    }
                }
            }
        }
    }
}
