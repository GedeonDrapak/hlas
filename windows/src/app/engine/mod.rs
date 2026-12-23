//! Transcription engines and Smart text.

pub mod cloud;
pub mod elevenlabs;
pub mod gemini;
pub mod local;
pub mod model;
pub mod smart;

use super::keystore;
use crate::core::config::{Config, Engine};
use crate::core::errors::{LocalError, NetError};
use crate::core::scribe;
use crate::core::text::{self, SmartProvider};
use anyhow::Result;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Transcribes 16 kHz mono audio (already padded) with the configured engine.
pub fn transcribe(cfg: &Config, samples: &[f32], cancel: &Arc<AtomicBool>) -> Result<String> {
    let language = cfg.whisper_language();
    match cfg.engine {
        Engine::Local => {
            let prompt = text::whisper_prompt(language, &cfg.vocabulary);
            local::transcribe(
                samples,
                language,
                &cfg.preferred(),
                prompt.as_deref(),
                cancel,
                cfg.model_keep_alive_secs,
            )
        }
        Engine::Groq => {
            let key = checked_key(keystore::get_key(keystore::GROQ), "Groq", cancel)?;
            let prompt = text::vocabulary_prompt(&cfg.vocabulary);
            cloud::transcribe(
                cloud::Provider::Groq,
                &key,
                samples,
                language,
                &cfg.preferred(),
                prompt.as_deref(),
                cancel,
            )
        }
        Engine::HlasCloud => {
            let key = checked_key(
                keystore::get_key(keystore::HLAS_CLOUD),
                "Hlas Cloud",
                cancel,
            )?;
            let prompt = text::vocabulary_prompt(&cfg.vocabulary);
            cloud::transcribe(
                cloud::Provider::HlasCloud,
                &key,
                samples,
                language,
                &cfg.preferred(),
                prompt.as_deref(),
                cancel,
            )
        }
        Engine::OpenAI => {
            let key = checked_key(keystore::get_key(keystore::OPENAI), "OpenAI", cancel)?;
            let prompt = text::vocabulary_prompt(&cfg.vocabulary);
            cloud::transcribe(
                cloud::Provider::OpenAI,
                &key,
                samples,
                language,
                &cfg.preferred(),
                prompt.as_deref(),
                cancel,
            )
        }
        Engine::Gemini => {
            let key = keystore::get_key(keystore::GEMINI).ok_or(NetError::MissingKey {
                provider: crate::core::gemini::PROVIDER,
            })?;
            // A term list instead of a prompt.
            gemini::transcribe(&key, samples, language, &cfg.vocabulary, cancel)
        }
        Engine::ElevenLabs => {
            let key = checked_key(
                keystore::get_key(keystore::ELEVENLABS),
                scribe::PROVIDER,
                cancel,
            )?;
            elevenlabs::transcribe(
                &key,
                samples,
                language,
                &cfg.preferred(),
                &cfg.vocabulary,
                cancel,
            )
        }
    }
}

/// The Smart text provider and its key, if any key is configured. Gemini
/// and ElevenLabs have no Smart text of their own: with them, as with Local, Smart text uses
/// the OpenAI key, else the Groq key.
pub fn smart_provider(cfg: &Config) -> Option<(SmartProvider, String)> {
    if cfg.offline_only {
        return None;
    }
    let cloud = keystore::get_key(keystore::HLAS_CLOUD);
    let groq = keystore::get_key(keystore::GROQ);
    let openai = keystore::get_key(keystore::OPENAI);
    let provider = text::choose_smart_provider(
        cfg.engine == Engine::HlasCloud,
        cloud.is_some(),
        cfg.engine == Engine::Groq,
        groq.is_some(),
        openai.is_some(),
    )?;
    let key = match provider {
        SmartProvider::HlasCloud => cloud?,
        SmartProvider::Groq => groq?,
        SmartProvider::OpenAI => openai?,
    };
    Some((provider, key))
}

/// A transcribed file. `stopped` holds the reason when only the beginning is
/// done: an hour of finished, maybe paid, text must not go with one error.
pub struct FileText {
    pub text: String,
    pub seconds: f64,
    pub stopped: Option<anyhow::Error>,
}

