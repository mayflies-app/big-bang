import Foundation
import BigBangTestSupport

/// Compare the full role sequence. Reading only the latest question would miss
/// a dropped ancestor, a sibling leak or an earlier answer used as an instruction.
private func matchesFollowUpBranches(_ posts: [RecordedRequest], result: String) -> Bool {
    guard posts.count == 5, let root = posts.first, let original = root.input,
          let prompt = root.instructions, !prompt.isEmpty,
          let fields = try? JSONDecoder().decode([String: String].self, from: Data(original.utf8)),
          fields == ["question": "fixture-question", "result": result] else { return false }
    func question(_ name: String) -> [String: String] {
        ["role": "user", "content": #"{"question":"\#(name)"}"#]
    }
    func answer(_ name: String) -> [String: String] {
        ["role": "assistant", "content": "回答 \(name) 🌍\n流式完成"]
    }
    let first = [["role": "user", "content": original]]
    let parent = first + [answer("fixture-question")]
    let left = parent + [question("fixture-A")]
    let right = parent + [question("fixture-B")]
    let child = left + [answer("fixture-A"), question("fixture-A1")]
    let narrow = [["role": "user", "content": #"{"selection":"回答","question":"fixture-narrow"}"#]]
    for (post, expected) in zip(posts, [first, left, right, child, narrow]) {
        guard post.body["model"] as? String == "test-model", post.instructions == prompt else { return false }
        if post.path.hasSuffix("/chat/completions") {
            let system = ["role": "system", "content": prompt]
            guard post.body["messages"] as? [[String: String]] == [system] + expected else { return false }
        } else {
            guard post.body["store"] as? Bool == false else { return false }
            if expected.count == 1 {
                guard post.body["input"] as? String == expected[0]["content"] else { return false }
            } else if post.body["input"] as? [[String: String]] != expected { return false }
        }
    }
    return true
}

do {
    let selection = CommandLine.arguments.firstIndex(of: "--selection-fixture")
    let manualInput = CommandLine.arguments.contains("--sticky-input-test")
    let presetSwitch = CommandLine.arguments.contains("--preset-switch-test")
    let routes = ["--via-search", "--via-menu"].filter(CommandLine.arguments.contains)
    guard routes.count < 2, !presetSwitch || selection == nil, !manualInput || selection != nil,
          routes.isEmpty || (selection != nil && !manualInput) else {
        throw NSError(domain: "Fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Conflicting fixture arguments."])
    }
    // Only the initial success stream needs a visible partial answer. Cancellations
    // and preset switches have their own timings. Keep standalone fixture pacing.
    let standalone = CommandLine.arguments.contains("--ready-file")
    let fixture = try SSEFixture(needsInteraction: { standalone || $0 == "success" })
    defer { fixture.stop() }
    if let appIndex = CommandLine.arguments.firstIndex(of: "--app"), CommandLine.arguments.count > appIndex + 1,
       let reportIndex = CommandLine.arguments.firstIndex(of: "--report"), CommandLine.arguments.count > reportIndex + 1 {
        let reportPath = CommandLine.arguments[reportIndex + 1]
        let reportURL = URL(fileURLWithPath: reportPath)
        guard !FileManager.default.fileExists(atPath: reportPath) else {
            throw NSError(domain: "Fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Choose a fresh report path."])
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[appIndex + 1])
        var arguments: [String]
        if let selection {
            guard CommandLine.arguments.indices.contains(selection + 1) else {
                throw NSError(domain: "Fixture", code: 2)
            }
            arguments = [manualInput ? "--sticky-input-test" : "--sticky-selection-test",
                         "--fixture-app", CommandLine.arguments[selection + 1]]
        } else {
            arguments = [presetSwitch ? "--preset-switch-test" : "--integration-test"]
        }
        child.arguments = arguments + routes + ["--test-base-url", fixture.baseURL, "--report", reportPath]
        let timer = DispatchSource.makeTimerSource(queue: .global())
        let timeout = 45
        let deadline = DispatchTime.now() + .seconds(timeout)
        timer.schedule(deadline: deadline)
        timer.setEventHandler { if child.isRunning { child.terminate() } }
        try child.run(); timer.resume()
        child.waitUntilExit(); timer.cancel()
        let failure: String?
        if DispatchTime.now() >= deadline {
            failure = "Native fixture timed out after \(timeout) seconds."
        } else if child.terminationReason == .uncaughtSignal {
            failure = "Native fixture terminated by signal \(child.terminationStatus)."
        } else if child.terminationStatus != 0 {
            failure = "Native fixture exited with status \(child.terminationStatus)."
        } else if !FileManager.default.fileExists(atPath: reportPath) {
            failure = "Native fixture exited without writing its report."
        } else {
            failure = nil
        }
        if let failure {
            throw NSError(domain: "Fixture", code: 3, userInfo: [NSLocalizedDescriptionKey: failure])
        }
        guard var report = try JSONSerialization.jsonObject(with: Data(contentsOf: reportURL)) as? [String: Any] else {
            throw NSError(domain: "Fixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid native report"])
        }
        let requests = fixture.recordedRequests
        let modes = [("responses", "/responses"), ("chatCompletions", "/chat/completions")]
        if manualInput {
            guard var checks = report["checks"] as? [String: Any], !checks.isEmpty else {
                throw NSError(domain: "Fixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing manual input checks"])
            }
            // The first request is stopped by editing, followed by submit, retry,
            // edit during streaming and a keyboard submission with a new prompt.
            // Assert wire bytes independently of the app's cleanup implementation.
            let cleaned = "手动输入🙂\n\n loopback text"
            let expected = ["preset-switch-input", cleaned, cleaned, "cancel", "preset-switch-input"]
            var recorded = ["manualInput.expectedHTTPCount": requests.count == modes.count * expected.count]
            for (name, route) in modes {
                let posts = requests.filter { $0.path.hasSuffix(route) }
                recorded[name + ".manualHTTPInputs"] = posts.elementsEqual(expected) { request, input in
                    request.input?.utf8.elementsEqual(input.utf8) == true
                }
                let instructions = posts.compactMap(\.instructions)
                recorded[name + ".manualHTTPInstructions"] = instructions.count == expected.count &&
                    instructions.first == "fixture-preset-A" && instructions.last == "fixture-preset-B" &&
                    !instructions[1].isEmpty && instructions[1] == instructions[2] && instructions[2] == instructions[3]
            }
            for (name, value) in recorded { checks[name] = value }
            report["checks"] = checks
            report["passed"] = report["passed"] as? Bool == true && recorded.values.allSatisfy { $0 }
        } else if selection != nil {
            let valid = requests.count == 1 && requests[0].path.hasSuffix("/responses") &&
                requests[0].body["input"] as? String == "外部原始选区" &&
                requests[0].body["instructions"] as? String == "fixture-selection" &&
                requests[0].body["model"] as? String == "test-model"
            report["singleHTTPPostingMatchesSelectionAndPreset"] = valid
            report["passed"] = report["passed"] as? Bool == true && valid
        } else if !presetSwitch {
            let probes = requests.filter { $0.body["input"] as? String == "Ping" }
            let fixedProbe = probes.count == 1 && probes[0].path.hasSuffix("/responses") &&
                probes[0].body["instructions"] as? String == "Reply only with OK." &&
                probes[0].body["model"] as? String == "test-model"
            report["connection.oneFixedRequest"] = fixedProbe
            report["passed"] = report["passed"] as? Bool == true && fixedProbe
            for (name, route) in modes {
                let modeRequests = requests.filter { $0.path.hasSuffix(route) }
                let inputs = modeRequests.map(\.input)
                let valid = inputs.filter { $0 == "success" }.count == 2 && !inputs.contains("fixture")
                report[name + ".oneAutomaticRequestAndOneExplicitRetry"] = valid
                let result = "你好 🌍\n流式完成"
                // Every other POST must be part of a branch, including malformed bodies.
                let otherInputs = ["Ping", "success", "unauthorized", "cancel", "truncated", result]
                let questions = modeRequests.filter { !otherInputs.contains($0.input ?? "") }
                let branches = matchesFollowUpBranches(questions, result: result)
                let processed = modeRequests.filter { $0.body["model"] as? String == "fixture-override" }
                let exact = inputs.filter { $0 == result }.count == 1 && processed.count == 1 && processed.first?.input == result
                report[name + ".followUpHTTPBranches"] = branches
                report[name + ".exactChildRequests"] = exact
                report["passed"] = report["passed"] as? Bool == true && valid && branches && exact
            }
        } else {
            // Switching back to B after cancelling C reuses B. Explicit retries still reach the server.
            let switches = ["fixture-preset-A", "fixture-preset-B", "fixture-preset-B", "fixture-preset-C", "fixture-preset-C", "fixture-preset-C", "fixture-preset-A", "fixture-preset-A"]
            // The two simultaneous notes share A. Only the initial generation and explicit retry reach HTTP.
            let expected = switches + ["fixture-preset-A", "fixture-preset-A"]
            var requestChecks: [String: Bool] = [:]
            for (name, route) in modes {
                let modeRequests = requests.filter { $0.path.hasSuffix(route) }
                let input = modeRequests.map(\.input)
                let instructions = modeRequests.map(\.instructions)
                requestChecks[name + ".httpRequestsKeepOriginalInput"] = input.count == expected.count && input.allSatisfy { $0 == "preset-switch-input" }
                requestChecks[name + ".httpInstructionsMatchActions"] = instructions == expected.map(Optional.some)
                let models = modeRequests.map { $0.body["model"] as? String }
                let expectedModels = Array(repeating: "test-model", count: switches.count) + ["shared-cache-test-model", "shared-cache-test-model"]
                requestChecks[name + ".shared.httpSequence"] = models == expectedModels.map(Optional.some)
                report[name + ".shared.recordedHTTPRequestCount"] = models.filter { $0 == "shared-cache-test-model" }.count
                report[name + ".recordedHTTPInstructions"] = instructions.map { $0 ?? "<missing>" }
                report[name + ".recordedHTTPRequestCount"] = modeRequests.count
            }
            for (name, passed) in requestChecks { report[name] = passed }
            report["passed"] = report["passed"] as? Bool == true && requestChecks.values.allSatisfy { $0 }
        }
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: reportURL, options: .atomic)
        guard report["passed"] as? Bool == true else {
            throw NSError(domain: "Fixture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Native integration failed; inspect report"])
        }
        print("Verified \(reportPath)")
    } else if let index = CommandLine.arguments.firstIndex(of: "--ready-file"), CommandLine.arguments.count > index + 1 {
        try fixture.baseURL.write(toFile: CommandLine.arguments[index + 1], atomically: true, encoding: .utf8)
        RunLoop.current.run()
    } else {
        throw NSError(domain: "Fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "--app/--report or --ready-file required"])
    }
} catch {
    fputs("Fixture: \(error.localizedDescription)\n", stderr)
    exit(1)
}
