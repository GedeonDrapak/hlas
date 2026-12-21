//! Process-wide state shared by the coordinator, tray and windows: the
//! config, dictation history and the last result.

use crate::core::config::{Config, OutputMode};
use crate::core::history::{History, NewEntry};
use once_cell::sync::OnceCell;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

pub struct AppState {
    config: Mutex<Config>,
    history: Mutex<History>,
    last: Mutex<Option<LastResult>>,
    generation: AtomicU64,
}

#[derive(Debug, Clone)]
pub struct LastResult {
    pub text: String,
    pub raw: String,
}

static STATE: OnceCell<AppState> = OnceCell::new();

fn state() -> &'static AppState {
    STATE.get().expect("state::init must run first")
}

pub fn now_unix() -> i64 {
    chrono::Utc::now().timestamp()
}

pub fn init(config: Config) {
    super::engine::model::select(config.large_model);
    let path = Config::dir()
        .map(|d| d.join("history.json"))
        .unwrap_or_else(|_| "history.json".into());
    let mut history = History::load(&path);
    history.prune(config.history_retention_days, now_unix());
    let _ = STATE.set(AppState {
        config: Mutex::new(config),
        history: Mutex::new(history),
        last: Mutex::new(None),
        generation: AtomicU64::new(1),
    });
}

pub fn config() -> Config {
    state().config.lock().unwrap().clone()
}

/// Changes the config, saves it and lets the tray, hotkey and windows react.
pub fn update_config(f: impl FnOnce(&mut Config)) {
    let vk = {
        let mut cfg = state().config.lock().unwrap();
        f(&mut cfg);
        super::engine::model::select(cfg.large_model);
        if let Err(e) = cfg.save() {
            log::error!("config save failed: {e}");
        }
        cfg.hotkey_vk
    };
    crate::platform::hotkey::set_watch_vk(vk);
    state().generation.fetch_add(1, Ordering::SeqCst);
}

/// Increments whenever config or history changed; the tray and windows poll it.
pub fn generation() -> u64 {
    state().generation.load(Ordering::SeqCst)
}

pub fn bump() {
    state().generation.fetch_add(1, Ordering::SeqCst);
}

pub fn add_history(
    session: &Config,
    text: &str,
    raw: &str,
    mode: OutputMode,
    duration: Option<f64>,
) -> Option<u64> {
    state().save_transcript(session, text, raw, mode, duration)
}

impl AppState {
    /// Match with_history's lock order. Check both privacy choices immediately
    /// before insertion and keep the current setting stable through the write.
    fn save_transcript(
        &self,
        session: &Config,
        text: &str,
        raw: &str,
        mode: OutputMode,
        duration: Option<f64>,
    ) -> Option<u64> {
        if !session.history_enabled {
            return None;
        }
        let mut history = self.history.lock().unwrap();
        let current = self.config.lock().unwrap();
        if !current.history_enabled {
            return None;
        }
        let id = history.add(
            NewEntry {
                text,
                raw: Some(raw),
                mode,
                engine: Some(session.engine.id()),
                duration,
            },
            now_unix(),
            current.history_retention_days,
        );
        if let Err(e) = history.save() {
            log::error!("history write failed: {e}");
        }
        self.generation.fetch_add(1, Ordering::SeqCst);
        Some(id)
    }
}

pub fn update_history(id: u64, text: &str, mode: OutputMode) {
    {
        let mut h = state().history.lock().unwrap();
        h.update(id, text, mode);
        if let Err(e) = h.save() {
            log::error!("history write failed: {e}");
        }
    }
    bump();
}

pub fn with_history<R>(f: impl FnOnce(&mut History) -> R) -> R {
    let mut h = state().history.lock().unwrap();
    let cfg = config();
    h.prune(cfg.history_retention_days, now_unix());
    f(&mut h)
}

/// Removes one dictation, also from the file on disk.
pub fn delete_history(id: u64) {
    {
        let mut history = state().history.lock().unwrap();
        history.remove(id);
        if let Err(e) = history.save() {
            log::error!("history write failed: {e}");
        }
    }
    bump();
}

pub fn clear_history() {
    state().history.lock().unwrap().clear();
    bump();
}

pub fn set_last(text: &str, raw: &str) {
    *state().last.lock().unwrap() = Some(LastResult {
        text: text.to_string(),
        raw: raw.to_string(),
    });
    bump();
}

