//! Groq, OpenAI and Hlas Cloud transcription. All speak the OpenAI
//! /audio/transcriptions multipart API; only endpoint, model and key differ.

use crate::core::errors::NetError;
use crate::core::wav;
use anyhow::Result;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

#[derive(Clone, Copy)]
pub enum Provider {
    Groq,
    OpenAI,
    HlasCloud,
}

impl Provider {
    fn name(self) -> &'static str {
        match self {
            Provider::Groq => "Groq",
            Provider::OpenAI => "OpenAI",
            Provider::HlasCloud => "Hlas Cloud",
        }
    }
    fn endpoint(self) -> String {
        match self {
            Provider::Groq => "https://api.groq.com/openai/v1/audio/transcriptions".into(),
            Provider::OpenAI => "https://api.openai.com/v1/audio/transcriptions".into(),
            Provider::HlasCloud => crate::core::cloud::transcription_endpoint(),
        }
    }
    fn model(self) -> &'static str {
        match self {
            Provider::Groq => "whisper-large-v3-turbo",
            Provider::OpenAI => "gpt-transcribe",
            // The server always uses its own model.
            Provider::HlasCloud => "hlas-cloud",
        }
    }
}

/// Maps a transport error to the user-facing kind, like macOS does.
pub fn classify(err: &reqwest::Error, provider: &'static str) -> NetError {
    NetError::transport(err.is_timeout(), err.is_connect(), provider)
}

/// With several preferred languages the request runs with detection. A
/// short Czech phrase heard as Russian is sent once more pinned to the first
/// preferred language, like local Whisper limits detection to the preferred
/// set. Groq reports the detected language; for OpenAI the transcript's
/// writing system shows it.
pub fn transcribe(
    provider: Provider,
    api_key: &str,
    samples: &[f32],
    language: Option<&str>,
    preferred: &[String],
    prompt: Option<&str>,
    cancel: &AtomicBool,
) -> Result<String> {
    let detect = language.is_none() && preferred.len() > 1;
    let verbose = detect && matches!(provider, Provider::Groq);
    let (text, detected) = request(provider, api_key, samples, language, prompt, verbose)?;
    // A language Hlas does not list can never be a preferred one.
    let outside = detect
        && !matches!(provider, Provider::HlasCloud)
        && (detected.as_deref().is_some_and(|d| {
            crate::core::languages::code_from_whisper(d)
                .is_none_or(|code| !preferred.iter().any(|p| p == code))
        }) || crate::core::languages::script_mismatch(&text, preferred));
    if outside {
        if cancel.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(crate::core::errors::LocalError::Cancelled.into());
        }
        log::info!(
            "detected language is not preferred, retrying with {}",
            preferred[0]
        );
        return request(
            provider,
            api_key,
            samples,
            Some(&preferred[0]),
            prompt,
            false,
        )
        .map(|(text, _)| text);
    }
    Ok(text)
}

fn request(
    provider: Provider,
    api_key: &str,
    samples: &[f32],
    language: Option<&str>,
    prompt: Option<&str>,
    verbose: bool,
) -> Result<(String, Option<String>)> {
    let name = provider.name();
    let audio_secs = samples.len() as f64 / 16_000.0;
    let part = reqwest::blocking::multipart::Part::bytes(wav::encode(samples, 16_000))
        .file_name("audio.wav")
        .mime_str("audio/wav")?;
    let mut form = reqwest::blocking::multipart::Form::new()
        .text("model", provider.model())
        .text(
            "response_format",
            if verbose { "verbose_json" } else { "json" },
        )
        .text("temperature", "0")
        .part("file", part);
    if let Some(lang) = language {
        form = form.text("language", lang.to_string());
    }
    if let Some(prompt) = prompt {
        form = form.text("prompt", prompt.to_string());
    }

    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs_f64(
            (audio_secs * 0.3).clamp(30.0, 120.0),
        ))
        .build()?;
    let mut req = client.post(provider.endpoint()).bearer_auth(api_key);
    if matches!(provider, Provider::HlasCloud) {
        req = req.header(crate::core::cloud::DEVICE_HEADER, install_id());
    }
    let resp = req.multipart(form).send().map_err(|e| classify(&e, name))?;
    let status = resp.status();
    if !status.is_success() {
        log::warn!("{name} transcription HTTP {}", status.as_u16());
        return Err(NetError::Http {
            status: status.as_u16(),
            provider: name,
        }
        .into());
    }
    let value: serde_json::Value = resp
        .json()
        .map_err(|_| NetError::InvalidResponse { provider: name })?;
    let text = value
        .get("text")
        .and_then(|t| t.as_str())
        .ok_or(NetError::InvalidResponse { provider: name })?;
    let detected = value
        .get("language")
        .and_then(|l| l.as_str())
        .map(str::to_string);
    Ok((text.trim().to_string(), detected))
}

