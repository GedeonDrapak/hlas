//! Whisper-supported languages with native names, same list as macOS.

pub const AUTO: (&str, &str) = ("auto", "Auto-detect");

pub const ALL: &[(&str, &str)] = &[
    ("cs", "Čeština"),
    ("sk", "Slovenčina"),
    ("en", "English"),
    ("de", "Deutsch"),
    ("es", "Español"),
    ("fr", "Français"),
    ("it", "Italiano"),
    ("pl", "Polski"),
    ("pt", "Português"),
    ("ru", "Русский"),
    ("uk", "Українська"),
    ("nl", "Nederlands"),
    ("sv", "Svenska"),
    ("no", "Norsk"),
    ("da", "Dansk"),
    ("fi", "Suomi"),
    ("hu", "Magyar"),
    ("ro", "Română"),
    ("bg", "Български"),
    ("hr", "Hrvatski"),
    ("sr", "Srpski"),
    ("sl", "Slovenščina"),
    ("el", "Ελληνικά"),
    ("tr", "Türkçe"),
    ("ar", "العربية"),
    ("he", "עברית"),
    ("hi", "हिन्दी"),
    ("zh", "中文 (Mandarin)"),
    ("yue", "粵語 (Cantonese)"),
    ("ja", "日本語"),
    ("ko", "한국어"),
    ("vi", "Tiếng Việt"),
    ("th", "ไทย"),
    ("id", "Bahasa Indonesia"),
    ("ms", "Bahasa Melayu"),
    ("ca", "Català"),
    ("gl", "Galego"),
    ("eu", "Euskara"),
    ("et", "Eesti"),
    ("lv", "Latviešu"),
    ("lt", "Lietuvių"),
    ("fa", "فارسی"),
    ("ur", "اردو"),
    ("ta", "தமிழ்"),
    ("te", "తెలుగు"),
    ("bn", "বাংলা"),
    ("mr", "मराठी"),
    ("sw", "Kiswahili"),
    ("af", "Afrikaans"),
    ("kk", "Қазақша"),
    ("az", "Azərbaycanca"),
    ("ka", "ქართული"),
    ("hy", "Հայերեն"),
    ("sq", "Shqip"),
    ("mk", "Македонски"),
    ("bs", "Bosanski"),
    ("is", "Íslenska"),
    ("ga", "Gaeilge"),
    ("cy", "Cymraeg"),
    ("mt", "Malti"),
    ("lb", "Lëtzebuergesch"),
    ("be", "Беларуская"),
    ("tl", "Tagalog"),
    ("la", "Latina"),
];

pub fn name(code: &str) -> String {
    if code == AUTO.0 {
        return AUTO.1.to_string();
    }
    ALL.iter()
        .find(|(c, _)| *c == code)
        .map(|(_, n)| n.to_string())
        .unwrap_or_else(|| code.to_uppercase())
}

/// Whisper reports a detected language by its English name ("czech") in a
/// verbose response. Some servers send the code instead.
pub fn code_from_whisper(name: &str) -> Option<&'static str> {
    const NAMES: &[(&str, &str)] = &[
        ("cs", "czech"),
        ("sk", "slovak"),
        ("en", "english"),
        ("de", "german"),
        ("es", "spanish"),
        ("fr", "french"),
        ("it", "italian"),
        ("pl", "polish"),
        ("pt", "portuguese"),
        ("ru", "russian"),
        ("uk", "ukrainian"),
        ("nl", "dutch"),
        ("sv", "swedish"),
        ("no", "norwegian"),
        ("da", "danish"),
        ("fi", "finnish"),
        ("hu", "hungarian"),
        ("ro", "romanian"),
        ("bg", "bulgarian"),
        ("hr", "croatian"),
        ("sr", "serbian"),
        ("sl", "slovenian"),
        ("el", "greek"),
        ("tr", "turkish"),
        ("ar", "arabic"),
        ("he", "hebrew"),
        ("hi", "hindi"),
        ("zh", "chinese"),
        ("yue", "cantonese"),
        ("ja", "japanese"),
        ("ko", "korean"),
        ("vi", "vietnamese"),
        ("th", "thai"),
        ("id", "indonesian"),
        ("ms", "malay"),
        ("ca", "catalan"),
        ("gl", "galician"),
        ("eu", "basque"),
        ("et", "estonian"),
        ("lv", "latvian"),
        ("lt", "lithuanian"),
        ("fa", "persian"),
        ("ur", "urdu"),
        ("ta", "tamil"),
        ("te", "telugu"),
        ("bn", "bengali"),
        ("mr", "marathi"),
        ("sw", "swahili"),
        ("af", "afrikaans"),
        ("kk", "kazakh"),
        ("az", "azerbaijani"),
        ("ka", "georgian"),
        ("hy", "armenian"),
        ("sq", "albanian"),
        ("mk", "macedonian"),
        ("bs", "bosnian"),
        ("is", "icelandic"),
        ("ga", "irish"),
        ("cy", "welsh"),
        ("mt", "maltese"),
        ("lb", "luxembourgish"),
        ("be", "belarusian"),
        ("tl", "tagalog"),
        ("la", "latin"),
    ];
    let name = name.trim().to_lowercase();
    NAMES
        .iter()
        .find(|(code, english)| name == *english || name == *code)
        .map(|(code, _)| *code)
}