pub fn last() -> Option<LastResult> {
    state().last.lock().unwrap().clone()
}

/// Apply only edits made since this settings form was loaded or last saved.
/// Both snapshots describe widget values, including their UI normalization.
pub fn apply_settings_changes(current: &mut Config, baseline: &Config, edited: &Config) {
    macro_rules! changed {
        ($($field:ident),+ $(,)?) => {
            $(if edited.$field != baseline.$field {
                current.$field.clone_from(&edited.$field);
            })+
        };
    }
    changed!(
        engine,
        output_mode,
        hotkey_vk,
        input_device,
        model_keep_alive_secs,
        vocabulary,
        replacements,
        history_enabled,
        history_retention_days,
        launch_at_login,
        wayland_paste,
        live_phrases,
        offline_only,
        check_updates,
    );
    if edited.language != baseline.language
        || edited.favorite_languages != baseline.favorite_languages
    {
        current.language.clone_from(&edited.language);
        current
            .favorite_languages
            .clone_from(&edited.favorite_languages);
    }
}

#[cfg(test)]
mod settings_tests {
    use super::*;
    use crate::core::config::Engine;
    use crate::core::text::parse_replacements;

    #[test]
    fn history_on_disk_requires_consent_at_both_points() {
        let dir = std::env::temp_dir().join(format!("hlas-session-history-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let path = dir.join("history.json");
        for (then, now) in [(false, false), (true, false), (false, true), (true, true)] {
            let session = Config {
                engine: Engine::Local,
                history_enabled: then,
                ..Config::default()
            };
            let app = AppState {
                config: Mutex::new(Config {
                    engine: Engine::Groq,
                    history_enabled: now,
                    ..Config::default()
                }),
                history: Mutex::new(History::load(&path)),
                last: Mutex::new(None),
                generation: AtomicU64::new(0),
            };
            let id =
                app.save_transcript(&session, "Text", "Raw", OutputMode::Transcript, Some(1.0));
            assert_eq!(id.is_some(), then && now);
            assert_eq!(path.exists(), then && now);
            let saved = History::load(&path);
            if then && now {
                let entry = saved.get(id.unwrap()).unwrap();
                assert_eq!(entry.engine.as_deref(), Some("local"));
                assert_eq!(entry.original(), "Raw");
            } else {
                assert!(saved.entries().is_empty());
                assert!(app.history.lock().unwrap().entries().is_empty());
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn unchanged_form_preserves_concurrent_changes() {
        let baseline = Config::default();
        let mut current = Config {
            engine: Engine::Groq,
            output_mode: OutputMode::Smart,
            hotkey_vk: 0xA4,
            input_device: "USB mic".into(),
            model_keep_alive_secs: 600,
            vocabulary: vec!["Hlas".into()],
            replacements: parse_replacements("hello => ahoj"),
            history_enabled: false,
            history_retention_days: 7,
            launch_at_login: true,
            wayland_paste: true,
            ..baseline.clone()
        };
        current.set_preferred(vec!["sk".into()], "auto".into());
        let expected = current.clone();
        apply_settings_changes(&mut current, &baseline, &baseline);
        assert_eq!(current, expected);
    }

    #[test]
    fn only_edited_fields_replace_current_values_and_snapshot_can_be_reused() {
        let baseline = Config::default();
        let mut edited = Config {
            engine: Engine::Gemini,
            output_mode: OutputMode::Smart,
            hotkey_vk: 0xA4,
            input_device: "USB mic".into(),
            model_keep_alive_secs: 600,
            vocabulary: vec!["Hlas".into()],
            replacements: parse_replacements("hello => ahoj"),
            history_enabled: false,
            history_retention_days: 7,
            launch_at_login: true,
            wayland_paste: true,
            ..baseline.clone()
        };
        edited.set_preferred(vec!["sk".into()], "auto".into());
        let mut current = Config {
            live_phrases: true,
            ..baseline.clone()
        };
        apply_settings_changes(&mut current, &baseline, &edited);
        let mut expected = edited.clone();
        expected.live_phrases = true;
        assert_eq!(current, expected);
        current.engine = Engine::Groq;
        let snapshot = edited.clone();
        edited.vocabulary.push("Whisper".into());
        apply_settings_changes(&mut current, &snapshot, &edited);
        assert_eq!(current.engine, Engine::Groq);
        assert_eq!(current.vocabulary, edited.vocabulary);
    }
}