/// A file that stops being readable once the user cancels.
struct Upload {
    file: std::fs::File,
    cancel: std::sync::Arc<AtomicBool>,
}

impl std::io::Read for Upload {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.cancel.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(std::io::Error::other("cancelled"));
        }
        self.file.read(buf)
    }
}

/// A whole recording to Hlas Cloud in one upload, with speakers. `None` when
/// this file or server cannot do it, so the caller sends blocks instead.
pub fn meeting(
    path: &std::path::Path,
    key: &str,
    language: Option<&str>,
    vocabulary: &[String],
    cancel: &std::sync::Arc<AtomicBool>,
) -> Result<Option<(String, f64)>> {
    const MAX_BYTES: u64 = 95 * 1024 * 1024;
    let Some(mime) = crate::core::cloud::audio_type(path) else {
        return Ok(None);
    };
    let file = std::fs::File::open(path)?;
    let size = file.metadata()?.len();
    if size > MAX_BYTES {
        return Ok(None);
    }
    let options = serde_json::json!({
        "language": language,
        "terms": vocabulary,
        "seconds": crate::core::decode::duration(path).map(f64::ceil),
    });
    let upload = Upload {
        file,
        cancel: cancel.clone(),
    };
    let request = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(15))
        // Hours of audio take minutes. The server sends a space every 5 s.
        .timeout(Duration::from_secs(1800))
        .build()?
        .post(crate::core::cloud::meeting_endpoint())
        .bearer_auth(key)
        .header(crate::core::cloud::DEVICE_HEADER, install_id())
        .header("Content-Type", mime)
        .header(
            "X-Hlas-Options",
            crate::core::cloud::header_value(&options.to_string()),
        )
        .body(reqwest::blocking::Body::sized(upload, size));
    // Esc must not wait for the network. It also breaks off the upload.
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(request.send().and_then(|r| {
            let status = r.status().as_u16();
            r.text().map(|body| (status, body))
        }));
    });
    let answer = loop {
        if cancel.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(crate::core::errors::LocalError::Cancelled.into());
        }
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(answer) => break answer,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
            Err(_) => return Ok(None),
        }
    };
    let (status, body) = answer.map_err(|e| classify(&e, "Hlas Cloud"))?;
    crate::core::cloud::parse_meeting(status, &body)
}

/// Asks the server about a licence key. Blocking; call it off the UI thread.
pub fn account(key: &str) -> Result<crate::core::cloud::Status> {
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(12))
        .build()?;
    let resp = client
        .get(crate::core::cloud::account_endpoint())
        .bearer_auth(key)
        .header(crate::core::cloud::DEVICE_HEADER, install_id())
        .send()
        .map_err(|e| classify(&e, "Hlas Cloud"))?;
    let status = resp.status().as_u16();
    let body = resp.text().unwrap_or_default();
    crate::core::cloud::parse_account(status, &body).ok_or_else(|| {
        NetError::Http {
            status,
            provider: "Hlas Cloud",
        }
        .into()
    })
}

/// A one-time Stripe customer portal link for this licence, if the server
/// knows the key. Blocking; call it off the UI thread.
pub fn portal_url(key: &str) -> Option<String> {
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(12))
        .build()
        .ok()?;
    let resp = client
        .post(crate::core::cloud::portal_endpoint())
        .bearer_auth(key)
        .send()
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let v: serde_json::Value = resp.json().ok()?;
    v.get("url").and_then(|u| u.as_str()).map(str::to_string)
}

