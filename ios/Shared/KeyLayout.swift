import Foundation

/// Layout only. No suggestions, tracking or document context.
enum KeyLayout {
    enum Page { case letters, numbers, symbols, emoji }
    enum Mark { case acute, caron, ring }
    static let letters = ["qwertzuiop", "asdfghjkl´", "yxcvbnm"]
    static let accents = [
        "a":"áäàâ", "c":"čç", "d":"ď", "e":"ěéèëê", "i":"íïî", "l":"ľĺ", "n":"ňńñ",
        "o":"óöôò", "r":"řŕ", "s":"šśß", "t":"ť", "u":"úůüù", "y":"ý", "z":"žźż",
        "k":"ķ", "´":"ˇ°´", ".":"…", "-":"‐_", "?":"¿", "!":"¡", "€":"$£¥"
    ]

    static func rows(_ page: Page) -> [[String]] {
        let source: [String]
        switch page {
        case .letters: source = letters
        case .numbers: source = ["1234567890", "-/:;()€&@\"", ".,?!'"]
        case .symbols: source = ["[]{}#%^*+=", "_\\|~<>$£¥•", ".,?!'"]
        case .emoji: source = ["😀😂😅🥹😍😎🙂🙃", "👍🙏👏🙌❤️🔥✨💚", "😊🤔😄😬🎉💪"]
        }
        return source.map { $0.map(String.init) }
    }

    static func marked(_ text: String, with mark: Mark?) -> String {
        guard let mark else { return text }
        let combining: String
        switch mark {
        case .acute: combining = "\u{301}"
        case .caron: combining = "\u{30C}"
        case .ring: combining = "\u{30A}"
        }
        let result = (text + combining).precomposedStringWithCanonicalMapping
        return result.unicodeScalars.count == 1 ? result : text
    }

    static func alternatives(_ title: String) -> [String] {
        let values = accents[title.lowercased()] ?? ""
        return values.map { title == title.uppercased() ? $0.uppercased() : String($0) }
    }
}
