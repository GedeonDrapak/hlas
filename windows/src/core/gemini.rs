//! Gemini Transcribe 1 (Google), a bring-your-own-key engine: request
//! bodies, response parsing and error mapping. No network here; the HTTP
//! calls live in `app::engine::gemini`. Same protocol as the Hlas Cloud
//! server (`cloud/src/gemini.ts`).

use super::errors::NetError;
use base64::Engine as _;
use serde_json::{json, Map, Value};

/// Provider name in messages ("Your Gemini API key was rejected...").
pub const PROVIDER: &str = "Gemini";
pub const MODEL: &str = "gemini-transcribe-1";
const BASE: &str = "https://generativelanguage.googleapis.com";
/// Requests are capped at 20 MB and base64 grows the audio by a third, so
/// larger WAVs (about 7 minutes and up) go through the Files API.
pub const INLINE_LIMIT: usize = 14_000_000;
/// Gemini accepts at most 1000 custom vocabulary terms.
pub const MAX_TERMS: usize = 1000;
/// An uploaded file is polled every 500 ms while Google processes it, for
/// at most 30 s.
pub const POLL_INTERVAL_MS: u64 = 500;
pub const POLL_ATTEMPTS: u32 = 60;

pub fn interactions_url() -> String {
    format!("{BASE}/v1beta/interactions")
}

pub fn upload_url() -> String {
    format!("{BASE}/upload/v1beta/files")
}

/// URL of an uploaded file (`files/abc`), for polling and deleting it.
pub fn file_url(name: &str) -> String {
    format!("{BASE}/v1beta/{name}")
}

/// Recordings up to `limit` bytes of WAV go inline as base64.
pub fn use_inline(wav_len: usize, limit: usize) -> bool {
    wav_len <= limit
}

/// The audio part of a request: inline WAV bytes or an uploaded file's URI.
pub enum Audio<'a> {
    Inline(&'a [u8]),
    Uri(&'a str),
}

/// The user's vocabulary as Gemini terms: trimmed, no empty lines, no
/// duplicates (ignoring case), at most `MAX_TERMS`.
pub fn vocabulary_terms(vocabulary: &[String]) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    vocabulary
        .iter()
        .map(|w| w.trim())
        .filter(|w| !w.is_empty() && seen.insert(w.to_lowercase()))
        .take(MAX_TERMS)
        .map(str::to_string)
        .collect()
}

/// The /v1beta/interactions body. `language` None lets Gemini detect it;
/// empty `terms` are left out. `"store": false` keeps Google from storing
/// the interaction (otherwise kept for 55 days) and makes the request about
/// 3.5 times faster (0.5 s instead of 1.9 s for a 10 s clip).
pub fn request_body(audio: Audio, language: Option<&str>, terms: &[String]) -> Value {
    let part = match audio {
        Audio::Inline(wav) => json!({
            "type": "audio",
            "data": base64::engine::general_purpose::STANDARD.encode(wav),
            "mime_type": "audio/wav",
        }),
        Audio::Uri(uri) => json!({ "type": "audio", "uri": uri, "mime_type": "audio/wav" }),
    };
    let mut config = Map::new();
    if let Some(language) = language {
        config.insert("language_codes".into(), json!([language]));
    }
    if !terms.is_empty() {
        config.insert("custom_vocabulary".into(), json!(terms));
    }
    json!({
        "model": MODEL,
        "store": false,
        "input": [part],
        "generation_config": { "transcription_config": config },
    })
}

/// The transcript: every text item of every step, trimmed and joined with a
/// space. Silence gives "", also when there are no steps (as on the server).
/// `None` when the response is not a JSON object.
pub fn transcript(response: &Value) -> Option<String> {
    response.as_object()?;
    let steps = response.get("steps").and_then(Value::as_array);
    let texts: Vec<&str> = steps
        .into_iter()
        .flatten()
        .filter_map(|s| s.get("content").and_then(Value::as_array))
        .flatten()
        .filter(|c| c.get("type").and_then(Value::as_str) == Some("text"))
        .filter_map(|c| c.get("text").and_then(Value::as_str))
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .collect();
    Some(texts.join(" "))
}

