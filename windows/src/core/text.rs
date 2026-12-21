//! Text rules applied after transcription: hallucination filter, exact
//! replacements, Whisper priming prompts and Smart text request/response.
//! All of them mirror Hlas for macOS so both apps produce the same text.

use super::errors::SmartTextError;
use super::shared::SHARED;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

/// Whisper invents subtitle credits ("Titulky vytvořil...") on silence or
/// background audio. Returns an empty string when the transcript looks like
/// one. Otherwise drops each sentence that is mostly a credit: after a long
/// silence Whisper appends "Titulky vytvořil JohnyX." to real dictation, too
/// short a share of the text to trip the whole-text ratio. Mirrors
/// `Hallucinations.filter` in Hlas for macOS.
pub fn filter_hallucination(text: &str) -> String {
    if dominance(text) > SHARED.hallucination_ratio {
        return String::new();
    }
    let sentences = split_sentences(text);
    if sentences.len() < 2 {
        return text.to_string();
    }
    let kept: Vec<&str> = sentences
        .iter()
        .copied()
        .filter(|s| dominance(s) <= SENTENCE_RATIO)
        .collect();
    if kept.len() == sentences.len() {
        return text.to_string();
    }
    kept.join(" ")
}

/// The transcript to paste, with appended credits dropped, or None when it
/// is all hallucination. Mirrors the `Hallucinations.filter` guard in
/// `DictationCoordinator` of Hlas for macOS.
pub fn prepare_transcript(text: &str) -> Option<String> {
    let filtered = filter_hallucination(text);
    (!filtered.is_empty()).then_some(filtered)
}

/// A sentence counts as a credit when the phrases make up more than half of
/// it; "Petr říkal, že titulky vytvořil Honza a" stays.
const SENTENCE_RATIO: f64 = 0.5;

/// Share of the text taken by the longest matching stock phrase.
fn dominance(text: &str) -> f64 {
    let lower = text.to_lowercase();
    let total = lower.trim().chars().count().max(1) as f64;
    SHARED
        .hallucination_patterns
        .iter()
        .filter(|p| lower.contains(p.as_str()))
        .map(|p| p.chars().count() as f64 / total)
        .fold(0.0, f64::max)
}

/// Splits at '.', '!', '?' or '…' followed by whitespace, so
/// "www.zelenka.cz" stays whole.
fn split_sentences(text: &str) -> Vec<&str> {
    let mut parts = Vec::new();
    let mut start = 0;
    let mut prev_end = false;
    for (i, c) in text.char_indices() {
        if c.is_whitespace() && prev_end {
            parts.push(text[start..i].trim());
            start = i;
        }
        prev_end = matches!(c, '.' | '!' | '?' | '…');
    }
    parts.push(text[start..].trim());
    parts.into_iter().filter(|s| !s.is_empty()).collect()
}

/// A user's exact spelling rule, e.g. "eden makers" -> "Edenmakers".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Replacement {
    pub from: String,
    pub to: String,
}

fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// Applies replacements case-insensitively, on whole words only, in order.
pub fn apply_replacements(rules: &[Replacement], text: &str) -> String {
    rules
        .iter()
        .fold(text.to_string(), |acc, rule| apply_one(rule, &acc))
}

fn apply_one(rule: &Replacement, text: &str) -> String {
    if rule.from.trim().is_empty() {
        return text.to_string();
    }
    let Ok(re) = regex::Regex::new(&format!("(?i){}", regex::escape(&rule.from))) else {
        return text.to_string();
    };
    let mut out = String::with_capacity(text.len());
    let mut last = 0;
    let mut pos = 0;
    while pos <= text.len() {
        let Some(m) = re.find_at(text, pos) else {
            break;
        };
        let before_ok = text[..m.start()]
            .chars()
            .next_back()
            .is_none_or(|c| !is_word_char(c));
        let after_ok = text[m.end()..]
            .chars()
            .next()
            .is_none_or(|c| !is_word_char(c));
        if before_ok && after_ok && m.end() > m.start() {
            out.push_str(&text[last..m.start()]);
            out.push_str(&rule.to);
            last = m.end();
            pos = m.end();
        } else {
            // Step one character forward and keep looking.
            let step = text[m.start()..].chars().next().map_or(1, |c| c.len_utf8());
            pos = m.start() + step;
        }
    }
    out.push_str(&text[last..]);
    out
}

