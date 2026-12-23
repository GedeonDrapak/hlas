//! User preferences, persisted as JSON in %LOCALAPPDATA%\Hlas\config.json.
//! API keys are never stored here; they live in the Windows Credential Manager.

use super::text::Replacement;
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Which transcription backend runs. Variant names stay as in 0.1.0 so old
/// config files keep loading.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum Engine {
    /// whisper.cpp on this PC. Private, free, offline.
    #[default]
    Local,
    /// Groq cloud, whisper-large-v3-turbo. Fastest, BYOK.
    Groq,
    /// OpenAI cloud, gpt-transcribe. Best accuracy, BYOK.
    OpenAI,
    /// Hlas Cloud: paid subscription, licence key instead of an API key.
    HlasCloud,
    /// Google Gemini Transcribe 1. Strong Czech, BYOK. Added after 0.1.0,
    /// so it takes the lowercase id as its config name.
    #[serde(rename = "gemini")]
    Gemini,
    /// ElevenLabs Scribe v3, BYOK. Dictation, and meetings with speakers.
    #[serde(rename = "elevenlabs")]
    ElevenLabs,
}

impl Engine {
    pub const ALL: [Engine; 6] = [
        Engine::Local,
        Engine::HlasCloud,
        Engine::Groq,
        Engine::OpenAI,
        Engine::Gemini,
        Engine::ElevenLabs,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Engine::Local => "local",
            Engine::Groq => "groq",
            Engine::OpenAI => "openai",
            Engine::HlasCloud => "hlascloud",
            Engine::Gemini => "gemini",
            Engine::ElevenLabs => "elevenlabs",
        }
    }
}

/// Plain transcript, or transcript reformatted by an LLM ("Smart text").
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum OutputMode {
    #[default]
    Transcript,
    Smart,
}

impl OutputMode {
    pub fn title(self) -> &'static str {
        match self {
            OutputMode::Transcript => "Transcript",
            OutputMode::Smart => "Smart text",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    pub engine: Engine,
    /// Legacy primary preference. Multiple preferences enable automatic detection.
    pub language: String,
    /// Preferred spoken languages, also available in the tray.
    pub favorite_languages: Vec<String>,
    /// Virtual-key code of the push-to-talk key. Default: Right Ctrl (0xA3).
    /// Windows has no Fn scancode, so the Mac "hold Fn" gesture maps here.
    pub hotkey_vk: u32,
    pub launch_at_login: bool,
    /// Names and jargon the model should learn to spell.
    pub vocabulary: Vec<String>,
    /// Exact spellings applied after transcription.
    pub replacements: Vec<Replacement>,
    pub output_mode: OutputMode,
    pub history_enabled: bool,
    /// 0 keeps history until cleared.
    pub history_retention_days: u32,
    /// Seconds the local model stays in RAM after use. 0 frees it at once.
    pub model_keep_alive_secs: u64,
    /// Input device name. Empty follows the Windows default microphone.
    pub input_device: String,
    pub has_onboarded: bool,
    pub check_updates: bool,
    pub live_phrases: bool,
    pub large_model: bool,
    pub wayland_paste: bool,
    /// Never send audio or text anywhere: local Whisper, plain transcript.
    pub offline_only: bool,
    /// A meeting recording includes what the computer plays.
    pub meeting_computer_sound: bool,
    /// 0.1.0 stored favourites here; migrated on load, never written back.
    #[serde(skip_serializing)]
    pub languages: Option<Vec<String>>,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            engine: Engine::Local,
            language: "auto".into(),
            favorite_languages: vec!["cs".into(), "en".into()],
            hotkey_vk: 0xA3,
            launch_at_login: false,
            vocabulary: Vec::new(),
            replacements: Vec::new(),
            output_mode: OutputMode::Transcript,
            history_enabled: true,
            history_retention_days: 0,
            model_keep_alive_secs: 180,
            input_device: String::new(),
            has_onboarded: false,
            check_updates: false,
            live_phrases: false,
            large_model: false,
            wayland_paste: false,
            offline_only: false,
            meeting_computer_sound: true,
            languages: None,
        }
    }
}

impl Config {
    /// %LOCALAPPDATA%\Hlas - config, history, models and log. Local, not
    /// roaming: a 574 MB model and private transcripts must not sync.
    pub fn dir() -> Result<PathBuf> {
        Ok(dirs::data_local_dir()
            .context("no local app data directory")?
            .join("Hlas"))
    }