/// A file from the Files API: the upload response wraps it in "file", a
/// poll returns it bare.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct File {
    pub name: String,
    pub uri: String,
    pub state: FileState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileState {
    Processing,
    /// Ready to use. A missing state counts as ready, as on the server.
    Active,
    Failed,
}

pub fn parse_file(response: &Value) -> Option<File> {
    let file = response.get("file").unwrap_or(response);
    let name = file.get("name")?.as_str()?;
    let uri = file.get("uri")?.as_str()?;
    // The name goes into a URL path; accept only what the API hands out.
    let valid = name.strip_prefix("files/").is_some_and(|id| {
        !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
    });
    if !valid || !uri.starts_with("https://") {
        return None;
    }
    let state = match file.get("state").and_then(Value::as_str) {
        Some("PROCESSING") => FileState::Processing,
        None | Some("ACTIVE") => FileState::Active,
        Some(_) => FileState::Failed,
    };
    Some(File {
        name: name.to_string(),
        uri: uri.to_string(),
        state,
    })
}

/// Google answers an unknown key with HTTP 400 "API key not valid", not 401.
pub fn is_invalid_key(status: u16, body: &str) -> bool {
    status == 400 && (body.contains("API key not valid") || body.contains("API_KEY_INVALID"))
}

/// The user-facing error for a failed HTTP status. An invalid key reads
/// like a 401 from Groq or OpenAI ("Your Gemini API key was rejected").
pub fn http_error(status: u16, body: &str) -> NetError {
    let status = if is_invalid_key(status, body) {
        401
    } else {
        status
    };
    NetError::Http {
        status,
        provider: PROVIDER,
    }
}