/// Parses the Settings text box: one `from => to` rule per line.
pub fn parse_replacements(text: &str) -> Vec<Replacement> {
    text.lines()
        .filter_map(|line| {
            let (from, to) = line
                .split_once("=>")
                .or_else(|| line.split_once('\u{2192}'))?;
            let (from, to) = (from.trim(), to.trim());
            (!from.is_empty()).then(|| Replacement {
                from: from.into(),
                to: to.into(),
            })
        })
        .collect()
}

pub fn format_replacements(rules: &[Replacement]) -> String {
    rules
        .iter()
        .map(|r| format!("{} => {}", r.from, r.to))
        .collect::<Vec<_>>()
        .join("\n")
}

/// Initial prompt for local Whisper: a well-formed sentence in the target
/// language steers diacritics and punctuation, and the user's vocabulary
/// teaches it names and jargon.
pub fn whisper_prompt(language: Option<&str>, vocabulary: &[String]) -> Option<String> {
    let priming = language
        .and_then(|l| SHARED.priming_prompts.get(l))
        .cloned()
        .unwrap_or_default();
    let vocab = vocabulary_prompt(vocabulary).unwrap_or_default();
    let joined = [priming, vocab]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    (!joined.is_empty()).then_some(joined)
}

/// Vocabulary as a comma-separated prompt for cloud engines.
pub fn vocabulary_prompt(vocabulary: &[String]) -> Option<String> {
    let words: Vec<&str> = vocabulary
        .iter()
        .map(|w| w.trim())
        .filter(|w| !w.is_empty())
        .collect();
    (!words.is_empty()).then(|| words.join(", "))
}

/// Which provider formats Smart text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SmartProvider {
    Groq,
    OpenAI,
    HlasCloud,
}

impl SmartProvider {
    pub fn name(self) -> &'static str {
        match self {
            SmartProvider::Groq => "Groq",
            SmartProvider::OpenAI => "OpenAI",
            SmartProvider::HlasCloud => "Hlas Cloud",
        }
    }
    pub fn endpoint(self) -> String {
        match self {
            SmartProvider::Groq => "https://api.groq.com/openai/v1/chat/completions".into(),
            SmartProvider::OpenAI => "https://api.openai.com/v1/chat/completions".into(),
            SmartProvider::HlasCloud => super::cloud::chat_endpoint(),
        }
    }
    pub fn model(self) -> &'static str {
        match self {
            SmartProvider::Groq => &SHARED.smart_text_models.groq,
            SmartProvider::OpenAI => &SHARED.smart_text_models.openai,
            // The server picks the model; this only fills the field.
            SmartProvider::HlasCloud => &SHARED.smart_text_models.groq,
        }
    }
}

/// Same preference order as macOS: Hlas Cloud when it is the transcription
/// engine and has a licence, then Groq when it is the engine and has a key,
/// otherwise OpenAI, otherwise Groq.
pub fn choose_smart_provider(
    engine_is_cloud: bool,
    has_cloud: bool,
    engine_is_groq: bool,
    has_groq: bool,
    has_openai: bool,
) -> Option<SmartProvider> {
    if engine_is_cloud && has_cloud {
        Some(SmartProvider::HlasCloud)
    } else if engine_is_groq && has_groq {
        Some(SmartProvider::Groq)
    } else if has_openai {
        Some(SmartProvider::OpenAI)
    } else if has_groq {
        Some(SmartProvider::Groq)
    } else {
        None
    }
}