/// Checkout page for the subscription. With a trial key the server makes that
/// key the paid one, so there is nothing to paste after the payment.
/// Blocking; call it off the UI thread.
pub fn buy_url(key: Option<&str>) -> String {
    let ask = || {
        let client = reqwest::blocking::Client::builder()
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(10))
            .build()
            .ok()?;
        let mut request = client.post(crate::core::cloud::buy_endpoint()).body("{}");
        if let Some(key) = key {
            request = request.bearer_auth(key);
        }
        let resp = request.send().ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let v: serde_json::Value = resp.json().ok()?;
        v.get("url").and_then(|u| u.as_str()).map(str::to_string)
    };
    ask()
        .filter(|url| crate::core::cloud::is_stripe_page(url))
        .unwrap_or_else(|| crate::core::cloud::BUY_URL.to_string())
}

/// Random id of this install, kept in %LOCALAPPDATA%\Hlas\install-id. One free
/// trial per install, and the server's limit of 5 computers per licence.
pub fn install_id() -> String {
    use sha2::{Digest, Sha256};
    let path = crate::core::config::Config::dir().map(|d| d.join("install-id"));
    if let Ok(p) = &path {
        if let Ok(id) = std::fs::read_to_string(p) {
            let id = id.trim().to_string();
            if id.len() >= 16 {
                return id;
            }
        }
    }
    let seed = format!(
        "{:?}{}{:p}",
        std::time::SystemTime::now(),
        std::process::id(),
        &path
    );
    let digest = Sha256::digest(seed.as_bytes());
    let id = format!(
        "{}-{}",
        crate::platform::INSTALL_ID_PREFIX,
        hex(&digest[..16])
    );
    if let Ok(p) = &path {
        if let Some(dir) = p.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let _ = std::fs::write(p, &id);
    }
    id
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Starts (or returns the existing) free trial for this install. Ok((key,
/// still running)) or a message for Settings. Blocking; call it off the UI thread.
pub fn start_trial() -> std::result::Result<(String, bool), String> {
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let resp = client
        .post(crate::core::cloud::trial_endpoint())
        .json(&serde_json::json!({ "device": install_id() }))
        .send()
        .map_err(|_| "Could not reach Hlas Cloud. Check your connection.".to_string())?;
    if resp.status().as_u16() == 429 {
        return Err("Too many trials from this network today. Try again tomorrow.".into());
    }
    if !resp.status().is_success() {
        return Err("Hlas Cloud could not start a trial. Try again later.".into());
    }
    let v: serde_json::Value = resp
        .json()
        .map_err(|_| "Hlas Cloud could not start a trial. Try again later.".to_string())?;
    let key = v
        .get("key")
        .and_then(|k| k.as_str())
        .and_then(crate::core::cloud::normalize_key)
        .ok_or_else(|| "Hlas Cloud could not start a trial. Try again later.".to_string())?;
    Ok((
        key,
        v.get("active").and_then(|a| a.as_bool()).unwrap_or(false),
    ))
}

/// One cheap request (the model list) right after a key is saved, so a wrong
/// or revoked key shows up in Settings instead of at the first dictation.
/// `Ok(None)` means the provider accepted the key; `Ok(Some(_))` is a message.
pub fn check_key(engine: crate::core::config::Engine, key: &str) -> Option<String> {
    use crate::core::config::Engine;
    let (name, request) = {
        let Ok(client) = reqwest::blocking::Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(15))
            .redirect(reqwest::redirect::Policy::none())
            .build()
        else {
            return Some("Saved. Could not start the key check.".into());
        };
        match engine {
            Engine::Groq => (
                "Groq",
                client
                    .get("https://api.groq.com/openai/v1/models")
                    .bearer_auth(key),
            ),
            Engine::OpenAI => (
                "OpenAI",
                client
                    .get("https://api.openai.com/v1/models")
                    .bearer_auth(key),
            ),
            Engine::Gemini => (
                "Gemini",
                client
                    .get("https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")
                    .header("x-goog-api-key", key),
            ),
            Engine::ElevenLabs => return super::elevenlabs::check_key(key),
            Engine::Local | Engine::HlasCloud => return None,
        }
    };
    match request.send() {
        Ok(resp) if resp.status().is_success() => None,
        Ok(resp) if matches!(resp.status().as_u16(), 400 | 401 | 403) => Some(format!(
            "{name} rejected this key. Check it and save again."
        )),
        Ok(resp) => Some(format!(
            "Saved. {name} could not check the key right now (HTTP {}).",
            resp.status().as_u16()
        )),
        Err(_) => Some(format!(
            "Saved. {name} could not be reached to check the key."
        )),
    }
}
