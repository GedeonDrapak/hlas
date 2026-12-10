//! Gemini Transcribe 1 (Google) with the user's own API key. Audio up to
//! 14 MB of WAV goes inline; longer recordings go through the Files API:
//! uploaded, used once and deleted. Request bodies and response parsing are
//! in `core::gemini`.
//!
//! Only `crate::core`, reqwest, log and std in here: the macOS test build
//! compiles this file as well (see main.rs), so the live test runs on a Mac.

use crate::core::errors::{LocalError, NetError};
use crate::core::gemini::{self, Audio, FileState, PROVIDER};
use crate::core::wav;
use anyhow::Result;
use reqwest::blocking::{Client, RequestBuilder};
use serde_json::Value;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const KEY_HEADER: &str = "x-goog-api-key";

/// Transcribes 16 kHz mono audio (already padded). `vocabulary` is the
/// user's word list, sent as custom vocabulary terms.
pub fn transcribe(
    api_key: &str,
    samples: &[f32],
    language: Option<&str>,
    vocabulary: &[String],
    cancel: &AtomicBool,
) -> Result<String> {
    transcribe_with(
        api_key,
        samples,
        language,
        vocabulary,
        cancel,
        gemini::INLINE_LIMIT,
    )
    .map(|(text, _)| text)
}

/// Whether an uploaded file was deleted afterwards (for the live test).
#[derive(Debug, PartialEq, Eq)]
enum Upload {
    None,
    Deleted,
    Kept,
}

fn transcribe_with(
    api_key: &str,
    samples: &[f32],
    language: Option<&str>,
    vocabulary: &[String],
    cancel: &AtomicBool,
    inline_limit: usize,
) -> Result<(String, Upload)> {
    // Same budget as the other cloud engines, scaled to the audio length.
    let audio_secs = samples.len() as f64 / 16_000.0;
    let client = Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs_f64(
            (audio_secs * 0.3).clamp(30.0, 120.0),
        ))
        .build()?;
    let wav = wav::encode(samples, 16_000);
    let terms = gemini::vocabulary_terms(vocabulary);
    stop_if(cancel)?;

    if gemini::use_inline(wav.len(), inline_limit) {
        let body = gemini::request_body(Audio::Inline(&wav), language, &terms);
        drop(wav);
        return Ok((interact(&client, api_key, &body)?, Upload::None));
    }

    let file = upload(&client, api_key, wav)?;
    // From here on every way out deletes the file: error, cancel or success.
    let result = use_file(&client, api_key, file.clone(), language, &terms, cancel);
    let upload = if delete(api_key, &file.name) {
        Upload::Deleted
    } else {
        Upload::Kept
    };
    result.map(|text| (text, upload))
}

/// Waits until Google has processed the upload, then transcribes it.
fn use_file(
    client: &Client,
    api_key: &str,
    mut file: gemini::File,
    language: Option<&str>,
    terms: &[String],
    cancel: &AtomicBool,
) -> Result<String> {
    let mut attempts = 0;
    while file.state == FileState::Processing {
        stop_if(cancel)?;
        if attempts == gemini::POLL_ATTEMPTS {
            return Err(NetError::TimedOut { provider: PROVIDER }.into());
        }
        attempts += 1;
        std::thread::sleep(Duration::from_millis(gemini::POLL_INTERVAL_MS));
        let polled = send(client.get(gemini::file_url(&file.name)), api_key)?;
        file =
            gemini::parse_file(&polled).ok_or(NetError::InvalidResponse { provider: PROVIDER })?;
    }
    if file.state == FileState::Failed {
        log::warn!("Gemini could not process the uploaded audio");
        return Err(NetError::Http {
            status: 502,
            provider: PROVIDER,
        }
        .into());
    }
    stop_if(cancel)?;
    let body = gemini::request_body(Audio::Uri(&file.uri), language, terms);
    interact(client, api_key, &body)
}

fn interact(client: &Client, api_key: &str, body: &Value) -> Result<String> {
    let response = send(client.post(gemini::interactions_url()).json(body), api_key)?;
    let text =
        gemini::transcript(&response).ok_or(NetError::InvalidResponse { provider: PROVIDER })?;
    Ok(text)
}

/// Uploads the WAV in one request ("raw" protocol).
fn upload(client: &Client, api_key: &str, wav: Vec<u8>) -> Result<gemini::File> {
    let request = client
        .post(gemini::upload_url())
        .header("Content-Type", "audio/wav")
        .header("X-Goog-Upload-Protocol", "raw")
        .body(wav);
    let response = send(request, api_key)?;
    Ok(gemini::parse_file(&response).ok_or(NetError::InvalidResponse { provider: PROVIDER })?)
}