/// The chat-completions request body for Smart text.
pub fn smart_request(provider: SmartProvider, text: &str) -> Value {
    let max_tokens = text.len().clamp(1024, 16_000);
    let mut body = json!({
        "model": provider.model(),
        "temperature": 0,
        "max_completion_tokens": max_tokens,
        "messages": [
            {"role": "system", "content": SHARED.smart_text_prompt},
            {"role": "user", "content": text},
        ],
    });
    if provider != SmartProvider::OpenAI {
        body["reasoning_effort"] = json!("low");
    }
    body
}

#[derive(Deserialize)]
struct Reply {
    choices: Vec<Choice>,
}
#[derive(Deserialize)]
struct Choice {
    message: Message,
    finish_reason: Option<String>,
}
#[derive(Deserialize)]
struct Message {
    content: Option<String>,
}

/// Parses and validates a Smart text reply. Only a complete answer
/// (`finish_reason == "stop"`) is accepted.
pub fn parse_smart_reply(body: &str, original: &str) -> Result<String, SmartTextError> {
    let reply: Reply = serde_json::from_str(body).map_err(|_| SmartTextError::Incomplete)?;
    let choice = reply
        .choices
        .into_iter()
        .next()
        .ok_or(SmartTextError::Incomplete)?;
    if choice.finish_reason.as_deref() != Some("stop") {
        return Err(SmartTextError::Incomplete);
    }
    let content = choice.message.content.ok_or(SmartTextError::Incomplete)?;
    validate_smart(&content, original)
}

/// Rejects empty or runaway output and normalizes long dashes to hyphens.
pub fn validate_smart(text: &str, original: &str) -> Result<String, SmartTextError> {
    let cleaned = text.trim();
    let limit = (original.chars().count() * 4).max(1000);
    if cleaned.is_empty() || cleaned.chars().count() > limit {
        return Err(SmartTextError::InvalidOutput);
    }
    Ok(cleaned
        .replace('\u{2014}', "-")
        .replace(" \u{2013} ", " - ")
        .replace('\u{2013}', "-"))
}

/// Match macOS. A changed fact must go to review before any automatic paste.
///
/// Every number, address and e-mail of the original must survive, and the
/// count of negations must not change. Smart text may add digits, because it
/// writes spoken numbers as digits and numbers spoken lists, but it may never
/// add a web address or an e-mail that was not dictated.
pub fn needs_review(original: &str, edited: &str) -> bool {
    use std::sync::LazyLock;
    static GROUPS: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(\d)[ \u{a0}\u{202f}](\d{3})\b").unwrap());
    static DATE: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(\d\.)[ \u{a0}\u{202f}]+(\d)").unwrap());
    static PERCENT: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(\d)[ \u{a0}\u{202f}]+%").unwrap());
    static MARKER: LazyLock<regex::Regex> =
        LazyLock::new(|| regex::Regex::new(r"(?m)^[ \t]*\d+[.)][ \t]+").unwrap());
    static FACT: LazyLock<regex::Regex> = LazyLock::new(|| {
        regex::Regex::new(r"https?://[^\s]+|[\w.+-]+@[\w.-]+\w|[-+]?\d+(?:[.,:/]\d+)*%?").unwrap()
    });
    let facts = |text: &str, strip_markers: bool| -> Vec<String> {
        let mut text = text.to_lowercase();
        // "10 000" and "10000" are the same amount, "10 %" and "10%", and
        // the Czech date "1. 12. 2026" and "1.12.2026".
        // Two separate numbers ("2 30") are never joined.
        for (rule, with) in [(&*GROUPS, "$1$2"), (&*DATE, "$1$2"), (&*PERCENT, "$1%")] {
            while rule.is_match(&text) {
                text = rule.replace_all(&text, with).into_owned();
            }
        }
        // A date at the start of a line is not a numbered list.
        if strip_markers {
            text = MARKER.replace_all(&text, "").into_owned();
        }
        FACT.find_iter(&text)
            .map(|m| {
                let fact = m
                    .as_str()
                    .trim_end_matches(['.', ',', ';', ':', '!', '?', ')']);
                if fact.contains("://") || fact.contains('@') {
                    fact.to_string()
                } else {
                    // 10:30, 10.30 and a decimal comma are written either way.
                    fact.replace([',', ':'], ".")
                }
            })
            .collect()
    };
    let before = facts(original, false);
    let mut after = facts(edited, true);
    for fact in &before {
        match after.iter().position(|f| f == fact) {
            Some(i) => {
                after.swap_remove(i);
            }
            None => return true,
        }
    }
    after.iter().any(|f| f.contains("://") || f.contains('@'))
        || negations(original) != negations(edited)
}

