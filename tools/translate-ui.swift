// Developer tool for macOS 26+. Runs only against installed Apple language
// models. No access to recordings, credentials or application preferences.
// From the repository root: swift tools/translate-ui.swift de fr
import Foundation
import Translation

typealias Object = [String: Any]
let url = URL(fileURLWithPath: "Resources/Localization/Localizable.xcstrings")
var catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! Object
var strings = catalog["strings"] as! [String: Object]
let service = LanguageAvailability()
let source = Locale.Language(identifier: "en")
let args = Array(CommandLine.arguments.dropFirst())
var targets = args
if args == ["--all"] {
    let languages = await service.supportedLanguages
    targets = Set(languages.compactMap { $0.languageCode?.identifier }).subtracting(["en", "cs"]).sorted()
}
guard !targets.isEmpty else { print("Pass target language codes, e.g. de fr"); exit(2) }

func tokens(_ text: String) -> [String] {
    text.matches(of: #/%(?:lld|@|%)|\d+|Hlas|Groq|OpenAI|Gemini|Whisper|MCP|Claude Code|Codex|Antigravity|Apple|Android|hlas_status|hlas\.dev|\*\*/#).map { String($0.output) }
}

func checked(_ value: String, key: String) -> Bool {
    !value.isEmpty && !value.contains(where: { $0 == "\u{2013}" || $0 == "\u{2014}" })
        && tokens(value) == tokens(key) && value.filter({ $0 == "%" }).count == key.filter({ $0 == "%" }).count
        && value.count < 150 + 3 * key.count
}

for code in targets {
    let target = Locale.Language(identifier: code)
    guard code != "en", code != "cs", await service.status(from: source, to: target) == .installed else {
        print("Unavailable: \(code)")
        continue
    }
    let keys = strings.keys.sorted().filter { key in
        let localized = strings[key]?["localizations"] as? Object
        return localized?[code] == nil && key.contains(where: \.isLetter)
    }
    guard !keys.isEmpty else { continue }
    let session = TranslationSession(installedSource: source, target: target)
    var added = 0
    for start in stride(from: 0, to: keys.count, by: 48) {
        let batch = keys[start..<min(start + 48, keys.count)].map {
            TranslationSession.Request(sourceText: $0, clientIdentifier: $0)
        }
        do {
            for response in try await session.translations(from: batch) {
                guard let key = response.clientIdentifier, var entry = strings[key] else { continue }
                let value = response.targetText
                guard checked(value, key: key) else { continue }
                var localized = entry["localizations"] as? Object ?? [:]
                localized[code] = ["stringUnit": ["state": "needs_review", "value": value]]
                entry["localizations"] = localized
                strings[key] = entry
                added += 1
            }
        } catch { print("Skipped batch for \(code): \(error.localizedDescription)") }
    }
    print("\(code) \(added)/\(keys.count)")
    if added > 0 {
        catalog["strings"] = strings
        let data = try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data([10])).write(to: url, options: .atomic)
    }
}
