//! Offline extractive notes. Keep the original transcript intact, work on
//! borrowed sentence slices and bound the cost of very long imports.
use regex::Regex;
use std::sync::LazyLock;

static TASK: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
    r"(?i)\b(úkol|ukol|todo|to do|action item|musím|musíme|připravím|připraví|pošlu|pošli|zajistím|ověřím|prosím o|nezapomeň|i will|i['’]ll|we will|we['’]ll|we need to|please send|please prepare|follow up)\b"
).unwrap()
});
static DECISION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
    r"(?i)\b(dohodli|domluvili|rozhodli|schválili|schváleno|platí že|vybrali|potvrdili|approved|we agreed|we decided|decision is|confirmed|we chose)\b"
).unwrap()
});
static NEGATIVE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
    r"(?i)\b(nemusím|nemusíme|neplatí|zrušeno|zrušili|odmítli|not|no need to|don['’]t|cancelled|rejected)\b"
).unwrap()
});

pub fn markdown(transcript: &str) -> String {
    let mut highlights = Vec::new();
    let mut decisions = Vec::new();
    let mut tasks = Vec::new();
    let mut start = 0;
    for (i, ch) in transcript.char_indices().chain([(transcript.len(), '\n')]) {
        if !matches!(ch, '.' | '?' | '!' | '\n') {
            continue;
        }
        let end = (i + ch.len_utf8()).min(transcript.len());
        // Preserve e-mail addresses, decimals and dates.
        if ch != '\n' && transcript[end..].starts_with(|c: char| !c.is_whitespace()) {
            continue;
        }
        if ch == '.'
            && transcript[..i].ends_with(|c: char| c.is_ascii_digit())
            && transcript[end..]
                .trim_start()
                .starts_with(|c: char| c.is_ascii_digit())
        {
            continue;
        }
        let line = transcript[start..end].trim();
        start = end;
        if line.is_empty() || line.len() > 900 {
            continue;
        }
        let positive = !line.ends_with('?') && !NEGATIVE.is_match(line);
        let mut matched = false;
        for (rule, list) in [(&*TASK, &mut tasks), (&*DECISION, &mut decisions)] {
            if positive && rule.is_match(line) {
                if list.len() < 40 && !list.contains(&line) {
                    list.push(line);
                }
                matched = true;
            }
        }
        if !matched && highlights.len() < 5 && !highlights.contains(&line) {
            highlights.push(line);
        }
        if tasks.len() == 40 && decisions.len() == 40 && highlights.len() == 5 {
            break;
        }
    }
    let mut out = String::with_capacity(transcript.len() + 512);
    out.push_str(
        "# Meeting Notes\n\nLocal excerpts. Review decisions and suggested tasks before sharing.\n",
    );
    for (heading, marker, rows) in [
        ("Highlights", "- ", highlights),
        ("Decisions", "- ", decisions),
        ("Tasks", "- [ ] ", tasks),
    ] {
        if rows.is_empty() {
            continue;
        }
        out.push_str("\n## ");
        out.push_str(heading);
        out.push_str("\n\n");
        for row in rows {
            out.push_str(marker);
            out.push_str(row);
            out.push('\n');
        }
    }
    out.push_str("\n## Transcript\n\n");
    out.push_str(transcript);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_transcript_with_czech_and_english() {
        let input = "Rozpočet je 1.5 milionu. Dohodli jsme se na 1. 2. 2027. Pošlu návrh. Pošlu návrh.\nWe approved version B. Please send it to jane@example.com.";
        let text = markdown(input);
        assert!(text.ends_with(input));
        assert!(text.contains("- Dohodli jsme se na 1. 2. 2027."));
        assert!(text.contains("- We approved version B."));
        assert_eq!(text.matches("- [ ] Pošlu návrh.").count(), 1);
        assert!(text.contains("- [ ] Please send it to jane@example.com."));
    }
    #[test]
    fn no_promises_from_negatives_or_questions() {
        let text =
            markdown("We did not agree. Not approved. Musíme něco koupit? Zrušeno, pošlu jindy.");
        assert!(!text.contains("## Tasks"));
        assert!(!text.contains("## Decisions"));
    }
    #[test]
    fn bounded_summary_keeps_last_line() {
        let input = (0..10000)
            .map(|i| format!("I will review proposal {i}.\n"))
            .collect::<String>();
        let text = markdown(&input);
        assert_eq!(text.matches("- [ ] ").count(), 40);
        assert!(text.ends_with(&input));
    }
}