/// Czech negates with a "ne" prefix on the verb ("nepůjdu"), so a word list
/// cannot catch it. Count words that look negated in both texts instead. A
/// harmless word with the prefix ("nebo") appears equally often in both.
fn negations(text: &str) -> usize {
    const WORDS: &[&str] = &[
        "nikdy", "nic", "nikdo", "nikde", "nijak", "žádný", "žádná", "žádné", "žádní", "not",
        "never", "nothing", "nobody", "none", "neither", "nor", "cannot",
    ];
    const NOT_NEGATED: &[&str] = &[
        "nebo", "neboť", "než", "neb", "need", "new", "next", "news", "near",
    ];
    // Smart text may turn "don't" into a typographic "don’t".
    text.to_lowercase()
        .replace('\u{2019}', "'")
        .split(|c: char| !c.is_alphanumeric() && c != '\'')
        .filter(|w| {
            WORDS.contains(w)
                || w.ends_with("n't")
                || (*w == "ne"
                    || (w.starts_with("ne") && !w.starts_with("nej") && !NOT_NEGATED.contains(w)))
        })
        .count()
}

#[test]
fn smart_text_reviews_facts() {
    assert!(!needs_review("Nikdy 50 %", "nikdy 50 %, díky."));
    assert!(needs_review("Ne, 50 %", "50 %"));
    assert!(needs_review("do 10:30", "do 11:30"));
    assert!(needs_review("https://hlas.dev", "https://hlas.com"));
    assert!(needs_review("Pošli 30 Kč", "Pošli 300 Kč"));
    assert!(needs_review("Nechci to", "Chci to"));
    assert!(!needs_review("ehm zítra v 10:30", "Zítra v 10:30."));
}

#[test]
fn smart_text_formatting_is_not_a_changed_fact() {
    assert!(!needs_review("sleva 10 %", "Sleva 10%."));
    assert!(!needs_review("od 1. 12. 2026", "Od 1.12.2026."));
    assert!(needs_review("od 1. 12. 2026", "Od 2.12.2026."));
    assert!(!needs_review("od 1. 2. 2026", "Od 1.2.2026."));
    assert!(!needs_review("15.3.2026 v 9", "15. 3. 2026 v 9."));
    assert!(needs_review("15.3.2026 v 9", "16. 3. 2026 v 9."));
    assert!(!needs_review("15. 3. 2026 v 9", "15.3.2026 v 9."));
    assert!(!needs_review("I don't agree", "I don\u{2019}t agree."));
    assert!(needs_review("mám 2 30", "Mám 230."));
    // Spoken numbers written as digits, a numbered list and punctuation.
    assert!(!needs_review("kupte pět jablek", "Kupte 5 jablek."));
    assert!(!needs_review(
        "potřebuju mléko chleba a máslo",
        "Potřebuju:\n1. mléko\n2. chleba\n3. máslo"
    ));
    assert!(!needs_review(
        "stojí to 10 000 korun",
        "Stojí to 10000 korun."
    ));
    assert!(!needs_review("sraz v 10.30", "Sraz v 10:30."));
    assert!(!needs_review(
        "napiš na https://hlas.dev",
        "Napiš na https://hlas.dev."
    ));
    assert!(!needs_review(
        "no tak to pošli zítra nebo pozítří",
        "Tak to pošli zítra nebo pozítří."
    ));
}