/// Reuse one model across file blocks, including in Save memory mode.
pub fn transcribe_file(
    cfg: &Config,
    path: &std::path::Path,
    strictness: crate::core::decode::Strictness,
    cancel: &Arc<AtomicBool>,
) -> Result<FileText> {
    if cfg.engine == Engine::HlasCloud {
        let key = checked_key(
            keystore::get_key(keystore::HLAS_CLOUD),
            "Hlas Cloud",
            cancel,
        )?;
        if let Some((text, seconds)) =
            cloud::meeting(path, &key, cfg.whisper_language(), &cfg.vocabulary, cancel)?
        {
            return Ok(FileText {
                text,
                seconds,
                stopped: None,
            });
        }
    }
    if cfg.engine == Engine::ElevenLabs {
        let key = checked_key(
            keystore::get_key(keystore::ELEVENLABS),
            scribe::PROVIDER,
            cancel,
        )?;
        if let Some((text, seconds)) = elevenlabs::meeting(
            path,
            &key,
            cfg.whisper_language(),
            &cfg.preferred(),
            &cfg.vocabulary,
            cancel,
        )? {
            return Ok(FileText {
                text,
                seconds,
                stopped: None,
            });
        }
    }
    let mut cfg = cfg.clone();
    let unload = cfg.engine == Engine::Local && cfg.model_keep_alive_secs == 0;
    if unload {
        cfg.model_keep_alive_secs = 30;
    }
    let mut raw = String::new();
    let mut frames = 0;
    let mut done = 0;
    let result = crate::core::decode::stream_file(path, cancel, strictness, |block| {
        frames += block.len();
        let pcm = crate::core::audio::file_input(block);
        if let Some(pcm) = pcm {
            if cfg.engine == Engine::Local && !model::present() {
                model::ensure(|_| {}, cancel)?;
            }
            if cancel.load(std::sync::atomic::Ordering::SeqCst) {
                return Err(crate::core::errors::LocalError::Cancelled.into());
            }
            let part = match transcribe(&cfg, &pcm, cancel) {
                Err(e) if cfg.engine != Engine::Local && !cancel.load(Ordering::SeqCst) => {
                    log::warn!("file block failed, trying once more: {e}");
                    std::thread::sleep(std::time::Duration::from_secs(3));
                    transcribe(&cfg, &pcm, cancel)?
                }
                other => other?,
            };
            done = frames;
            if !part.trim().is_empty() {
                if !raw.is_empty() {
                    raw.push(' ');
                }
                raw.push_str(part.trim());
            }
        }
        Ok(())
    });
    if unload {
        local::unload_now();
    }
    match result {
        Err(e) if raw.is_empty() => Err(e),
        Err(e) => Ok(FileText {
            text: raw,
            seconds: done as f64 / 16000.0,
            stopped: Some(e),
        }),
        Ok(()) => Ok(FileText {
            text: raw,
            seconds: frames as f64 / 16000.0,
            stopped: None,
        }),
    }
}

/// Keyring access can wait for an unlock dialog. Check Esc after it returns.
fn checked_key(key: Option<String>, provider: &'static str, cancel: &AtomicBool) -> Result<String> {
    if cancel.load(Ordering::SeqCst) {
        return Err(LocalError::Cancelled.into());
    }
    key.ok_or_else(|| NetError::MissingKey { provider }.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancellation_after_keyring_unlock_prevents_cloud_transcription() {
        let cancel = AtomicBool::new(true);
        for key in [Some("key".into()), None] {
            let error = checked_key(key, "Groq", &cancel).unwrap_err();
            assert_eq!(
                error.downcast_ref::<LocalError>(),
                Some(&LocalError::Cancelled)
            );
        }
        cancel.store(false, Ordering::SeqCst);
        assert_eq!(
            checked_key(Some("key".into()), "Groq", &cancel).unwrap(),
            "key"
        );
        assert!(checked_key(None, "Groq", &cancel)
            .unwrap_err()
            .downcast_ref::<NetError>()
            .is_some());
    }
}