    /// Where 0.1.0 kept its files (%APPDATA%\Hlas).
    pub fn legacy_dir() -> Option<PathBuf> {
        dirs::config_dir().map(|d| d.join("Hlas"))
    }

    pub fn models_dir() -> Result<PathBuf> {
        Ok(Self::dir()?.join("models"))
    }

    /// A single-language API must not pin mixed speech to the last selection.
    pub fn whisper_language(&self) -> Option<&str> {
        let mut codes = self
            .favorite_languages
            .iter()
            .map(String::as_str)
            .chain(std::iter::once(self.language.as_str()))
            .filter(|code| !code.is_empty() && *code != "auto");
        let first = codes.next()?;
        codes.all(|code| code == first).then_some(first)
    }

    /// The config a dictation really runs with. Offline only wins over the
    /// chosen engine and output without forgetting either choice.
    pub fn for_dictation(mut self) -> Config {
        if self.offline_only {
            self.engine = Engine::Local;
            self.output_mode = OutputMode::Transcript;
            self.live_phrases = false;
        }
        self
    }

    pub fn preferred(&self) -> Vec<String> {
        let mut codes = self.favorite_languages.clone();
        if self.language != "auto" && !self.language.is_empty() && !codes.contains(&self.language) {
            codes.push(self.language.clone());
        }
        codes
    }

    pub fn set_preferred(&mut self, mut codes: Vec<String>, add: String) {
        if add != "auto" && !codes.contains(&add) {
            codes.push(add);
        }
        self.language = codes.first().cloned().unwrap_or_else(|| "auto".into());
        self.favorite_languages = codes;
    }

    pub fn toggle_preferred(&mut self, code: String) {
        let mut codes = self.preferred();
        if code == "auto" {
            codes.clear();
        } else if codes.contains(&code) {
            codes.retain(|c| c != &code);
        } else {
            codes.push(code);
        }
        self.set_preferred(codes, "auto".into());
    }

    pub fn from_json(text: &str) -> Config {
        // Notepad and PowerShell 5 write a UTF-8 BOM that serde rejects.
        let text = text.trim_start_matches('\u{feff}');
        let parsed = serde_json::from_str::<Config>(text);
        let before_0_8 = parsed.is_ok() && !text.contains("\"live_phrases\"");
        let mut cfg = parsed.unwrap_or_default();
        if let Some(old) = cfg.languages.take() {
            let old: Vec<String> = old.into_iter().filter(|l| !l.trim().is_empty()).collect();
            if !old.is_empty() {
                cfg.language = old[0].clone();
                cfg.favorite_languages = old;
            }
        } else if before_0_8 {
            // Written before 0.8, when favourites were only shortcuts in the
            // tray. Auto stays auto and one chosen language stays the only one.
            cfg.favorite_languages = match cfg.language.trim() {
                "" | "auto" => Vec::new(),
                code => vec![code.to_string()],
            };
        }
        cfg.sanitize();
        cfg
    }

    fn sanitize(&mut self) {
        if self.language.trim().is_empty() {
            self.language = "auto".into();
        }
        self.favorite_languages
            .retain(|l| !l.trim().is_empty() && l != "auto");
        self.favorite_languages.dedup();
        if self.hotkey_vk == 0 {
            self.hotkey_vk = 0xA3;
        }
    }

    /// Loads `dir/config.json`, falling back to the 0.1.0 location, then to
    /// defaults. A missing or corrupt file never stops the app from starting.
    pub fn load_from(dir: &Path, legacy: Option<&Path>) -> Config {
        let path = dir.join("config.json");
        if let Ok(text) = std::fs::read_to_string(&path) {
            return Self::from_json(&text);
        }
        if let Some(legacy) = legacy {
            if let Ok(text) = std::fs::read_to_string(legacy.join("config.json")) {
                return Self::from_json(&text);
            }
        }
        Config::default()
    }

    pub fn load() -> Config {
        match Self::dir() {
            Ok(dir) => Self::load_from(&dir, Self::legacy_dir().as_deref()),
            Err(_) => Config::default(),
        }
    }

    pub fn save_to(&self, dir: &Path) -> Result<()> {
        ensure_private_dir(dir)?;
        write_private_atomic(
            &dir.join("config.json.tmp"),
            &dir.join("config.json"),
            serde_json::to_string_pretty(self)?.as_bytes(),
        )?;
        Ok(())
    }

    pub fn save(&self) -> Result<()> {
        self.save_to(&Self::dir()?)
    }
}