#[test]
fn smart_text_reviews_a_lost_czech_negation_or_an_invented_address() {
    assert!(needs_review("zítra nepůjdu", "Zítra půjdu."));
    assert!(needs_review("I don't agree", "I agree."));
    assert!(needs_review(
        "napiš Petrovi",
        "Napiš Petrovi na petr@example.com."
    ));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rule(from: &str, to: &str) -> Replacement {
        Replacement {
            from: from.into(),
            to: to.into(),
        }
    }

    #[test]
    fn hallucination_filter_drops_subtitle_credits() {
        assert_eq!(filter_hallucination("Titulky vytvořil JohnyX"), "");
        assert_eq!(filter_hallucination("Thanks for watching!"), "");
        let real = "Zítra ráno pošlu nabídku a ještě poděkuju za spolupráci, thanks for watching the demo with us today";
        assert_eq!(filter_hallucination(real), real);
        assert_eq!(
            filter_hallucination("Ahoj, jak se máš?"),
            "Ahoj, jak se máš?"
        );
    }

    #[test]
    fn hallucination_filter_drops_appended_credit_sentence() {
        assert_eq!(
            filter_hallucination("Zítra ráno pošlu nabídku Petrovi. Titulky vytvořil JohnyX."),
            "Zítra ráno pošlu nabídku Petrovi."
        );
        assert_eq!(
            filter_hallucination(
                "Zítra ráno pošlu nabídku Petrovi. Titulky vytvořil www.zelenka.cz"
            ),
            "Zítra ráno pošlu nabídku Petrovi."
        );
        let mention = "Zítra to pošlu. Petr říkal, že titulky vytvořil Honza a že je ještě projde.";
        assert_eq!(filter_hallucination(mention), mention);
    }

    #[test]
    fn prepare_transcript_passes_cleaned_text_to_replacements() {
        let raw = "Zítra ráno pošlu nabídku Petrovi. Titulky vytvořil JohnyX.";
        let filtered = prepare_transcript(raw).unwrap();
        assert_eq!(filtered, "Zítra ráno pošlu nabídku Petrovi.");
        assert_eq!(
            apply_replacements(&[rule("Petrovi", "Pavlovi")], &filtered),
            "Zítra ráno pošlu nabídku Pavlovi."
        );
    }

    #[test]
    fn prepare_transcript_rejects_hallucinations_and_empty_text() {
        assert_eq!(prepare_transcript("Titulky vytvořil JohnyX"), None);
        assert_eq!(prepare_transcript("Thanks for watching!"), None);
        assert_eq!(prepare_transcript(""), None);
    }

    #[test]
    fn prepare_transcript_preserves_real_dictation() {
        let raw = "Ahoj, jak se máš?";
        assert_eq!(prepare_transcript(raw).as_deref(), Some(raw));
    }

    #[test]
    fn replacements_are_whole_word_and_case_insensitive() {
        let rules = vec![rule("eden makers", "Edenmakers"), rule("ai", "AI")];
        assert_eq!(
            apply_replacements(
                &rules,
                "Eden Makers dělá ai videa, ale ne v Thailandu ani v Haiti."
            ),
            "Edenmakers dělá AI videa, ale ne v Thailandu ani v Haiti."
        );
    }

    #[test]
    fn replacements_respect_czech_letters_as_word_characters() {
        let rules = vec![rule("pes", "kočka")];
        assert_eq!(
            apply_replacements(&rules, "pes, pesík, Pes."),
            "kočka, pesík, kočka."
        );
        assert_eq!(apply_replacements(&rules, "špes pes"), "špes kočka");
    }

    #[test]
    fn replacements_ignore_empty_rules_and_treat_target_literally() {
        let rules = vec![rule("  ", "x"), rule("cena", "$1 Kč")];
        assert_eq!(
            apply_replacements(&rules, "cena je dobrá"),
            "$1 Kč je dobrá"
        );
    }

    #[test]
    fn replacement_lines_round_trip() {
        let r = parse_replacements(
            "eden makers => Edenmakers\n  ai=>AI \nbad line\n => x\nhlas \u{2192} Hlas",
        );
        assert_eq!(r.len(), 3);
        assert_eq!(r[0], rule("eden makers", "Edenmakers"));
        assert_eq!(r[2].to, "Hlas");
        assert_eq!(parse_replacements(&format_replacements(&r)), r);
    }

    #[test]
    fn whisper_prompt_combines_priming_and_vocabulary() {
        let vocab = vec![
            "Edenmakers".to_string(),
            " Hlas ".to_string(),
            String::new(),
        ];
        let p = whisper_prompt(Some("cs"), &vocab).unwrap();
        assert!(p.starts_with("Toto je přesný přepis"));
        assert!(p.ends_with("Edenmakers, Hlas"));
        assert_eq!(whisper_prompt(Some("de"), &[]), None);
        assert_eq!(whisper_prompt(None, &["X".into()]), Some("X".into()));
    }

    #[test]
    fn smart_provider_preference_matches_mac() {
        use SmartProvider::*;
        assert_eq!(
            choose_smart_provider(false, false, true, true, true),
            Some(Groq)
        );
        assert_eq!(
            choose_smart_provider(false, false, false, true, true),
            Some(OpenAI)
        );
        assert_eq!(
            choose_smart_provider(false, false, false, true, false),
            Some(Groq)
        );
        assert_eq!(
            choose_smart_provider(true, true, false, true, true),
            Some(HlasCloud)
        );
        assert_eq!(
            choose_smart_provider(true, false, false, false, true),
            Some(OpenAI)
        );
        assert_eq!(
            choose_smart_provider(false, false, true, false, true),
            Some(OpenAI)
        );
        assert_eq!(
            choose_smart_provider(false, false, false, false, false),
            None
        );
    }

    #[test]
    fn smart_request_shape() {
        let groq = smart_request(SmartProvider::Groq, "ahoj");
        assert_eq!(groq["reasoning_effort"], "low");
        assert_eq!(groq["max_completion_tokens"], 1024);
        assert_eq!(groq["messages"][1]["content"], "ahoj");
        let openai = smart_request(SmartProvider::OpenAI, &"a".repeat(50_000));
        assert!(openai.get("reasoning_effort").is_none());
        assert_eq!(openai["max_completion_tokens"], 16_000);
        assert_eq!(openai["model"], "gpt-4.1-mini");
    }

    #[test]
    fn smart_reply_needs_a_finished_answer() {
        let ok =
            r#"{"choices":[{"message":{"content":" Ahoj Evo — díky. "},"finish_reason":"stop"}]}"#;
        assert_eq!(
            parse_smart_reply(ok, "ahoj evo diky").unwrap(),
            "Ahoj Evo - díky."
        );
        let cut = r#"{"choices":[{"message":{"content":"Ahoj"},"finish_reason":"length"}]}"#;
        assert_eq!(parse_smart_reply(cut, "x"), Err(SmartTextError::Incomplete));
        assert_eq!(
            parse_smart_reply("not json", "x"),
            Err(SmartTextError::Incomplete)
        );
        let empty = r#"{"choices":[{"message":{"content":"  "},"finish_reason":"stop"}]}"#;
        assert_eq!(
            parse_smart_reply(empty, "x"),
            Err(SmartTextError::InvalidOutput)
        );
    }

    #[test]
    fn smart_output_length_is_bounded() {
        assert!(validate_smart(&"a".repeat(1000), "b").is_ok());
        assert!(validate_smart(&"a".repeat(1001), "b").is_err());
        assert!(validate_smart(&"a".repeat(4000), &"b".repeat(1000)).is_ok());
    }
}