/// A transcript in the wrong writing system: Czech heard as Russian comes
/// back in Cyrillic. Works without the provider reporting a language.
pub fn script_mismatch(text: &str, preferred: &[String]) -> bool {
    #[derive(PartialEq, Clone, Copy)]
    enum Script {
        Latin,
        Cyrillic,
        Other,
    }
    let of_code = |code: &str| match code {
        "ru" | "uk" | "bg" | "mk" | "be" | "kk" => Some(Script::Cyrillic),
        // Serbian is written in both.
        "sr" => None,
        "el" | "ar" | "fa" | "ur" | "he" | "hi" | "mr" | "bn" | "ta" | "te" | "zh" | "yue"
        | "ja" | "ko" | "th" | "ka" | "hy" => Some(Script::Other),
        _ => Some(Script::Latin),
    };
    let Some(Some(expected)) =
        preferred
            .iter()
            .map(|c| of_code(c))
            .reduce(|a, b| if a == b { a } else { None })
    else {
        return false;
    };
    if expected == Script::Other {
        return false;
    }
    let (mut latin, mut cyrillic, mut other) = (0usize, 0usize, 0usize);
    for c in text.chars().filter(|c| c.is_alphabetic()) {
        match c as u32 {
            0x0041..=0x024F | 0x1E00..=0x1EFF => latin += 1,
            0x0400..=0x052F => cyrillic += 1,
            _ => other += 1,
        }
    }
    let total = latin + cyrillic + other;
    let matching = if expected == Script::Latin {
        latin
    } else {
        cyrillic
    };
    total >= 4 && matching * 2 < total
}

pub fn is_known(code: &str) -> bool {
    code == AUTO.0 || ALL.iter().any(|(c, _)| *c == code)
}

/// Parses "cs, en de" into known codes, keeping order and dropping duplicates.
pub fn parse_list(input: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for code in input.split(|c: char| c == ',' || c.is_whitespace()) {
        let code = code.trim().to_lowercase();
        if !code.is_empty() && code != "auto" && is_known(&code) && !out.contains(&code) {
            out.push(code);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wrong_writing_system_is_detected() {
        let cs_en = vec!["cs".to_string(), "en".to_string()];
        assert!(script_mismatch("Привет, как дела?", &cs_en));
        assert!(!script_mismatch("Ahoj, jak se máš? Hello.", &cs_en));
        assert!(!script_mismatch("OK", &cs_en));
        let mixed = vec!["cs".to_string(), "ru".to_string()];
        assert!(!script_mismatch("Привет", &mixed));
        let ru = vec!["ru".to_string(), "uk".to_string()];
        assert!(script_mismatch("Hello there friend", &ru));
    }

    #[test]
    fn whisper_names_map_to_codes() {
        assert_eq!(code_from_whisper("czech"), Some("cs"));
        assert_eq!(code_from_whisper(" English "), Some("en"));
        assert_eq!(code_from_whisper("sk"), Some("sk"));
        assert_eq!(code_from_whisper("klingon"), None);
        for (code, _) in ALL {
            assert!(
                code_from_whisper(code).is_some(),
                "{code} has no Whisper name"
            );
        }
    }

    #[test]
    fn names_and_parsing() {
        assert_eq!(name("cs"), "Čeština");
        assert_eq!(name("auto"), "Auto-detect");
        assert_eq!(name("xx"), "XX");
        assert_eq!(parse_list("cs, EN de cs xx auto"), vec!["cs", "en", "de"]);
        assert!(ALL.len() >= 60);
    }
}