/// Creates `dir` and, on unix, makes it readable only by this user (0700):
/// the data folder holds transcripts, settings and the log. The chmod also
/// tightens a folder an earlier version left at 0755. Windows keeps the
/// per-user ACL of %LOCALAPPDATA%.
pub fn ensure_private_dir(dir: &Path) -> std::io::Result<()> {
    if dir.as_os_str().is_empty() {
        return Ok(());
    }
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// Opens `path` with `options`; on unix a new file is created 0600 and an
/// existing one is tightened to 0600, so a file left by an earlier version
/// does not stay readable by other users.
pub fn open_private(
    options: &mut std::fs::OpenOptions,
    path: &Path,
) -> std::io::Result<std::fs::File> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(file)
}

/// Writes `bytes` to `tmp`, then renames it over `path`, so a crash never
/// leaves half a file. The rename keeps the temporary file's mode, so on unix
/// `path` ends up 0600.
pub fn write_private_atomic(tmp: &Path, path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let mut file = open_private(
        std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true),
        tmp,
    )?;
    file.write_all(bytes)?;
    drop(file);
    std::fs::rename(tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offline_only_overrides_cloud_choices_without_forgetting_them() {
        let saved = Config {
            engine: Engine::Gemini,
            output_mode: OutputMode::Smart,
            live_phrases: true,
            offline_only: true,
            ..Config::default()
        };
        let run = saved.clone().for_dictation();
        assert_eq!(run.engine, Engine::Local);
        assert_eq!(run.output_mode, OutputMode::Transcript);
        assert!(!run.live_phrases);
        assert_eq!(saved.engine, Engine::Gemini);
        let online = Config {
            offline_only: false,
            ..saved
        };
        assert_eq!(online.clone().for_dictation(), online);
    }

    #[test]
    fn an_update_from_0_7_keeps_auto_and_a_pinned_language() {
        let auto = Config::from_json(r#"{"language":"auto","favorite_languages":["cs","en"]}"#);
        assert_eq!(auto.whisper_language(), None);
        assert!(auto.preferred().is_empty());
        let czech = Config::from_json(r#"{"language":"cs","favorite_languages":["cs","en"]}"#);
        assert_eq!(czech.whisper_language(), Some("cs"));
        // Saved once by 0.8, the list means what Settings shows.
        let mut chosen = czech;
        chosen.set_preferred(vec!["cs".into(), "en".into()], "auto".into());
        let again = Config::from_json(&serde_json::to_string(&chosen).unwrap());
        assert_eq!(again.preferred(), vec!["cs", "en"]);
    }

    #[test]
    fn mixed_languages_are_detected_and_cli_can_override() {
        let mut c = Config::from_json(
            r#"{"language":"cs","favorite_languages":["cs","en"],"live_phrases":false}"#,
        );
        assert_eq!(c.whisper_language(), None);
        c.toggle_preferred("en".into());
        assert_eq!(c.whisper_language(), Some("cs"));
        c.toggle_preferred("sk".into());
        assert_eq!(c.preferred(), ["cs", "sk"]);
        assert_eq!(c.whisper_language(), None);
        c.toggle_preferred("auto".into());
        assert!(c.preferred().is_empty());
        assert_eq!(c.whisper_language(), None);
        c.language = "en".into();
        assert_eq!(c.whisper_language(), Some("en"));
    }

    #[test]
    fn migrates_the_0_1_config() {
        let old = r#"{"engine":"Groq","languages":["en","cs"],"hotkey_vk":163,"launch_at_login":true,"vocabulary":["Hlas"]}"#;
        let cfg = Config::from_json(old);
        assert_eq!(cfg.engine, Engine::Groq);
        assert_eq!(cfg.language, "en");
        assert_eq!(cfg.favorite_languages, vec!["en", "cs"]);
        assert!(cfg.launch_at_login);
        assert!(cfg.history_enabled, "new fields take defaults");
        assert!(!cfg.has_onboarded);
        let json = serde_json::to_string(&cfg).unwrap();
        assert!(
            !json.contains("\"languages\""),
            "legacy field is not written back"
        );
    }

    #[test]
    fn engine_names_in_config_json() {
        let names = [
            ("Local", Engine::Local),
            ("Groq", Engine::Groq),
            ("OpenAI", Engine::OpenAI),
            ("HlasCloud", Engine::HlasCloud),
            ("gemini", Engine::Gemini),
            ("elevenlabs", Engine::ElevenLabs),
        ];
        for (name, engine) in names {
            let cfg = Config::from_json(&format!(r#"{{"engine":"{name}","language":"de"}}"#));
            assert_eq!(cfg.engine, engine, "{name}");
            assert_eq!(cfg.language, "de", "{name} must not reset the config");
            let json = serde_json::to_string(&cfg).unwrap();
            assert!(json.contains(&format!(r#""engine":"{name}""#)), "{json}");
            assert_eq!(Config::from_json(&json), cfg);
        }
        assert_eq!(Engine::Gemini.id(), "gemini");
        assert_eq!(Engine::ALL.len(), names.len());
    }

    #[test]
    fn tolerates_a_byte_order_mark() {
        let cfg = Config::from_json("\u{feff}{\"engine\":\"Groq\"}");
        assert_eq!(cfg.engine, Engine::Groq);
    }

    #[test]
    fn corrupt_or_empty_falls_back_to_defaults() {
        assert_eq!(Config::from_json("{not json"), Config::default());
        let cfg = Config::from_json(
            r#"{"language":"","favorite_languages":["auto","","de"],"hotkey_vk":0,"live_phrases":false}"#,
        );
        assert_eq!(cfg.language, "auto");
        assert_eq!(cfg.whisper_language(), Some("de"));
        assert_eq!(cfg.favorite_languages, vec!["de"]);
        assert_eq!(cfg.hotkey_vk, 0xA3);
    }

    #[test]
    fn round_trip_and_legacy_location() {
        let base = std::env::temp_dir().join(format!("hlas-cfg-{}", std::process::id()));
        let (dir, legacy) = (base.join("local"), base.join("roaming"));
        std::fs::create_dir_all(&legacy).unwrap();
        std::fs::write(legacy.join("config.json"), r#"{"engine":"OpenAI"}"#).unwrap();
        assert_eq!(
            Config::load_from(&dir, Some(&legacy)).engine,
            Engine::OpenAI
        );

        let cfg = Config {
            output_mode: OutputMode::Smart,
            replacements: vec![Replacement {
                from: "a".into(),
                to: "b".into(),
            }],
            ..Default::default()
        };
        cfg.save_to(&dir).unwrap();
        assert_eq!(Config::load_from(&dir, Some(&legacy)), cfg);
        std::fs::remove_dir_all(&base).ok();
    }

    #[cfg(unix)]
    fn mode(path: &Path) -> u32 {
        use std::os::unix::fs::PermissionsExt;
        std::fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    #[cfg(unix)]
    #[test]
    fn data_folder_and_config_are_private() {
        use std::os::unix::fs::PermissionsExt;
        let base = std::env::temp_dir().join(format!("hlas-cfg-private-{}", std::process::id()));
        let dir = base.join("Hlas");
        // An earlier version left an open folder and a stale temporary file.
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        let tmp = dir.join("config.json.tmp");
        std::fs::write(&tmp, "stale").unwrap();
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o644)).unwrap();

        Config::default().save_to(&dir).unwrap();
        assert_eq!(mode(&dir), 0o700);
        assert_eq!(mode(&dir.join("config.json")), 0o600);
        assert!(!tmp.exists());
        assert_eq!(Config::load_from(&dir, None), Config::default());

        // A fresh nested folder is private too.
        let fresh = base.join("new").join("Hlas");
        ensure_private_dir(&fresh).unwrap();
        assert_eq!(mode(&fresh), 0o700);
        std::fs::remove_dir_all(&base).ok();
    }

    #[cfg(unix)]
    #[test]
    fn open_private_tightens_an_existing_file() {
        use std::os::unix::fs::PermissionsExt;
        let base = std::env::temp_dir().join(format!("hlas-open-private-{}", std::process::id()));
        ensure_private_dir(&base).unwrap();
        let log = base.join("debug.log");
        std::fs::write(&log, "old line\n").unwrap();
        std::fs::set_permissions(&log, std::fs::Permissions::from_mode(0o644)).unwrap();
        open_private(std::fs::OpenOptions::new().create(true).append(true), &log).unwrap();
        assert_eq!(mode(&log), 0o600);
        assert_eq!(std::fs::read_to_string(&log).unwrap(), "old line\n");
        std::fs::remove_dir_all(&base).ok();
    }

    #[test]
    fn empty_dir_is_a_no_op() {
        ensure_private_dir(Path::new("")).unwrap();
    }
}
