//! ElevenLabs Scribe v3, a bring-your-own-key engine: form fields, error
//! mapping and speaker turns. The network part is in `app/engine/elevenlabs.rs`.
//! Mirrors `Sources/HlasCore/ScribeTranscription.swift`.

use super::errors::NetError;
use serde_json::Value;

/// Provider name in messages ("Your ElevenLabs API key was rejected...").
pub const PROVIDER: &str = "ElevenLabs";
pub const ENDPOINT: &str = "https://api.elevenlabs.io/v1/speech-to-text";
const MODEL: &str = "scribe_v3";
/// Over 100 key terms ElevenLabs bills every request as at least 20 seconds.
const MAX_TERMS: usize = 100;

/// `language` pins one language. Otherwise the first preferred language leads
/// and the others stay allowed next to it, so a mixed dictation is not forced
/// into one. `speakers` asks for speaker labels (meetings).
pub fn fields(
    language: Option<&str>,
    preferred: &[String],
    vocabulary: &[String],
    speakers: bool,
) -> Vec<(&'static str, String)> {
    let mut fields = vec![
        ("model_id", MODEL.to_string()),
        ("tag_audio_events", "false".to_string()),
    ];
    let languages: Vec<&str> = match language {
        Some(one) => vec![one],
        None => preferred.iter().map(String::as_str).collect(),
    };
    let mut languages = languages.into_iter().filter(|l| *l != "auto");
    if let Some(first) = languages.next() {
        fields.push(("language_code", first.to_string()));
    }
    fields.extend(languages.map(|l| ("secondary_language_codes", l.to_string())));
    fields.push(if speakers {
        ("diarize", "true".to_string())
    } else {
        ("timestamps_granularity", "none".to_string())
    });
    fields.extend(keyterms(vocabulary).into_iter().map(|t| ("keyterms", t)));
    fields
}

/// One term outside these limits would make ElevenLabs refuse the recording.
fn keyterms(words: &[String]) -> Vec<String> {
    let mut terms: Vec<String> = Vec::new();
    for word in words {
        let term = word.replace(['<', '>', '{', '}', '[', ']', '\\'], "");
        let term = term.trim();
        if !term.is_empty()
            && term.chars().count() <= 50
            && term.split_whitespace().count() <= 5
            && !terms.iter().any(|t| t == term)
        {
            terms.push(term.to_string());
        }
    }
    terms.truncate(MAX_TERMS);
    terms
}

/// ElevenLabs answers a bad key with 400 or 401, and has used 401 for a used-up
/// quota and for a key without the Speech to Text permission.
pub fn http_error(status: u16, body: &str) -> NetError {
    let v: Value = serde_json::from_str(body).unwrap_or_default();
    let detail = &v["detail"];
    let is = |names: &[&str]| {
        ["status", "code"]
            .iter()
            .any(|k| detail[k].as_str().is_some_and(|s| names.contains(&s)))
    };
    let status = if is(&["missing_permissions", "insufficient_permissions"]) {
        403
    } else if is(&["quota_exceeded", "insufficient_credits"]) {
        402
    } else if is(&["invalid_api_key"]) || detail["type"] == "authentication_error" {
        401
    } else {
        status
    };
    NetError::Http {
        status,
        provider: PROVIDER,
    }
}

/// The error names without the message, which could quote the request.
pub fn error_summary(body: &str) -> String {
    let v: Value = serde_json::from_str(body).unwrap_or_default();
    v["detail"]["status"]
        .as_str()
        .or(v["detail"]["code"].as_str())
        .unwrap_or("no details")
        .chars()
        .take(60)
        .collect()
}

pub struct Reply {
    pub text: String,
    pub seconds: f64,
    /// To remove the transcript from the account's history.
    pub id: Option<String>,
}

