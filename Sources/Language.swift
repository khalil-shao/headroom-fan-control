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

    private static func resources(for language: AppLanguage) -> Bundle? {
        #if SERVICE
        let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let roots = [directory.deletingLastPathComponent().appendingPathComponent("Resources"),
                     directory.appendingPathComponent("Headroom.app/Contents/Resources")]
        return roots.compactMap { Bundle(url: $0.appendingPathComponent(language.rawValue + ".lproj")) }.first
        #else
        #if CHECK
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
        #else
        let root = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        #endif
        return Bundle(url: root.appendingPathComponent(language.rawValue + ".lproj"))
        #endif
    }

    private static let chineseBundle = resources(for: .chinese)
    private static let englishBundle = resources(for: .english)

    func text(_ key: String) -> String {
        let language = self == .system ? Self.systemLanguage : self
        let bundle = language == .chinese ? Self.chineseBundle : Self.englishBundle
        return language.text(key, bundle: bundle)
    }

    func text(_ key: String, bundle: Bundle?) -> String {
        let fallback = self == .english ? Self.serviceEnglish[key] ?? key : key
        return bundle?.localizedString(forKey: key, value: fallback, table: nil) ?? fallback
    }

    // The standalone privileged helper has no .lproj directories.
    private static let serviceEnglish = [
        HardwareIssue.unavailable.rawValue: "Apple SMC unavailable",
        HardwareIssue.noFans.rawValue: "No controllable fans detected",
        HardwareIssue.speed.rawValue: "Invalid speed readings or fan limits",
        HardwareIssue.control.rawValue: "Fan control interface unavailable",
        HardwareIssue.cpu.rawValue: "CPU temperature unavailable",
        HardwareIssue.source.rawValue: "Selected sensor unavailable",
        "智能": "Smart", "CPU 最高": "CPU Max", "CPU 平均": "CPU Average",
        "GPU 最高": "GPU Max", "CPU / GPU 最高": "CPU / GPU Max"
    ]
}

func tr(_ key: String, _ arguments: CVarArg...) -> String {
    let format = AppLanguage.current.text(key)
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}