/// Best effort: a file left behind expires at Google after 48 hours, so a
/// failed delete never fails the dictation. True when it was deleted.
fn delete(api_key: &str, name: &str) -> bool {
    let client = match Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(10))
        .build()
    {
        Ok(client) => client,
        Err(e) => {
            log::warn!("Gemini file delete skipped: {e}");
            return false;
        }
    };
    match client
        .delete(gemini::file_url(name))
        .header(KEY_HEADER, api_key)
        .send()
    {
        Ok(response) if response.status().is_success() => true,
        Ok(response) => {
            log::warn!("Gemini file delete HTTP {}", response.status().as_u16());
            false
        }
        Err(e) => {
            log::warn!("Gemini file delete failed: {}", without_url(&e));
            false
        }
    }
}

/// Sends a request with the key header and returns the JSON body, or the
/// user-facing error for the status.
fn send(request: RequestBuilder, api_key: &str) -> Result<Value> {
    let response = request
        .header(KEY_HEADER, api_key)
        .send()
        .map_err(|e| transport(&e))?;
    let status = response.status().as_u16();
    let body = response.text().map_err(|e| transport(&e))?;
    if !(200..300).contains(&status) {
        log::warn!("Gemini HTTP {status}: {}", gemini::error_summary(&body));
        return Err(gemini::http_error(status, &body).into());
    }
    Ok(
        serde_json::from_str(&body)
            .map_err(|_| NetError::InvalidResponse { provider: PROVIDER })?,
    )
}

fn transport(err: &reqwest::Error) -> NetError {
    log::warn!("Gemini request failed: {}", without_url(err));
    NetError::transport(err.is_timeout(), err.is_connect(), PROVIDER)
}

/// The URL never holds the key (it goes in a header), but keep logs short.
fn without_url(err: &reqwest::Error) -> String {
    let mut err = err.to_string();
    if let Some(at) = err.find(" for url (") {
        err.truncate(at);
    }
    err
}

fn stop_if(cancel: &AtomicBool) -> Result<()> {
    if cancel.load(Ordering::SeqCst) {
        Err(LocalError::Cancelled.into())
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn a_cancelled_dictation_sends_nothing() {
        let cancel = AtomicBool::new(true);
        let err = transcribe("unused", &[0.0; 16_000], Some("cs"), &[], &cancel).unwrap_err();
        assert_eq!(
            err.downcast_ref::<LocalError>(),
            Some(&LocalError::Cancelled)
        );
    }

    /// Calls the real API. Run with `HLAS_LIVE_GEMINI=1` and `GEMINI_API_KEY`
    /// set; costs well under a cent.
    #[test]
    fn live_czech_inline_and_through_the_files_api() {
        if std::env::var("HLAS_LIVE_GEMINI").as_deref() != Ok("1") {
            return;
        }
        let key = std::env::var("GEMINI_API_KEY").expect("GEMINI_API_KEY for the live test");
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/czech-48k.wav");
        let cancel = AtomicBool::new(false);
        let samples = crate::core::decode::decode_file(&fixture, &cancel).unwrap();
        let prepared = crate::core::audio::padded(&samples).unwrap();
        // "Petrovi" stays out of the vocabulary, so the model has to hear it.
        let vocabulary = vec!["Hlas".to_string(), " Edenmakers ".to_string()];

        let began = std::time::Instant::now();
        let (text, upload) = transcribe_with(
            &key,
            &prepared,
            Some("cs"),
            &vocabulary,
            &cancel,
            gemini::INLINE_LIMIT,
        )
        .unwrap();
        println!("inline ({} ms): {text}", began.elapsed().as_millis());
        assert_eq!(upload, Upload::None);
        assert!(text.contains("Petrovi"), "{text}");

        let began = std::time::Instant::now();
        let (text, upload) =
            transcribe_with(&key, &prepared, None, &vocabulary, &cancel, 0).unwrap();
        println!("Files API ({} ms): {text}", began.elapsed().as_millis());
        assert_eq!(upload, Upload::Deleted, "the uploaded audio is deleted");
        assert!(text.contains("Petrovi"), "{text}");

        let silence = vec![0.0; 32_000];
        let (text, upload) = transcribe_with(
            &key,
            &silence,
            Some("cs"),
            &[],
            &cancel,
            gemini::INLINE_LIMIT,
        )
        .unwrap();
        println!("silence: {text:?}");
        assert_eq!((text.as_str(), upload), ("", Upload::None));

        let err = transcribe("not-a-real-key", &prepared, Some("cs"), &[], &cancel).unwrap_err();
        println!("invalid key: {}", crate::core::errors::user_message(&err));
        assert_eq!(
            err.downcast_ref::<NetError>(),
            Some(&NetError::Http {
                status: 401,
                provider: PROVIDER
            })
        );
    }
}