/// The plain text, or with two and more voices "Speaker 1: ..." lines like
/// Hlas Cloud meetings.
pub fn parse(body: &str) -> Option<Reply> {
    let v: Value = serde_json::from_str(body).ok()?;
    let text = v["text"].as_str()?;
    let mut ids: Vec<&str> = Vec::new();
    let mut turns: Vec<(usize, f64, String)> = Vec::new();
    for word in v["words"].as_array().map(Vec::as_slice).unwrap_or_default() {
        let part = word["text"].as_str().unwrap_or_default();
        match word["type"].as_str() {
            Some("audio_event") => continue,
            Some("word") => {
                let id = word["speaker_id"].as_str().unwrap_or("speaker_0");
                let speaker = ids.iter().position(|i| *i == id).unwrap_or_else(|| {
                    ids.push(id);
                    ids.len() - 1
                });
                let start = word["start"].as_f64().unwrap_or(0.0);
                let new = turns.last().is_none_or(|(last, began, said)| {
                    // A long monologue gets a new paragraph after 45 s, between sentences.
                    *last != speaker
                        || start - began > 45.0 && said.trim_end().ends_with(['.', '!', '?'])
                });
                if new {
                    turns.push((speaker, start, String::new()));
                }
            }
            _ => {}
        }
        if let Some(last) = turns.last_mut() {
            last.2.push_str(part);
        }
    }
    let text = if ids.len() > 1 {
        super::cloud::speaker_lines(turns.iter().map(|(s, _, t)| (*s as u64 + 1, t.as_str())))
    } else {
        text.trim().to_string()
    };
    Some(Reply {
        text,
        seconds: v["audio_duration_secs"].as_f64().unwrap_or(0.0),
        id: v["transcription_id"].as_str().map(str::to_string),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pairs(fields: Vec<(&str, String)>) -> Vec<String> {
        fields.iter().map(|(k, v)| format!("{k}={v}")).collect()
    }
    fn words(list: &[&str]) -> Vec<String> {
        list.iter().map(|w| w.to_string()).collect()
    }

    #[test]
    fn request_fields() {
        assert_eq!(
            pairs(fields(
                None,
                &words(&["cs", "en", "sk"]),
                &words(&["Hlas"]),
                false
            )),
            [
                "model_id=scribe_v3",
                "tag_audio_events=false",
                "language_code=cs",
                "secondary_language_codes=en",
                "secondary_language_codes=sk",
                "timestamps_granularity=none",
                "keyterms=Hlas"
            ]
        );
        let pinned = pairs(fields(Some("sk"), &words(&["cs", "sk"]), &[], true));
        assert!(pinned.contains(&"language_code=sk".to_string()));
        assert!(pinned.contains(&"diarize=true".to_string()));
        assert!(!pinned
            .iter()
            .any(|f| f.starts_with("secondary") || f.starts_with("timestamps")));
        assert!(!pairs(fields(None, &[], &[], false))
            .iter()
            .any(|f| f.contains("language")));
    }

    #[test]
    fn terms_stay_inside_the_limits() {
        let long = "x".repeat(51);
        assert_eq!(
            keyterms(&words(&[
                " Edenmakers ",
                "Edenmakers",
                "",
                "a<b>",
                "one two three four five six",
                &long
            ])),
            ["Edenmakers", "ab"]
        );
        let many: Vec<String> = (0..300).map(|i| format!("term{i}")).collect();
        assert_eq!(keyterms(&many).len(), 100);
    }

    #[test]
    fn errors_say_what_is_wrong() {
        let message = |status, kind: &str, name: &str| {
            let body = format!(
                r#"{{"detail":{{"type":"{kind}","code":"{name}","status":"{name}","message":"x"}}}}"#
            );
            http_error(status, &body).to_string()
        };
        // Real answers for a short and for an unknown key, both HTTP 400.
        assert_eq!(
            message(400, "authentication_error", "invalid_api_key"),
            "Your ElevenLabs API key was rejected. Check it in Settings."
        );
        assert!(
            message(401, "authentication_error", "missing_permissions").contains("Speech to Text")
        );
        assert!(message(401, "invalid_request", "quota_exceeded").contains("out of credit"));
        assert!(message(400, "invalid_request", "empty_file").contains("could not transcribe"));
        assert!(http_error(503, "<html>")
            .to_string()
            .contains("temporarily"));
        assert!(http_error(422, r#"{"detail":[{"msg":"x"}]}"#)
            .to_string()
            .contains("could not transcribe"));
        assert_eq!(
            error_summary(r#"{"detail":{"status":"empty_file"}}"#),
            "empty_file"
        );
    }

    #[test]
    fn words_become_speaker_lines() {
        let reply = parse(
            r#"{"text":"x","audio_duration_secs":61.5,"transcription_id":"id1","words":[
            {"text":"Ahoj.","type":"word","start":0,"speaker_id":"speaker_4"},{"text":" ","type":"spacing","speaker_id":"speaker_4"},
            {"text":"(laughs)","type":"audio_event","start":1,"speaker_id":"speaker_4"},
            {"text":"Pošlu","type":"word","start":2,"speaker_id":"speaker_1"},{"text":" ","type":"spacing"},
            {"text":"to.","type":"word","start":2.5,"speaker_id":"speaker_1"},{"text":" ","type":"spacing"},
            {"text":"Zítra.","type":"word","start":50,"speaker_id":"speaker_1"}]}"#,
        )
        .unwrap();
        assert_eq!(reply.text, "Speaker 1: Ahoj.\nSpeaker 2: Pošlu to.\nZítra.");
        assert_eq!((reply.seconds, reply.id.as_deref()), (61.5, Some("id1")));
        let one = parse(r#"{"text":" Ahoj. ","words":[{"text":"Ahoj.","type":"word"}]}"#).unwrap();
        assert_eq!((one.text.as_str(), one.id), ("Ahoj.", None));
        assert!(parse("<html>").is_none());
        assert!(parse("{}").is_none());
    }
}
