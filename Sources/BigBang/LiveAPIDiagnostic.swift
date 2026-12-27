import AppKit
import BigBangCore
import BigBangNetworking
import Security

/// Explicit, signed Release-only diagnostic. Never persists credentials, response text, or provider errors.
@MainActor enum LiveAPIDiagnostic {
    private static let text = "API connectivity check."
    private static let instructions = "Reply with exactly BIG_BANG_API_PROBE."
    private static let expected = "BIG_BANG_API_PROBE"

    static func run(configuration: Configuration?) async {
        defer { NSApp.terminate(nil) }
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--report"), arguments.count > index + 1,
              NSString(string: arguments[index + 1]).isAbsolutePath else { return }
        let reportURL = URL(fileURLWithPath: arguments[index + 1])
        var report: [String: Any] = ["schemaVersion": 2]
        do {
            guard signedRelease() else { throw DiagnosticFailure.unsignedOrDebug }
            report["developerIDRelease"] = true
            guard let configuration else { throw DiagnosticFailure.unreadableConfiguration }
            try configuration.validate()
            let key = try Keychain.read()
            guard !key.isEmpty else { throw DiagnosticFailure.missingKey }
            for mode in APIMode.allCases {
                var selected = configuration; selected.apiMode = mode
                report[mode.rawValue] = await Probe().run(configuration: selected, key: key)
            }
        } catch let error as DiagnosticFailure {
            report["failure"] = error.rawValue
        } catch {
            report["failure"] = "configurationOrKeychainFailure"
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: reportURL, options: .atomic)
        }
    }

    private enum DiagnosticFailure: String, Error { case unsignedOrDebug, unreadableConfiguration, missingKey }
    private static func signedRelease() -> Bool {
        #if DEBUG
        return false
        #else
        var code: SecCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"79X3F8NVAV\" and identifier \"app.mayfiles.BigBang\""
        guard Bundle.main.bundleIdentifier == "app.mayfiles.BigBang",
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        #endif
    }

    @MainActor private final class Probe {
        let service = ModelStream()
        var continuation: CheckedContinuation<[String: Any], Never>?
        var timeout: Task<Void, Never>?
        var start = Date()
        var deltas = 0
        var output = ""

        func run(configuration: Configuration, key: String) async -> [String: Any] {
            start = Date()
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                timeout = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(180)); finish("failed", reason: "timeout") }
                    catch { }
                }
                do {
                    try service.start(.init(text: text, instructions: instructions, configuration: configuration, apiKey: key)) { [self] event in
                        switch event {
                        case .delta(let value): deltas += 1; output += value
                        case .completed: finish("completed")
                        case .failed: finish("failed", reason: "streamFailure")
                        }
                    }
                } catch { finish("failed", reason: "requestRejected") }
            }
        }
        func finish(_ state: String, reason: String = "") {
            guard let continuation else { return }
            self.continuation = nil; timeout?.cancel(); service.cancel()
            continuation.resume(returning: ["state": state, "reason": reason, "deltaCount": deltas,
                "textLength": output.count, "containsExpectedText": output.contains(expected),
                "elapsedSeconds": Date().timeIntervalSince(start)])
            output = ""
        }
    }
}
