import Foundation

enum InterfaceLanguage: String, CaseIterable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    static let defaultsKey = "interfaceLanguage"

    var title: String {
        switch self {
        case .system: L10n.text("Follow System")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }
}

enum L10n {
    private static let stringsBundle: Bundle = {
        let key = UserDefaults.standard.string(forKey: InterfaceLanguage.defaultsKey)
        let language = key.flatMap(InterfaceLanguage.init(rawValue:)) ?? .system
        guard language != .system,
              let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
              let localized = Bundle(url: url) else { return .main }
        return localized
    }()

    static func text(_ key: String) -> String {
        stringsBundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), arguments: arguments)
    }
}
