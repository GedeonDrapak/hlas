//! Hlas Cloud: the paid engine. The app sends audio with a licence key as
//! bearer token to our server, which checks the Stripe subscription and
//! forwards to Gemini Transcribe (Groq as backup). Same protocol and key format
//! as Hlas for macOS.

/// Base URL of the Hlas Cloud server.
pub const BASE_URL: &str = "https://api.hlas.dev";
/// Checkout for the yearly subscription when the server cannot be asked first.
pub const BUY_URL: &str = "https://api.hlas.dev/buy";
/// Stripe customer portal sign-in, used when the key is missing or unknown.
pub const PORTAL_LOGIN_URL: &str = "https://billing.stripe.com/p/login/5kQ8wIdAe58W1YB1zI3Je00";

pub fn transcription_endpoint() -> String {
    format!("{BASE_URL}/v1/audio/transcriptions")
}
pub fn chat_endpoint() -> String {
    format!("{BASE_URL}/v1/chat/completions")
}
pub fn account_endpoint() -> String {
    format!("{BASE_URL}/v1/account")
}
pub fn portal_endpoint() -> String {
    format!("{BASE_URL}/v1/portal")
}
pub fn buy_endpoint() -> String {
    format!("{BASE_URL}/v1/buy")
}
/// Only Stripe's own pages are opened from a server answer.
pub fn is_stripe_page(url: &str) -> bool {
    ["checkout", "buy", "billing"]
        .iter()
        .any(|host| url.starts_with(&format!("https://{host}.stripe.com/")))
}
pub fn trial_endpoint() -> String {
    format!("{BASE_URL}/v1/trial")
}

/// Whole recordings (imported files), transcribed with speakers.
pub fn meeting_endpoint() -> String {
    format!("{BASE_URL}/v1/meetings")
}

/// Percent-encodes a value for a header: vocabulary has diacritics.
pub fn header_value(text: &str) -> String {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// The type of a recording a provider takes as it is, by its extension.
pub fn audio_type(path: &std::path::Path) -> Option<&'static str> {
    let extension = path.extension()?.to_string_lossy().to_ascii_lowercase();
    Some(match extension.as_str() {
        "m4a" | "mp4" => "audio/mp4",
        "aac" => "audio/aac",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "flac" => "audio/flac",
        "ogg" => "audio/ogg",
        _ => return None,
    })
}

/// One line per turn, with the speaker named where it changes.
pub fn speaker_lines<'a>(turns: impl Iterator<Item = (u64, &'a str)>) -> String {
    let mut out = String::new();
    let mut last = 0;
    for (speaker, text) in turns {
        if !out.is_empty() {
            out.push('\n');
        }
        if speaker != last {
            out.push_str(&format!("Speaker {speaker}: "));
            last = speaker;
        }
        out.push_str(text.trim());
    }
    out
}

/// The answer of `POST /v1/meetings`: text with speakers and its length.
/// `None` means this server or file cannot do it and blocks should be sent.
/// A late failure comes with status 200 and an `error` object.
pub fn parse_meeting(status: u16, body: &str) -> anyhow::Result<Option<(String, f64)>> {
    let v: serde_json::Value = serde_json::from_str(body.trim()).unwrap_or_default();
    match (status, v["error"]["code"].as_str()) {
        (_, Some("meeting_limit")) => Err(super::errors::NetError::MeetingHours.into()),
        (200, None) => Ok(v["text"].as_str().map(|text| {
            let turns = v["turns"].as_array().map(Vec::as_slice).unwrap_or_default();
            let text = if turns.is_empty() {
                text.trim().to_string()
            } else {
                speaker_lines(turns.iter().map(|turn| {
                    (
                        turn["speaker"].as_u64().unwrap_or(1),
                        turn["text"].as_str().unwrap_or_default(),
                    )
                }))
            };
            (text, v["duration"].as_f64().unwrap_or(0.0))
        })),
        (200 | 404 | 413 | 415 | 500..=599, _) => Ok(None),
        _ => Err(super::errors::NetError::Http {
            status,
            provider: "Hlas Cloud",
        }
        .into()),
    }
}

/// Header with the install id on every Hlas Cloud request (trial, 5-computer limit).
pub const DEVICE_HEADER: &str = "X-Hlas-Device";

/// Canonical key form `hlas_XXXXX-XXXXX-XXXXX-XXXXX-XXXXX` (Crockford base32).
/// Accepts pasted keys with spaces, lower case or a missing prefix, exactly like
/// the server's normalizeLicenseKey. None when it cannot be a key.
pub fn normalize_key(input: &str) -> Option<String> {
    let raw = input.trim();
    let body = raw
        .strip_prefix("hlas_")
        .or_else(|| raw.strip_prefix("HLAS_"))
        .unwrap_or(raw);
    let chars: String = body
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .map(|c| c.to_ascii_uppercase())
        .collect();
    if chars.len() != 25 {
        return None;
    }
    let groups: Vec<&str> = (0..5).map(|i| &chars[i * 5..i * 5 + 5]).collect();
    Some(format!("hlas_{}", groups.join("-")))
}

