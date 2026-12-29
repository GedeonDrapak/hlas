import HlasCore
import SwiftUI

enum InterfaceLanguage {
    static let key = "interfaceLanguage"
    static let system = "system"
    static let supported = Array(Set(Bundle.main.localizations.filter { $0 != "Base" } + ["en"])).sorted()

    /// Checked by a person. Machine translations are offered, never chosen for the user.
    static let reviewed: Set = ["cs", "en"]

    static func resolve(_ selection: String, preferred: [String], available: [String]) -> String {
        if available.contains(selection) { return selection }
        return Bundle.preferredLocalizations(from: available.filter(reviewed.contains), forPreferences: preferred + ["en"]).first ?? "en"
    }

    static let systemCode = resolve(system, preferred: Locale.preferredLanguages, available: supported)
    static var code: String {
        if let choice = UserDefaults.standard.string(forKey: key), supported.contains(choice) { return choice }
        return systemCode
    }

    static func name(_ code: String) -> String {
        let locale = Locale(identifier: code)
        let title = locale.localizedString(forIdentifier: code)?.capitalized(with: locale) ?? code
        return reviewed.contains(code) ? title : title + " · Beta"
    }

    static let bundles: [String: Bundle] = Dictionary(uniqueKeysWithValues: supported.compactMap { code in
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj"), let bundle = Bundle(path: path) else { return nil }
        return (code, bundle)
    })
}

/// Dynamic UI labels only. Never pass dictation, vocabulary or filenames.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let code = InterfaceLanguage.code
    let value = InterfaceLanguage.bundles[code]?.localizedString(forKey: key, value: key, table: nil) ?? key
    return arguments.isEmpty ? value : String(format: value, locale: Locale(identifier: code), arguments: arguments)
}

extension TranslationRules {
    /// The language in the language of the interface, as a list item.
    static func shown(_ code: String) -> String {
        let locale = Locale(identifier: InterfaceLanguage.code)
        let name = name(code, in: locale)
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}

private struct InterfaceLocale: ViewModifier {
    @AppStorage(InterfaceLanguage.key) private var selection = InterfaceLanguage.system
    func body(content: Content) -> some View {
        let code = InterfaceLanguage.resolve(selection, preferred: Locale.preferredLanguages, available: InterfaceLanguage.supported)
        content.environment(\.locale, Locale(identifier: code))
    }
}

extension View {
    func interfaceLocale() -> some View { modifier(InterfaceLocale()) }
}
