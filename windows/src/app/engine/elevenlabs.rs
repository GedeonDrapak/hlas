//! ElevenLabs Scribe v3 with the user's own API key. A dictation goes as raw
//! PCM, which ElevenLabs handles faster than WAV. A recording goes as one
//! file, so its speakers match from start to end. Fields and parsing are in
//! `core::scribe`.
//!
//! Only `crate::core`, reqwest, log and std in here: the macOS test build
//! compiles this file as well (see main.rs), so the live test runs on a Mac.

use crate::core::errors::{LocalError, NetError};
use crate::core::scribe::{self, Reply, ENDPOINT, PROVIDER};
use crate::core::wav;
use anyhow::Result;
use reqwest::blocking::multipart::{Form, Part};
use reqwest::blocking::{Client, RequestBuilder};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

const KEY_HEADER: &str = "xi-api-key";
const WAV_HEADER: usize = 44;

/// Transcribes 16 kHz mono audio (already padded).
pub fn transcribe(
    api_key: &str,
    samples: &[f32],
    language: Option<&str>,
    preferred: &[String],
    vocabulary: &[String],
    cancel: &AtomicBool,
) -> Result<String> {
    if cancel.load(Ordering::SeqCst) {
        return Err(LocalError::Cancelled.into());
    }
    let audio_secs = samples.len() as f64 / 16_000.0;
    let pcm = wav::encode(samples, 16_000).split_off(WAV_HEADER);
    let form = form(language, preferred, vocabulary, false)
        .text("file_format", "pcm_s16le_16")
        .part("file", Part::bytes(pcm).file_name("audio.pcm"));
    let request = Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs_f64(
            (audio_secs * 0.3).clamp(30.0, 120.0),
        ))
        .build()?
        .post(ENDPOINT)
        .multipart(form);
    finish(api_key, answer(api_key, request)).map(|reply| reply.text)
}

/// A whole recording in one upload, with speakers. `None` when ElevenLabs does
/// not take this kind of file, so the caller sends decoded blocks instead.
pub fn meeting(
    path: &Path,
    api_key: &str,
    language: Option<&str>,
    preferred: &[String],
    vocabulary: &[String],
    cancel: &Arc<AtomicBool>,
) -> Result<Option<(String, f64)>> {
    let Some(mime) = crate::core::cloud::audio_type(path) else {
        return Ok(None);
    };
    let file = std::fs::File::open(path)?;
    let size = file.metadata()?.len();
    let upload = Upload {
        file,
        cancel: cancel.clone(),
    };
    let part = Part::reader_with_length(upload, size)
        .file_name("audio")
        .mime_str(mime)?;
    let request = Client::builder()
        .connect_timeout(Duration::from_secs(15))
        // Hours of audio take minutes, and nothing arrives before the end.
        .timeout(Duration::from_secs(3600))
        .build()?
        .post(ENDPOINT)
        .multipart(form(language, preferred, vocabulary, true).part("file", part));
    // Esc must not wait for the network. It also breaks off the upload.
    let (tx, rx) = std::sync::mpsc::channel();
    let key = api_key.to_string();
    std::thread::spawn(move || {
        // Finish here: a cancelled recording is removed from the history too.
        let _ = tx.send(finish(&key, answer(&key, request)));
    });
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(LocalError::Cancelled.into());
        }
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(reply) => {
                let reply = reply?;
                let seconds = if reply.seconds > 0.0 {
                    reply.seconds
                } else {
                    crate::core::decode::duration(path).unwrap_or(0.0)
                };
                return Ok(Some((reply.text, seconds)));
            }
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
            Err(_) => return Err(NetError::Unavailable { provider: PROVIDER }.into()),
        }
    }
}

/// Whether ElevenLabs takes this key for transcription: an empty file is
/// refused only after the key and its permissions passed. Costs nothing.
/// `None` means it does, otherwise a message for Settings.
pub fn check_key(key: &str) -> Option<String> {
    let request = Client::builder()
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(15))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map(|client| {
            client.post(ENDPOINT).multipart(
                form(None, &[], &[], false)
                    .part("file", Part::bytes(Vec::new()).file_name("audio.wav")),
            )
        });
    let error = match request.map(|r| answer(key, r)) {
        Ok(Ok(_)) => return None,
        Ok(Err(e)) => e,
        Err(_) => return Some("Saved. Could not start the key check.".into()),
    };
    match error {
        NetError::Http { status: 401, .. } => Some(format!(
            "{PROVIDER} rejected this key. Check it and save again."
        )),
        NetError::Http { status: 402, .. } | NetError::Http { status: 403, .. } => {
            Some(format!("Saved. {error}"))
        }
        NetError::Http { status, .. } if status >= 429 => Some(format!(
            "Saved. {PROVIDER} could not check the key right now (HTTP {status})."
        )),
        NetError::Http { .. } => None,
        _ => Some(format!(
            "Saved. {PROVIDER} could not be reached to check the key."
        )),
    }
}