/// The key inside an activation link `hlas://activate?key=...`, as opened by
/// the welcome page after payment.
/// Last 5 characters of a licence key, enough to tell two keys apart.
pub fn key_hint(key: &str) -> String {
    let chars: Vec<char> = key.chars().filter(|c| c.is_ascii_alphanumeric()).collect();
    let tail: String = chars[chars.len().saturating_sub(5)..].iter().collect();
    format!("...{tail}")
}

/// Any web page can open `hlas://activate?key=...`, and the browser's "Open
/// Hlas?" prompt is easy to click through. So a link never changes anything
/// silently: this returns the question to ask before storing `new_key` and
/// switching to Hlas Cloud, or None when the link changes nothing (the same
/// key is stored and Hlas Cloud is already the engine).
pub fn activation_question(
    new_key: &str,
    stored: Option<&str>,
    cloud_selected: bool,
) -> Option<String> {
    let new_hint = key_hint(new_key);
    match stored.map(str::trim).filter(|s| !s.is_empty()) {
        Some(old) if normalize_key(old).as_deref() == Some(new_key) => (!cloud_selected).then(|| {
            format!(
                "Switch dictation to Hlas Cloud (licence {new_hint})?\n\n\
                 Your audio will be sent to Hlas Cloud for transcription instead of your current engine."
            )
        }),
        Some(old) => Some(format!(
            "Replace your Hlas Cloud licence {} with {new_hint} and use Hlas Cloud for dictation?\n\n\
             Only continue if you just bought or received this licence.",
            key_hint(old)
        )),
        None => Some(format!(
            "Activate Hlas Cloud with licence {new_hint}?\n\n\
             Dictation will then be sent to Hlas Cloud instead of your current engine. \
             Only continue if you just bought or received this licence."
        )),
    }
}

