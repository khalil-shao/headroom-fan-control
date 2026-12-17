import Foundation

enum AppLanguage: String, CaseIterable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    var label: String {
        switch self {
        case .system: return tr("跟随系统")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }

    static let key = "interfaceLanguage"
    #if CHECK
    static var current: AppLanguage = .chinese
    #else
    static var current = AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    #endif

    private static let systemLanguage: AppLanguage = {
        let preferred = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
        return preferred.hasPrefix("zh") ? .chinese : .english
    }()

    private static func resources(for language: AppLanguage) -> Bundle {
        #if SERVICE
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("Headroom.app/Contents/Resources")
        #elseif CHECK
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
        #else
        let root = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        #endif
        return Bundle(url: root.appendingPathComponent(language.rawValue + ".lproj")) ?? .main
    }

    private static let chineseBundle = resources(for: .chinese)
    private static let englishBundle = resources(for: .english)

    func text(_ key: String) -> String {
        let language = self == .system ? Self.systemLanguage : self
        let bundle = language == .chinese ? Self.chineseBundle : Self.englishBundle
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

func tr(_ key: String, _ arguments: CVarArg...) -> String {
    let format = AppLanguage.current.text(key)
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}
