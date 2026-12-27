import AppKit

enum LaunchMode: String {
    case application
    case demo = "--demo"
    case diagnostic = "--diagnose-live-api"
    case input = "--sticky-input-test"
    case markdown = "--sticky-markdown-test"
    case preview = "--sticky-markdown-preview"
    case settings = "--settings-input-test"
    case streaming = "--sticky-streaming-test"
    case layout = "--preset-layout-test"
    case presets = "--preset-switch-test"
    case preferences = "--preferences-test"
    case noteSelection = "--sticky-selection-test"
    case selection = "--selection-test"
    case integration = "--integration-test"

    var isFixture: Bool { self != .application && self != .demo && self != .diagnostic }

    init?(arguments: [String]) {
        self = .application
        for flag in arguments where flag.hasPrefix("--") {
            if let mode = Self(rawValue: flag) {
                guard self == .application else { return nil }
                self = mode
            } else if flag.hasSuffix("-test") {
                return nil
            }
        }
        // Reject mixed launch modes before loading preferences or opening Keychain.
        if self == .diagnostic {
            guard arguments.count == 3, arguments[1] == "--report", arguments[2].hasPrefix("/") else { return nil }
        }
        if isFixture || self == .diagnostic {
            let paths = arguments.indices.filter { arguments[$0] == "--report" }
            guard paths.count == 1, let flag = paths.first, arguments.indices.contains(flag + 1) else { return nil }
            let path = arguments[flag + 1]
            guard path.hasPrefix("/"), !FileManager.default.fileExists(atPath: path),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil else { return nil }
        } else if arguments.contains("--report") {
            return nil
        }
    }
}

MainActor.assumeIsolated {
    guard let mode = LaunchMode(arguments: Array(CommandLine.arguments.dropFirst())) else {
        fputs("Invalid launch options. Use a single mode and a fresh absolute report path for verification.\n", stderr)
        exit(64)
    }
    let application = NSApplication.shared
    let delegate = AppDelegate(mode: mode)
    application.delegate = delegate
    application.run()
}
