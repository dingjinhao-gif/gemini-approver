import Foundation

// App使用已签名的包内资源。命令行版从可执行文件旁的resources读取，不从工作目录加载。
enum AppLanguage {
    static let directory: URL? = {
        let main = Bundle.main
        let root: URL?
        let preferences: [String]
        #if APP_TESTING || LOCALIZATION_TESTING
        root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("resources")
        preferences = [ProcessInfo.processInfo.environment["GEMINI_TEST_LANGUAGE"] ?? "zh-Hans"]
        #else
        if main.bundleURL.pathExtension == "app" {
            root = main.resourceURL
            preferences = main.preferredLocalizations
        } else {
            root = main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
                .appendingPathComponent("resources")
            preferences = Locale.preferredLanguages
        }
        #endif
        guard let root else { return nil }
        let languages = Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: preferences)
        for language in languages + ["en", "zh-Hans"] {
            let url = root.appendingPathComponent(language + ".lproj")
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("Localizable.strings").path) {
                return url
            }
        }
        return nil
    }()

    static let bundle = directory.flatMap { Bundle(url: $0) }
    static let isEnglish = directory?.lastPathComponent == "en.lproj"
    static let locale = Locale(identifier: isEnglish ? "en" : "zh_Hans")

    static var guideURL: URL? {
        #if APP_TESTING || LOCALIZATION_TESTING
        return URL(fileURLWithPath: isEnglish ? "BRIDGE.en.md" : "BRIDGE.md")
        #else
        return directory?.appendingPathComponent("BRIDGE.md")
        #endif
    }
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = AppLanguage.bundle?.localizedString(forKey: key, value: key, table: "Localizable") ?? key
    let text = arguments.isEmpty ? format : String(format: format, locale: AppLanguage.locale, arguments: arguments)
    #if APP_TESTING
    if ProcessInfo.processInfo.environment["GEMINI_PSEUDO"] == "1" {
        return text + String(repeating: "·", count: max(1, text.count * 3 / 10))
    }
    #endif
    return text
}