fn form(
    language: Option<&str>,
    preferred: &[String],
    vocabulary: &[String],
    speakers: bool,
) -> Form {
    scribe::fields(language, preferred, vocabulary, speakers)
        .into_iter()
        .fold(Form::new(), |form, (name, value)| form.text(name, value))
}

fn answer(api_key: &str, request: RequestBuilder) -> std::result::Result<String, NetError> {
    let transport =
        |e: reqwest::Error| NetError::transport(e.is_timeout(), e.is_connect(), PROVIDER);
    let response = request
        .header(KEY_HEADER, api_key)
        .send()
        .map_err(transport)?;
    let status = response.status().as_u16();
    let body = response.text().map_err(transport)?;
    if (200..300).contains(&status) {
        return Ok(body);
    }
    log::warn!("ElevenLabs HTTP {status}: {}", scribe::error_summary(&body));
    Err(scribe::http_error(status, &body))
}

fn finish(api_key: &str, answer: std::result::Result<String, NetError>) -> Result<Reply> {
    let reply = scribe::parse(&answer?).ok_or(NetError::InvalidResponse { provider: PROVIDER })?;
    if let Some(id) = reply.id.clone() {
        let key = api_key.to_string();
        // The text never waits for this.
        std::thread::spawn(move || delete(&key, &id));
    }
    Ok(reply)
}

/// ElevenLabs keeps finished transcripts in the account's history. Best
/// effort: a key without that right leaves them there.
fn delete(api_key: &str, id: &str) -> bool {
    let sent = Client::builder()
        .timeout(Duration::from_secs(15))
        .build()
        .and_then(|client| {
            client
                .delete(format!("{ENDPOINT}/transcripts/{id}"))
                .header(KEY_HEADER, api_key)
                .send()
        });
    let deleted = sent.is_ok_and(|r| r.status().is_success());
    if !deleted {
        log::warn!("ElevenLabs transcript stays in the account history");
    }
    deleted
}

/// A file that stops being readable once the user cancels.
struct Upload {
    file: std::fs::File,
    cancel: Arc<AtomicBool>,
}

impl std::io::Read for Upload {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.cancel.load(Ordering::SeqCst) {
            return Err(std::io::Error::other("cancelled"));
        }
        self.file.read(buf)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cancelled_dictation_sends_nothing() {
        let cancel = AtomicBool::new(true);
        let err = transcribe("unused", &[0.0; 16_000], None, &[], &[], &cancel).unwrap_err();
        assert_eq!(
            err.downcast_ref::<LocalError>(),
            Some(&LocalError::Cancelled)
        );
    }

    /// Calls the real API. Run with `HLAS_LIVE_ELEVENLABS=1`,
    /// `ELEVENLABS_API_KEY` and, for the speakers, `HLAS_TEST_MEETING` (a
    /// recording with two voices). Costs well under a cent.
    #[test]
    fn live_dictation_meeting_and_key_check() {
        if std::env::var("HLAS_LIVE_ELEVENLABS").as_deref() != Ok("1") {
            return;
        }
        let key = std::env::var("ELEVENLABS_API_KEY").expect("ELEVENLABS_API_KEY");
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/czech-48k.wav");
        let cancel = Arc::new(AtomicBool::new(false));
        let samples = crate::core::decode::decode_file(&fixture, &cancel).unwrap();
        let prepared = crate::core::audio::padded(&samples).unwrap();
        let preferred = vec!["cs".to_string(), "en".to_string()];
        let vocabulary = vec!["Hlas".to_string(), "a<b>".to_string()];

        let began = std::time::Instant::now();
        let text = transcribe(&key, &prepared, None, &preferred, &vocabulary, &cancel).unwrap();
        println!("dictation ({} ms): {text}", began.elapsed().as_millis());
        assert!(text.contains("Petrovi"), "{text}");
        let silence = transcribe(&key, &[0.0; 32_000], None, &preferred, &[], &cancel).unwrap();
        assert_eq!(silence, "");

        if let Ok(file) = std::env::var("HLAS_TEST_MEETING") {
            let (text, seconds) = meeting(
                Path::new(&file),
                &key,
                None,
                &preferred,
                &vocabulary,
                &cancel,
            )
            .unwrap()
            .unwrap();
            println!("meeting {seconds} s:\n{text}");
            assert!(text.contains("Speaker 1: ") && text.contains("Speaker 2: "));
            assert!(seconds > 1.0);
        }
        assert_eq!(check_key(&key), None);
        let unknown = format!("sk_{}", "0".repeat(48));
        assert!(check_key(&unknown).unwrap().contains("rejected"));
        assert!(!delete(&unknown, "missing"));
    }
}
