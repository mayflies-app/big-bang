import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    public var id: String { rawValue }
    /// Select the first supported language in macOS preference order.
    public static func preferred(in languages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for identifier in languages {
            switch identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").first {
            case "zh": return .simplifiedChinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
    /// Native labels remain recognizable in either application language.
    public var title: String { L10n.string(.appLanguageName, language: self) }
}

/// App-owned UI text resolves from the explicitly selected language's resource table.
public enum L10n {
    private static let lock = NSLock()
    private static var language = AppLanguage.preferred()
    static let resourceBundle = LocalizationResources.bundle(named: "BigBang_BigBangCore.bundle", fallback: { Bundle.module })

    public static var currentLanguage: AppLanguage {
        get { lock.lock(); defer { lock.unlock() }; return language }
        set { lock.lock(); defer { lock.unlock() }; language = newValue }
    }

    // Bundle resources do not change while the app is running. Keep lookups independent
    // of the current language so open notes can switch immediately.
    private static let catalogs = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map {
        ($0, LocalizationResources.catalog(language: $0.rawValue, bundle: resourceBundle))
    })

    public static func string(_ key: Key, language: AppLanguage) -> String {
        catalogs[language]?[key.rawValue] ?? LocalizationResources.string(key.rawValue, language: language.rawValue, bundle: resourceBundle)
    }

    public static func string(_ key: Key) -> String { string(key, language: currentLanguage) }

    public static func format(_ key: Key, _ args: CVarArg..., language: AppLanguage) -> String {
        formatted(key, arguments: args, language: language)
    }

    static func formatted(_ key: Key, arguments: [CVarArg], language: AppLanguage) -> String {
        LocalizationResources.format(key.rawValue, language: language.rawValue, bundle: resourceBundle, arguments: arguments)
    }
}

/// Keep application failures translatable while leaving external messages untouched.
public enum AppError: LocalizedError, Equatable, Sendable {
    case localized(L10n.Key, [String])
    case shortcutRegistration(Shortcut, Int32)
    case literal(String)

    public init(_ key: L10n.Key, _ arguments: String...) { self = .localized(key, arguments) }
    public init(catching error: Error) { self = error as? AppError ?? .literal(error.localizedDescription) }

    public var key: L10n.Key? {
        switch self {
        case let .localized(key, _): key
        case .shortcutRegistration: .errorShortcut
        case .literal: nil
        }
    }

    public func message(language: AppLanguage) -> String {
        switch self {
        case let .localized(key, arguments):
            arguments.isEmpty ? L10n.string(key, language: language) : L10n.formatted(key, arguments: arguments, language: language)
        case let .shortcutRegistration(shortcut, status):
            L10n.format(.errorShortcut, shortcut.displayLabel(language: language), String(status), language: language)
        case let .literal(text): text
        }
    }

    public var errorDescription: String? { message(language: L10n.currentLanguage) }
}