/// A short reason from an error body for the log (never the request).
pub fn error_summary(body: &str) -> String {
    let value: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    // Google wraps errors as {"error": ...} or [{"error": ...}].
    let error = value
        .get("error")
        .or_else(|| value.get(0).and_then(|v| v.get("error")));
    let field = |k: &str| {
        error
            .and_then(|e| e.get(k))
            .and_then(Value::as_str)
            .unwrap_or("")
    };
    let summary = format!("{} {}", field("status"), field("message"));
    summary.trim().chars().take(160).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn terms(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn vocabulary_is_trimmed_deduplicated_and_capped() {
        let vocab = terms(&[" Edenmakers ", "", "  ", "Hlas", "hlas", "Petr Novák"]);
        assert_eq!(
            vocabulary_terms(&vocab),
            terms(&["Edenmakers", "Hlas", "Petr Novák"])
        );
        let many: Vec<String> = (0..1500).map(|i| format!("term{i}")).collect();
        let capped = vocabulary_terms(&many);
        assert_eq!(capped.len(), MAX_TERMS);
        assert_eq!(capped[999], "term999");
    }

    #[test]
    fn inline_body_matches_the_tested_shape() {
        let body = request_body(Audio::Inline(b"RIFF"), Some("cs"), &terms(&["Hlas"]));
        assert_eq!(body["model"], "gemini-transcribe-1");
        assert_eq!(
            body["store"],
            json!(false),
            "Google must not keep the audio"
        );
        let part = &body["input"][0];
        assert_eq!(part["type"], "audio");
        assert_eq!(part["data"], "UklGRg==");
        assert_eq!(part["mime_type"], "audio/wav");
        assert!(part.get("uri").is_none());
        let config = &body["generation_config"]["transcription_config"];
        assert_eq!(config["language_codes"], json!(["cs"]));
        assert_eq!(config["custom_vocabulary"], json!(["Hlas"]));
    }

    #[test]
    fn auto_language_and_empty_vocabulary_are_left_out() {
        let body = request_body(Audio::Uri("https://x/files/a"), None, &[]);
        assert_eq!(body["store"], json!(false));
        let part = &body["input"][0];
        assert_eq!(part["uri"], "https://x/files/a");
        assert!(part.get("data").is_none());
        assert_eq!(body["generation_config"]["transcription_config"], json!({}));
    }

    #[test]
    fn transcript_joins_text_items_only() {
        let response = json!({
            "status": "completed",
            "steps": [
                {"type": "model_output", "content": [
                    {"type": "text", "text": " Dobrý den, "},
                    {"type": "thought", "text": "ignored"},
                ]},
                {"type": "model_output", "content": [{"type": "text", "text": "Petrovi."}]},
                {"type": "model_output"},
            ],
        });
        assert_eq!(transcript(&response).unwrap(), "Dobrý den, Petrovi.");
        assert_eq!(transcript(&json!({"steps": []})).unwrap(), "");
        assert_eq!(
            transcript(&json!({"steps": [{"content": [{"type": "text", "text": "  "}]}]})).unwrap(),
            ""
        );
        assert_eq!(transcript(&json!({"status": "completed"})).unwrap(), "");
        assert_eq!(transcript(&json!([])), None);
    }

    #[test]
    fn inline_up_to_the_limit_then_upload() {
        assert!(use_inline(INLINE_LIMIT, INLINE_LIMIT));
        assert!(!use_inline(INLINE_LIMIT + 1, INLINE_LIMIT));
        // A full 10-minute recording (16 kHz, 16 bit) is uploaded.
        let ten_minutes = 44 + 2 * 16_000 * 600;
        assert!(!use_inline(ten_minutes, INLINE_LIMIT));
        // Base64 of the inline limit still fits a 20 MB request.
        assert!(INLINE_LIMIT.div_ceil(3) * 4 < 20_000_000);
    }

    #[test]
    fn upload_and_poll_responses() {
        let uploaded = json!({"file": {
            "name": "files/abc-123",
            "uri": "https://generativelanguage.googleapis.com/v1beta/files/abc-123",
            "state": "PROCESSING",
        }});
        let file = parse_file(&uploaded).unwrap();
        assert_eq!(file.name, "files/abc-123");
        assert_eq!(file.state, FileState::Processing);
        assert_eq!(
            file_url(&file.name),
            "https://generativelanguage.googleapis.com/v1beta/files/abc-123"
        );
        let polled = json!({"name": "files/abc", "uri": "https://g/files/abc", "state": "ACTIVE"});
        assert_eq!(parse_file(&polled).unwrap().state, FileState::Active);
        let no_state = json!({"name": "files/abc", "uri": "https://g/files/abc"});
        assert_eq!(parse_file(&no_state).unwrap().state, FileState::Active);
        let failed = json!({"name": "files/abc", "uri": "https://g/files/abc", "state": "FAILED"});
        assert_eq!(parse_file(&failed).unwrap().state, FileState::Failed);
        for name in ["files/", "files/../x", "models/x", "files/a?b"] {
            let odd = json!({"name": name, "uri": "https://g/x"});
            assert_eq!(parse_file(&odd), None, "{name}");
        }
        assert_eq!(
            parse_file(&json!({"name": "files/a", "uri": "http://g"})),
            None
        );
    }

    #[test]
    fn invalid_key_reads_like_a_rejected_key() {
        let body = r#"[{"error": {"code": 400, "message": "API key not valid. Please pass a valid API key.", "status": "INVALID_ARGUMENT"}}]"#;
        assert!(is_invalid_key(400, body));
        assert!(!is_invalid_key(
            400,
            r#"{"error": {"message": "Invalid audio"}}"#
        ));
        assert!(!is_invalid_key(403, body));
        assert_eq!(
            http_error(400, body).to_string(),
            "Your Gemini API key was rejected. Check it in Settings."
        );
        assert_eq!(
            http_error(403, "").to_string(),
            "Your Gemini API key was rejected. Check it in Settings."
        );
        assert!(http_error(429, "").to_string().contains("limit"));
        assert!(http_error(400, "{}")
            .to_string()
            .contains("could not transcribe"));
        assert_eq!(
            error_summary(body),
            "INVALID_ARGUMENT API key not valid. Please pass a valid API key."
        );
        assert_eq!(
            error_summary(r#"{"error": {"status": "RESOURCE_EXHAUSTED"}}"#),
            "RESOURCE_EXHAUSTED"
        );
        assert_eq!(error_summary("<html>"), "");
    }
}