pub fn key_from_activation_url(url: &str) -> Option<String> {
    let rest = url.trim().strip_prefix("hlas://")?;
    let (path, query) = rest.split_once('?')?;
    if path.trim_end_matches('/') != "activate" {
        return None;
    }
    query
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .find(|(k, _)| *k == "key")
        .and_then(|(_, v)| normalize_key(&percent_decode(v)))
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(if bytes[i] == b'+' { b' ' } else { bytes[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// What the server says about a licence key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Status {
    /// Subscription active until `period_end` (Unix seconds), if known.
    Active {
        email: Option<String>,
        period_end: Option<i64>,
    },
    /// Known key, but the subscription is not active (cancelled, unpaid).
    Inactive { email: Option<String> },
    /// Free trial running until `ends` (Unix seconds).
    Trial { ends: Option<i64> },
    /// Free trial is over.
    TrialEnded,
    /// The server does not know this key.
    Unknown,
}

/// Parses `GET /v1/account`: 200 with `{email, active, period_end}`, 401 for an unknown key.
pub fn parse_account(http_status: u16, body: &str) -> Option<Status> {
    if http_status == 401 {
        return Some(Status::Unknown);
    }
    if http_status != 200 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_str(body).ok()?;
    let email = v.get("email").and_then(|e| e.as_str()).map(str::to_string);
    let active = v.get("active").and_then(|a| a.as_bool()).unwrap_or(false);
    if v.get("trial").and_then(|t| t.as_bool()).unwrap_or(false) {
        return Some(if active {
            Status::Trial {
                ends: v.get("period_end").and_then(|p| p.as_i64()),
            }
        } else {
            Status::TrialEnded
        });
    }
    if v.get("active").and_then(|a| a.as_bool()).unwrap_or(false) {
        Some(Status::Active {
            email,
            period_end: v.get("period_end").and_then(|p| p.as_i64()),
        })
    } else {
        Some(Status::Inactive { email })
    }
}

/// One line for Settings.
pub fn describe(status: &Status) -> String {
    match status {
        Status::Active { email, period_end } => {
            let until = period_end
                .and_then(|p| chrono::DateTime::from_timestamp(p, 0))
                .map(|d| format!(" until {}", d.format("%-d %b %Y")))
                .unwrap_or_default();
            match email {
                Some(e) => format!("Active{until}. {e}"),
                None => format!("Active{until}."),
            }
        }
        Status::Inactive { .. } => "Subscription not active. Renew it to keep dictating.".into(),
        Status::Trial { ends } => {
            let until = ends
                .and_then(|p| chrono::DateTime::from_timestamp(p, 0))
                .map(|d| format!(" until {}", d.format("%-d %b %Y")))
                .unwrap_or_default();
            format!("Active: free trial{until}, 30 minutes a day.")
        }
        Status::TrialEnded => "Your free trial has ended. Get Hlas Cloud to keep dictating.".into(),
        Status::Unknown => "This licence key was not recognised.".into(),
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn meeting_answers() {
        let body = r#"    {"text":"Ahoj.\nPošlu to.","duration":61.5,"language":"ces","turns":[
            {"speaker":1,"start":0,"text":"Ahoj."},{"speaker":2,"start":2,"text":"Pošlu to."},{"speaker":2,"start":50,"text":"Zítra."}]}"#;
        let (text, seconds) = super::parse_meeting(200, body).unwrap().unwrap();
        assert_eq!(text, "Speaker 1: Ahoj.\nSpeaker 2: Pošlu to.\nZítra.");
        assert_eq!(seconds, 61.5);
        let one = super::parse_meeting(200, r#"{"text":" Ahoj. ","duration":2,"turns":[]}"#);
        assert_eq!(one.unwrap().unwrap().0, "Ahoj.");
        // A server without meetings, or an outage: send blocks instead.
        let late = r#"  {"error":{"code":"upstream_error","message":"x"}}"#;
        assert!(super::parse_meeting(200, late).unwrap().is_none());
        assert!(super::parse_meeting(404, "").unwrap().is_none());
        let hours = r#"{"error":{"code":"meeting_limit","message":"x"}}"#;
        assert!(super::parse_meeting(429, hours).is_err());
        assert!(super::parse_meeting(401, "{}").is_err());
        assert_eq!(super::header_value("Ř a"), "%C5%98%20a");
    }

    #[test]
    fn activation_always_asks_unless_nothing_changes() {
        let key = "hlas_ABCDE-FGHIJ-KLMNO-PQRST-UVWXY";
        let other = "hlas_00000-11111-22222-33333-44444";
        let fresh = super::activation_question(key, None, false).unwrap();
        assert!(fresh.contains("...UVWXY"), "{fresh}");
        let replace = super::activation_question(key, Some(other), true).unwrap();
        assert!(
            replace.contains("...44444") && replace.contains("...UVWXY"),
            "{replace}"
        );
        assert!(super::activation_question(key, Some(key), false)
            .unwrap()
            .starts_with("Switch dictation"));
        assert_eq!(super::activation_question(key, Some(key), true), None);
        assert_eq!(super::key_hint(key), "...UVWXY");
    }

    use super::*;

    #[test]
    fn normalizes_pasted_keys() {
        let want = "hlas_ABCDE-FGH12-34567-89ABC-DEFGH";
        assert_eq!(
            normalize_key("hlas_ABCDE-FGH12-34567-89ABC-DEFGH").as_deref(),
            Some(want)
        );
        assert_eq!(
            normalize_key("  abcde fgh12 34567 89abc defgh ").as_deref(),
            Some(want)
        );
        assert_eq!(normalize_key("hlas_short"), None);
        assert_eq!(normalize_key(""), None);
    }

    #[test]
    fn reads_activation_links() {
        let want = Some("hlas_ABCDE-FGH12-34567-89ABC-DEFGH".to_string());
        assert_eq!(
            key_from_activation_url("hlas://activate?key=hlas_ABCDE-FGH12-34567-89ABC-DEFGH"),
            want
        );
        assert_eq!(
            key_from_activation_url(
                "hlas://activate/?src=web&key=hlas%5FABCDE-FGH12-34567-89ABC-DEFGH"
            ),
            want
        );
        assert_eq!(
            key_from_activation_url("hlas://other?key=hlas_ABCDE-FGH12-34567-89ABC-DEFGH"),
            None
        );
        assert_eq!(key_from_activation_url("https://example.com"), None);
    }

    #[test]
    fn parses_account_status() {
        assert_eq!(parse_account(401, ""), Some(Status::Unknown));
        assert_eq!(parse_account(500, ""), None);
        assert_eq!(
            parse_account(
                200,
                r#"{"email":"a@b.cz","active":true,"period_end":1800000000}"#
            ),
            Some(Status::Active {
                email: Some("a@b.cz".into()),
                period_end: Some(1800000000)
            })
        );
        assert_eq!(
            parse_account(200, r#"{"email":null,"active":false,"period_end":null}"#),
            Some(Status::Inactive { email: None })
        );
        assert!(describe(&Status::Active {
            email: None,
            period_end: Some(1800000000)
        })
        .starts_with("Active until 15 Jan 2027"));
        assert_eq!(
            parse_account(
                200,
                r#"{"email":null,"active":true,"period_end":1800000000,"trial":true}"#
            ),
            Some(Status::Trial {
                ends: Some(1800000000)
            })
        );
        assert_eq!(
            parse_account(
                200,
                r#"{"email":null,"active":false,"period_end":1,"trial":true}"#
            ),
            Some(Status::TrialEnded)
        );
    }

    #[test]
    fn only_stripe_pages_open_from_an_answer() {
        assert!(is_stripe_page("https://checkout.stripe.com/c/pay/cs_1"));
        assert!(is_stripe_page("https://billing.stripe.com/p/session/x"));
        for url in [
            "http://checkout.stripe.com/x",
            "https://checkout.stripe.com.evil.test/x",
            "https://evil.test/https://buy.stripe.com/",
            "file:///tmp/x",
        ] {
            assert!(!is_stripe_page(url), "{url}");
        }
    }
}
