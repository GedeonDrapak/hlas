//! A quick format check catches a key pasted into the wrong field, or a
//! truncated one, before the first dictation fails with a network error.
//! Hlas Cloud licences are checked by `cloud::normalize_key`.

use super::config::Engine;

pub fn format_problem(engine: Engine, key: &str) -> Option<&'static str> {
    let key = key.trim();
    if key.is_empty() {
        return None;
    }
    let (prefix, message) = match engine {
        Engine::Groq => (
            "gsk_",
            "This does not look like a Groq API key. Groq keys start with gsk_.",
        ),
        Engine::OpenAI => (
            "sk-",
            "This does not look like an OpenAI API key. OpenAI keys start with sk-.",
        ),
        Engine::Gemini => (
            if key.starts_with("AQ.") {
                "AQ."
            } else {
                "AIza"
            },
            "This does not look like a Gemini API key. Keys from Google AI Studio start with AIza or AQ.",
        ),
        Engine::ElevenLabs => (
            "sk_",
            "This does not look like an ElevenLabs API key. ElevenLabs keys start with sk_.",
        ),
        Engine::Local | Engine::HlasCloud => return None,
    };
    let plausible = key.starts_with(prefix)
        && key.len() >= 30
        && !key.chars().any(|c| c.is_whitespace() || c.is_control());
    (!plausible).then_some(message)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_short_or_foreign_keys() {
        let groq = format!("gsk_{}", "a".repeat(52));
        let openai = format!("sk-proj-{}", "b".repeat(48));
        let gemini = format!("AIza{}", "c".repeat(35));
        assert_eq!(format_problem(Engine::Groq, &groq), None);
        assert_eq!(format_problem(Engine::OpenAI, &openai), None);
        assert_eq!(
            format_problem(Engine::Gemini, &format!(" {gemini}\n")),
            None
        );
        // Google AI Studio issues these since May 2026.
        let auth = format!("AQ.{}", "d".repeat(50));
        assert_eq!(format_problem(Engine::Gemini, &auth), None);
        let elevenlabs = format!("sk_{}", "0a".repeat(24));
        assert_eq!(format_problem(Engine::ElevenLabs, &elevenlabs), None);
        assert!(format_problem(Engine::ElevenLabs, &openai).is_some());
        assert!(format_problem(Engine::OpenAI, &elevenlabs).is_some());
        assert!(format_problem(Engine::Groq, "x").is_some());
        assert!(format_problem(Engine::Groq, &openai).is_some());
        assert!(format_problem(Engine::Gemini, &groq).is_some());
        assert!(format_problem(Engine::OpenAI, &format!("sk-{} x", "b".repeat(40))).is_some());
        assert_eq!(format_problem(Engine::Groq, "  "), None);
        assert_eq!(format_problem(Engine::Local, "x"), None);
    }
}
