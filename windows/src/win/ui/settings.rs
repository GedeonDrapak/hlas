//! Settings, in the macOS look: a sidebar (Dictation, Engine, Vocabulary,
//! History, About) and one page of cards at a time. 780x540, so it fits a
//! 1366x768 laptop at 125 % scaling.

use super::controls::{self as c, Theme};
use super::skin::{self, ds, Dropdown, Kind, Meter, Segmented, Skin, Text};
use crate::app::engine::model;
use crate::app::{keystore, mic, state};
use crate::core::cloud;
use crate::core::config::{Config, Engine, OutputMode};
use crate::core::text::{format_replacements, parse_replacements};
use crate::core::{hotkeys, languages};
use crate::win::{autostart, shell};
use native_windows_gui as nwg;
use nwg::NwgError;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::{Arc, Mutex};

const MEMORY: [(u64, &str); 3] = [
    (0, "Save memory - unload at once"),
    (180, "Balanced - keep 3 minutes"),
    (600, "Fast start - keep 10 minutes"),
];
const RETENTION: [(u32, &str); 4] = [
    (0, "Until cleared"),
    (1, "1 day"),
    (7, "7 days"),
    (30, "30 days"),
];
const ENGINES: [Engine; 6] = [
    Engine::Local,
    Engine::HlasCloud,
    Engine::Groq,
    Engine::OpenAI,
    Engine::Gemini,
    Engine::ElevenLabs,
];

// Layout, in logical pixels.
const WIDTH: i32 = 780;
const HEIGHT: i32 = 540;
const SIDEBAR: i32 = 200;
const X0: i32 = 228;
const CW: i32 = 524;
const PAD: i32 = 18;
const ROW: i32 = 52;
/// The API keys on the Engine page sit two in a row, so four fit above the
/// footer.
const KEY_ROW: i32 = 63;
const CTRL_W: i32 = 250;
const CTRL_X: i32 = X0 + CW - PAD - CTRL_W;

const PAGES: [(char, &str, &str); 6] = [
    ('\u{E720}', "Dictation", "How you talk to Hlas."),
    (
        '\u{E945}',
        "Engine",
        "Where speech turns into text. API keys stay in Windows Credential Manager.",
    ),
    ('\u{E753}', "Hlas Cloud", "No model download or API keys."),
    (
        '\u{E8D2}',
        "Vocabulary",
        "Help Hlas spell names, brands and jargon.",
    ),
    (
        '\u{E81C}',
        "History",
        "Stored only on this PC, never synced.",
    ),
    ('\u{E946}', "About", "Dictation. Not typing."),
];

fn engine_note(engine: Engine) -> &'static str {
    match engine {
        Engine::Local => {
            "Free offline transcription. Turbo uses less memory. Large v3 takes longer."
        }
        Engine::HlasCloud => "Hlas Cloud. 5 days free, no card. Audio via Hlas to Google or Groq.",
        Engine::Groq => "Groq Whisper with your API key. Groq may charge for usage.",
        Engine::OpenAI => "OpenAI with your API key. OpenAI may charge for usage.",
        Engine::Gemini => {
            "Gemini with your key. Google may charge or use free-tier audio for its products."
        }
        Engine::ElevenLabs => {
            "ElevenLabs Scribe v3 with your key. ElevenLabs may charge or use audio to improve its models."
        }
    }
}

pub struct SettingsWindow {
    window: nwg::Window,
    skin: Rc<Skin>,
    nav: Segmented,
    hotkey: Dropdown,
    language: Dropdown,
    favorites: nwg::TextInput,
    microphone: Dropdown,
    output: Segmented,
    launch: nwg::Button,
    engine: Segmented,
    engine_note: Text,
    model_status: Text,
    local_choice: Dropdown,
    model_button: nwg::Button,
    model_meter: Meter,
    memory: Dropdown,
    initial_keys: RefCell<[String; 5]>,
    /// A key Credential Manager could not read. Save leaves it alone, so a
    /// transient error never looks like an empty field that clears the key.
    unreadable: RefCell<[bool; 5]>,
    groq_key: nwg::TextInput,
    openai_key: nwg::TextInput,
    gemini_key: nwg::TextInput,
    elevenlabs_key: nwg::TextInput,
    cloud_key: nwg::TextInput,
    cloud_status: Text,
    cloud_check: nwg::Button,
    cloud_trial: nwg::Button,
    cloud_buy: nwg::Button,
    cloud_manage: nwg::Button,
    /// Result of the last background licence check, picked up by the timer.
    cloud_result: Arc<Mutex<Option<String>>>,
    /// Answer of the provider check after an API key was saved.
    key_check: RefCell<Arc<Mutex<Option<String>>>>,
    /// Result of "Try free for 5 days": the trial key, or a message.
    trial_result: Arc<Mutex<Option<Result<String, String>>>>,
    vocabulary: nwg::TextBox,
    replacements: nwg::TextBox,
    history_on: nwg::Button,
    live_on: nwg::Button,
    offline_on: nwg::Button,
    updates_on: nwg::Button,
    retention: Dropdown,
    open_history: nwg::Button,
    clear_history: nwg::Button,
    open_log: nwg::Button,
    privacy: nwg::Button,
    updates: nwg::Button,
    save: nwg::Button,
    status: Text,
    timer: nwg::AnimationTimer,
    mic_names: RefCell<Vec<String>>,
    clear_armed: Cell<bool>,
    handler: RefCell<Option<nwg::EventHandler>>,
    baseline: RefCell<Config>,
}

fn language_items() -> Vec<String> {
    std::iter::once(("auto", "Auto-detect"))
        .chain(languages::ALL.iter().copied())
        .map(|(code, name)| format!("{name} ({code})"))
        .collect()
}

fn language_code(index: usize) -> String {
    if index == 0 {
        "auto".into()
    } else {
        languages::ALL
            .get(index - 1)
            .map(|(c, _)| c.to_string())
            .unwrap_or_else(|| "auto".into())
    }
}

fn language_index(code: &str) -> usize {
    languages::ALL
        .iter()
        .position(|(c, _)| *c == code)
        .map(|i| i + 1)
        .unwrap_or(0)
}

/// A row label inside a card, vertically centred in the row.
fn row_label(skin: &Skin, group: u8, text: &str, top: i32) {
    let t = skin.theme.clone();
    skin.label(
        group,
        text,
        (X0 + PAD, top, CTRL_X - X0 - PAD - 12, ROW),
        &t.body,
        ds::FG,
        skin::LINE,
    );
}

/// Title and switch row (60 high) with a muted second line.
#[allow(clippy::too_many_arguments)]
fn switch_row(
    skin: &Skin,
    group: u8,
    title: &str,
    detail: &str,
    top: i32,
) -> Result<nwg::Button, NwgError> {
    let t = skin.theme.clone();
    skin.label(
        group,
        title,
        (X0 + PAD, top + 10, CW - 2 * PAD - 60, 22),
        &t.medium,
        ds::FG,
        skin::LINE,
    );
    skin.label(
        group,
        detail,
        (X0 + PAD, top + 32, CW - 2 * PAD - 60, 18),
        &t.small,
        ds::FG3,
        skin::LINE,
    );
    skin.toggle(group, X0 + CW - PAD - 40, top + 19, ds::SURFACE, false)
}

impl SettingsWindow {
    pub fn build(theme: Rc<Theme>) -> Result<Rc<SettingsWindow>, NwgError> {
        let t = theme.clone();
        let w = c::window(&t, "Hlas Settings", (WIDTH, HEIGHT), false)?;
        let skin = Skin::new(theme, &w, ds::BG);
        let s = &*skin;

        // Sidebar.
        s.fill(0, (0, 0, SIDEBAR, HEIGHT), ds::SIDEBAR);
        s.fill(0, (SIDEBAR, 0, 1, HEIGHT), ds::BORDER);
        s.logo(0, 20, 24, 26);
        s.tracked(0, "HLAS", (56, 22, 130, 30), &t.wordmark, ds::FG, 4);
        s.tracked(
            0,
            "DICTATION. NOT TYPING.",
            (20, 60, 175, 16),
            &t.section,
            ds::BRAND,
            2,
        );
        let nav_items: Vec<(char, &str)> = PAGES.iter().map(|(i, n, _)| (*i, *n)).collect();
        let nav = s.nav(&nav_items, 12, 98, SIDEBAR - 24, ds::SIDEBAR)?;
        s.label(
            0,
            &format!("Version {}", env!("CARGO_PKG_VERSION")),
            (20, HEIGHT - 34, 170, 18),
            &t.small,
            ds::FG3,
            skin::LINE,
        );

        // Page titles.
        for (i, (_, name, detail)) in PAGES.iter().enumerate() {
            let g = i as u8 + 1;
            s.label(g, name, (X0, 20, CW, 30), &t.heading, ds::FG, skin::LINE);
            s.label(g, detail, (X0, 52, CW, 20), &t.small, ds::FG3, skin::LINE);
        }

        // 1. Dictation.
        let g = 1;
        s.card(g, (X0, 84, CW, 4 * ROW));
        for (i, name) in [
            "Push-to-talk key",
            "Add language",
            "Preferred languages",
            "Microphone",
        ]
        .iter()
        .enumerate()
        {
            let top = 84 + i as i32 * ROW;
            row_label(s, g, name, top);
            if i > 0 {
                s.rule(g, X0 + PAD, top, CW - 2 * PAD);
            }
        }
        let hotkey = s.combo(
            g,
            hotkeys::KEYS.iter().map(|k| k.name().to_string()).collect(),
            (CTRL_X, 84 + 9, CTRL_W),
        )?;
        let language = s.combo(g, language_items(), (CTRL_X, 84 + ROW + 9, CTRL_W))?;
        let favorites = s.input(g, (CTRL_X, 84 + 2 * ROW + 9, CTRL_W, 34), false)?;
        let microphone = s.combo(g, vec![], (CTRL_X, 84 + 3 * ROW + 9, CTRL_W))?;

        s.card(g, (X0, 306, CW, 96));
        row_label(s, g, "Output", 306);
        let output = s.segmented(
            g,
            &["Transcript", "Smart text"],
            (CTRL_X, 306 + 9, CTRL_W, 34),
            0,
        )?;
        s.label(
            g,
            "Smart text sends text to OpenAI, Groq or Hlas Cloud, even with Local. Hold Shift for plain text.",
            (X0 + PAD, 306 + ROW, CW - 2 * PAD, 36),
            &t.small,
            ds::FG3,
            skin::WRAP,
        );

        s.card(g, (X0, 416, CW, 60));
        let launch = switch_row(
            s,
            g,
            "Start Hlas when I sign in",
            "Keep dictation ready in the tray.",
            416,
        )?;

        // 2. Engine.
        let g = 2;
        s.card(g, (X0, 84, CW, 100));
        let engine = s.segmented(
            g,
            &[
                "On this PC",
                "Hlas Cloud",
                "Groq",
                "OpenAI",
                "Gemini",
                "ElevenLabs",
            ],
            (X0 + PAD, 84 + PAD, CW - 2 * PAD, 36),
            0,
        )?;
        let engine_note = s.label(
            g,
            "",
            (X0 + PAD, 84 + 62, CW - 2 * PAD, 34),
            &t.small,
            ds::FG2,
            skin::WRAP,
        );

        // 10 px between the cards (14 elsewhere) to fit the keys.
        let m = 194;
        s.card(g, (X0, m, CW, 144));
        let local_choice = s.combo(
            g,
            vec![
                "Whisper Turbo · 574 MB".into(),
                "Whisper Large v3 · 1.08 GB".into(),
            ],
            (X0 + PAD, m + 8, CW - 2 * PAD - 140),
        )?;
        let model_status = s.label(
            g,
            "",
            (X0 + PAD, m + 43, CW - 2 * PAD - 140, 32),
            &t.small,
            ds::FG2,
            skin::WRAP,
        );
        let model_button = s.button(
            g,
            "Download",
            (X0 + CW - PAD - 120, m + 18, 120, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let model_meter = s.meter(g, (X0 + PAD, m + 78, CW - 2 * PAD, 4));
        s.rule(g, X0 + PAD, m + 92, CW - 2 * PAD);
        row_label(s, g, "Model memory", m + 92);
        let memory = s.combo(
            g,
            MEMORY.iter().map(|(_, n)| n.to_string()).collect(),
            (CTRL_X, m + 92 + 9, CTRL_W),
        )?;

        // 348 + 2 x 63 = 474, clear of the footer at HEIGHT - 50.
        let k = m + 144 + 10;
        s.card(g, (X0, k, CW, 2 * KEY_ROW));
        let key_width = (CW - 3 * PAD) / 2;
        let key_field = |i: i32, name: &str| {
            let left = X0 + PAD + i % 2 * (key_width + PAD);
            let top = k + i / 2 * KEY_ROW;
            s.label(
                g,
                name,
                (left, top + 7, key_width, 18),
                &t.small,
                ds::FG2,
                skin::LINE,
            );
            s.input(g, (left, top + 27, key_width, 30), true)
        };
        let groq_key = key_field(0, "Groq API key")?;
        let openai_key = key_field(1, "OpenAI API key")?;
        let gemini_key = key_field(2, "Gemini API key")?;
        let elevenlabs_key = key_field(3, "ElevenLabs API key")?;

        // 3. Hlas Cloud.
        let g = 3;
        s.card(g, (X0, 84, CW, 2 * ROW));
        row_label(s, g, "Licence key", 84);
        let cloud_key = s.input(g, (CTRL_X, 84 + 9, CTRL_W, 34), true)?;
        s.rule(g, X0 + PAD, 84 + ROW, CW - 2 * PAD);
        let cloud_status = s.label(
            g,
            "",
            (X0 + PAD, 84 + ROW, CW - 2 * PAD - 130, ROW),
            &t.small,
            ds::FG2,
            skin::LINE,
        );
        let cloud_check = s.button(
            g,
            "Check",
            (X0 + CW - PAD - 110, 84 + ROW + 9, 110, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        s.label(
            g,
            "EUR 35 a year + VAT: dictation up to 3 hours/day, 30 hours of audio files a year. Audio goes via Hlas to Google or Groq, files to ElevenLabs. Smart text uses Groq.",
            (X0, 84 + 2 * ROW + 14, CW, 54),
            &t.small,
            ds::FG3,
            skin::WRAP,
        );
        let cloud_trial = s.button(
            g,
            "Try free for 5 days",
            (X0, 84 + 2 * ROW + 80, 170, 36),
            Kind::Primary,
            ds::BG,
        )?;
        let cloud_buy = s.button(
            g,
            "Get Hlas Cloud",
            (X0 + 180, 84 + 2 * ROW + 80, 150, 36),
            Kind::Secondary,
            ds::BG,
        )?;
        let cloud_manage = s.button(
            g,
            "Manage subscription",
            (X0 + 340, 84 + 2 * ROW + 80, 184, 36),
            Kind::Secondary,
            ds::BG,
        )?;

        // Phrases are sent while speaking only with Hlas Cloud and Gemini.
        let live_top = 84 + 2 * ROW + 136;
        s.card(g, (X0, live_top, CW, 60));
        let live_on = switch_row(
            s,
            g,
            "Send phrases while speaking (Cloud, Gemini)",
            "Text arrives sooner. Esc cannot recall audio already sent.",
            live_top,
        )?;

        // 4. Vocabulary.
        let g = 4;
        let mut boxes = Vec::new();
        for (i, (name, help)) in [
            ("Words to recognize", "One per line: names, brands, jargon."),
            ("Replacements", "One per line:   eden makers => Edenmakers"),
        ]
        .iter()
        .enumerate()
        {
            let top = 84 + i as i32 * 206;
            s.card(g, (X0, top, CW, 192));
            s.label(
                g,
                name,
                (X0 + PAD, top + 14, CW - 2 * PAD, 22),
                &t.medium,
                ds::FG,
                skin::LINE,
            );
            s.label(
                g,
                help,
                (X0 + PAD, top + 36, CW - 2 * PAD, 18),
                &t.small,
                ds::FG3,
                skin::LINE,
            );
            boxes.push(s.text_box(g, (X0 + PAD, top + 62, CW - 2 * PAD, 114), false)?);
        }
        let replacements = boxes.pop().expect("two boxes");
        let vocabulary = boxes.pop().expect("two boxes");

        // 5. History.
        let g = 5;
        s.card(g, (X0, 84, CW, 60 + ROW));
        let history_on = switch_row(
            s,
            g,
            "Save dictation history",
            "Search, copy and reformat past dictations.",
            84,
        )?;
        s.rule(g, X0 + PAD, 84 + 60, CW - 2 * PAD);
        row_label(s, g, "Keep history", 84 + 60);
        let retention = s.combo(
            g,
            RETENTION.iter().map(|(_, n)| n.to_string()).collect(),
            (CTRL_X, 84 + 60 + 9, CTRL_W),
        )?;
        let open_history = s.button(
            g,
            "Open history",
            (X0, 214, 160, 36),
            Kind::Secondary,
            ds::BG,
        )?;
        let clear_history = s.button(
            g,
            "Clear history",
            (X0 + 172, 214, 190, 36),
            Kind::Danger,
            ds::BG,
        )?;

        s.card(g, (X0, 268, CW, 60));
        let offline_on = switch_row(
            s,
            g,
            "Offline only",
            "Local Whisper and plain transcripts. No audio or text leaves this PC.",
            268,
        )?;

        // 6. About.
        let g = 6;
        s.card(g, (X0, 84, CW, 128));
        s.logo(g, X0 + PAD, 84 + 18, 40);
        s.label(
            g,
            &format!("Hlas for Windows {}", env!("CARGO_PKG_VERSION")),
            (X0 + 72, 84 + 18, CW - 90, 22),
            &t.bold,
            ds::FG,
            skin::LINE,
        );
        s.label(
            g,
            "Free, local, no account. Hold a key, speak, release.",
            (X0 + 72, 84 + 40, CW - 90, 20),
            &t.small,
            ds::FG2,
            skin::LINE,
        );
        let open_log = s.button(
            g,
            "Log folder",
            (X0 + PAD, 84 + 76, 130, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let privacy = s.button(
            g,
            "Privacy",
            (X0 + PAD + 140, 84 + 76, 110, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let updates = s.button(
            g,
            "Check for updates",
            (X0 + PAD + 260, 84 + 76, 170, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;

        s.card(g, (X0, 226, CW, 60));
        let updates_on = switch_row(
            s,
            g,
            "Check for updates at launch",
            "Reads one small file from hlas.dev. You decide when to install.",
            226,
        )?;

        // Footer.
        let status = s.label(
            0,
            "",
            (X0, HEIGHT - 50, CW - 140, 36),
            &t.small,
            ds::FG2,
            skin::LINE,
        );
        let save = s.button(
            0,
            "Save",
            (X0 + CW - 120, HEIGHT - 50, 120, 36),
            Kind::Primary,
            ds::BG,
        )?;
        let timer = c::timer(&w, 400)?;

        let ui = Rc::new(SettingsWindow {
            window: w,
            skin,
            nav,
            hotkey,
            language,
            favorites,
            microphone,
            output,
            launch,
            engine,
            engine_note,
            model_status,
            local_choice,
            model_button,
            model_meter,
            memory,
            initial_keys: RefCell::default(),
            unreadable: RefCell::default(),
            groq_key,
            openai_key,
            gemini_key,
            elevenlabs_key,
            cloud_key,
            cloud_status,
            cloud_check,
            cloud_trial,
            cloud_buy,
            cloud_manage,
            cloud_result: Arc::new(Mutex::new(None)),
            key_check: RefCell::default(),
            trial_result: Arc::new(Mutex::new(None)),
            vocabulary,
            replacements,
            history_on,
            live_on,
            offline_on,
            updates_on,
            retention,
            open_history,
            clear_history,
            open_log,
            privacy,
            updates,
            save,
            status,
            timer,
            mic_names: RefCell::new(Vec::new()),
            clear_armed: Cell::new(false),
            handler: RefCell::new(None),
            baseline: RefCell::new(Config::default()),
        });
        ui.show_page(0);

        let weak = Rc::downgrade(&ui);
        let handler = nwg::full_bind_event_handler(&ui.window.handle, move |evt, data, handle| {
            let Some(ui) = weak.upgrade() else { return };
            use nwg::Event as E;
            if evt == E::OnButtonClick {
                ui.skin.click(&handle);
            }
            match evt {
                E::OnWindowClose if handle == ui.window.handle => {
                    if let nwg::EventData::OnWindowClose(d) = data {
                        d.close(false);
                    }
                    ui.window.set_visible(false);
                }
                E::OnButtonClick if ui.nav.index_of(&handle).is_some() => {
                    ui.show_page(ui.nav.index_of(&handle).unwrap_or(0))
                }
                E::OnButtonClick if ui.engine.index_of(&handle).is_some() => ui.refresh_engine(),
                E::OnButtonClick if handle == ui.save.handle => ui.save(),
                E::OnButtonClick if handle == ui.cloud_check.handle => ui.check_cloud(),
                E::OnButtonClick if handle == ui.cloud_buy.handle => ui.buy_cloud(),
                E::OnButtonClick if handle == ui.cloud_trial.handle => ui.start_trial(),
                E::OnButtonClick if handle == ui.cloud_manage.handle => ui.manage_cloud(),
                E::OnButtonClick if handle == ui.local_choice.button.handle => {
                    let large = ui.local_choice.selection() == Some(1);
                    if !model::status().active {
                        state::update_config(|c| c.large_model = large);
                    }
                    ui.refresh_model();
                }
                E::OnButtonClick if handle == ui.model_button.handle => {
                    if model::status().active {
                        model::cancel();
                    } else {
                        model::start();
                    }
                    ui.refresh_model();
                }
                E::OnButtonClick if handle == ui.open_history.handle => {
                    super::send(super::Command::OpenHistory)
                }
                E::OnButtonClick if handle == ui.clear_history.handle => {
                    if ui.clear_armed.get() {
                        state::clear_history();
                        ui.clear_armed.set(false);
                        ui.clear_history.set_text("Clear history");
                        ui.status.set_text("History cleared.");
                    } else {
                        ui.clear_armed.set(true);
                        ui.clear_history.set_text("Click again to clear");
                    }
                }
                E::OnButtonClick if handle == ui.open_log.handle => {
                    if let Ok(dir) = crate::core::config::Config::dir() {
                        shell::open(&dir.to_string_lossy());
                    }
                }
                E::OnButtonClick if handle == ui.privacy.handle => shell::open(shell::PRIVACY),
                E::OnButtonClick if handle == ui.updates.handle => {
                    crate::app::update::check_in_background(true)
                }
                E::OnTimerTick if handle == ui.timer.handle && ui.window.visible() => {
                    ui.refresh_model();
                    ui.refresh_cloud();
                }
                _ => {}
            }
        });
        *ui.handler.borrow_mut() = Some(handler);
        ui.timer.start();
        Ok(ui)
    }

    pub fn show(&self) {
        self.load();
        // QA: a screenshot of another page than the first one.
        if let Some(page) = std::env::var("HLAS_PAGE").ok().and_then(|p| p.parse().ok()) {
            self.show_page(std::cmp::min(page, PAGES.len() - 1));
        }
        c::present(&self.window);
    }

    fn show_page(&self, index: usize) {
        self.skin.select(&self.nav, index);
        self.skin.set_visible(1u64 << (index + 1));
    }

    /// Fills every control from the current config.
    fn load(&self) {
        let cfg = state::config();
        self.hotkey.set_selection(
            hotkeys::KEYS
                .iter()
                .position(|k| k.to_vk() == cfg.hotkey_vk)
                .or(Some(0)),
        );
        self.sync_tray_choices(&cfg);
        let mut names = vec![String::new()];
        names.extend(mic::device_names());
        if !cfg.input_device.is_empty() && !names.contains(&cfg.input_device) {
            names.push(cfg.input_device.clone());
        }
        let labels: Vec<String> = names
            .iter()
            .map(|n| {
                if n.is_empty() {
                    "Windows default".to_string()
                } else {
                    n.clone()
                }
            })
            .collect();
        self.microphone.set_collection(labels);
        self.microphone.set_selection(
            names
                .iter()
                .position(|n| *n == cfg.input_device)
                .or(Some(0)),
        );
        *self.mic_names.borrow_mut() = names;

        self.memory.set_selection(Some(
            MEMORY
                .iter()
                .position(|(s, _)| *s == cfg.model_keep_alive_secs)
                .unwrap_or(1),
        ));
        self.key_check.replace(Arc::default());
        let mut unreadable = [false; 5];
        let mut read = |i: usize, account: &str, field: &nwg::TextInput| {
            let key = keystore::read_key(account);
            unreadable[i] = key.is_err();
            field.set_enabled(key.is_ok());
            field.set_text(
                key.as_ref()
                    .ok()
                    .and_then(|k| k.as_deref())
                    .unwrap_or_default(),
            );
            key.ok().flatten()
        };
        read(0, keystore::GROQ, &self.groq_key);
        read(1, keystore::OPENAI, &self.openai_key);
        read(2, keystore::GEMINI, &self.gemini_key);
        read(3, keystore::ELEVENLABS, &self.elevenlabs_key);
        let cloud_key = read(4, keystore::HLAS_CLOUD, &self.cloud_key);
        *self.unreadable.borrow_mut() = unreadable;
        // Enable/disable only: set_visible would show it on every Settings page.
        *self.initial_keys.borrow_mut() = [
            self.groq_key.text(),
            self.openai_key.text(),
            self.gemini_key.text(),
            self.elevenlabs_key.text(),
            self.cloud_key.text(),
        ];
        self.cloud_trial
            .set_enabled(cloud_key.is_none() && !unreadable[4]);
        self.cloud_status.set_color(ds::FG2);
        if unreadable[4] {
            self.cloud_status.set_color(ds::DANGER);
            self.cloud_status.set_text(
                "Credential Manager could not read your licence. Close Settings and open it again.",
            );
        } else if cloud_key.is_some() {
            self.check_cloud();
        } else {
            self.cloud_status.set_text("No licence yet.");
        }
        c::set_box_text(&self.vocabulary, &cfg.vocabulary.join("\n"));
        c::set_box_text(&self.replacements, &format_replacements(&cfg.replacements));
        self.skin
            .set_on(&self.history_on.handle, cfg.history_enabled);
        self.skin.set_on(&self.live_on.handle, cfg.live_phrases);
        self.skin.set_on(&self.offline_on.handle, cfg.offline_only);
        self.skin.set_on(&self.updates_on.handle, cfg.check_updates);
        self.retention.set_selection(Some(
            RETENTION
                .iter()
                .position(|(d, _)| *d == cfg.history_retention_days)
                .unwrap_or(0),
        ));
        self.clear_armed.set(false);
        self.clear_history.set_text("Clear history");
        // The shared footer is visible on every page, including Engine where
        // the API key fields are.
        self.status.set_text(if unreadable[..4].contains(&true) {
            "Credential Manager could not read a saved API key. Close Settings and open it again."
        } else {
            ""
        });
        self.refresh_model();
        *self.baseline.borrow_mut() = self.form_config();
    }

    fn engine(&self) -> Engine {
        ENGINES[self.skin.selected(&self.engine).min(ENGINES.len() - 1)]
    }

    fn refresh_engine(&self) {
        self.engine_note.set_text(engine_note(self.engine()));
    }

    /// Checks the licence in the background; the timer shows the answer.
    fn check_cloud(&self) {
        let Some(key) = cloud::normalize_key(&self.cloud_key.text()) else {
            self.cloud_status.set_color(ds::DANGER);
            self.cloud_status
                .set_text(if self.cloud_key.text().trim().is_empty() {
                    "No licence yet."
                } else {
                    "That does not look like a licence key (hlas_XXXXX-...)."
                });
            return;
        };
        self.cloud_status.set_color(ds::FG2);
        self.cloud_status.set_text("Checking...");
        let slot = self.cloud_result.clone();
        std::thread::spawn(move || {
            let text = match crate::app::engine::cloud::account(&key) {
                Ok(status) => cloud::describe(&status),
                Err(e) => crate::core::errors::user_message(&e),
            };
            *slot.lock().unwrap() = Some(text);
        });
    }

    /// Starts the free trial in the background; the timer stores the key.
    fn start_trial(&self) {
        self.cloud_status.set_color(ds::FG2);
        self.cloud_trial.set_enabled(false);
        self.cloud_status.set_text("Starting your free trial...");
        let slot = self.trial_result.clone();
        std::thread::spawn(move || {
            let result = crate::app::engine::cloud::start_trial().and_then(|(key, active)| {
                if active {
                    Ok(key)
                } else {
                    Err("Your free trial has ended. Your engine has not changed.".to_string())
                }
            });
            *slot.lock().unwrap() = Some(result);
        });
    }

    fn refresh_cloud(&self) {
        if let Some(result) = self.trial_result.lock().unwrap().take() {
            match result {
                Ok(key) => {
                    self.cloud_key.set_text(&key);
                    self.skin.select(
                        &self.engine,
                        ENGINES
                            .iter()
                            .position(|e| *e == Engine::HlasCloud)
                            .unwrap_or(1),
                    );
                    self.save();
                    self.check_cloud();
                }
                Err(message) => {
                    self.cloud_trial.set_enabled(
                        self.cloud_key.text().trim().is_empty() && !self.unreadable.borrow()[4],
                    );
                    self.cloud_status.set_color(ds::DANGER);
                    self.cloud_status.set_text(&message);
                }
            }
        }
        let result = self.key_check.borrow().lock().unwrap().take();
        if let Some(text) = result {
            let keys = self.initial_keys.borrow();
            if self.groq_key.text() != keys[0]
                || self.openai_key.text() != keys[1]
                || self.gemini_key.text() != keys[2]
                || self.elevenlabs_key.text() != keys[3]
            {
                self.status.set_text("Key changed. Save to check again.");
            } else {
                let ok = text == "Saved. The key works.";
                self.status
                    .set_color(if ok { ds::BRAND } else { ds::DANGER });
                self.status.set_text(&text);
            }
        }
        if let Some(text) = self.cloud_result.lock().unwrap().take() {
            let ok = text.starts_with("Active");
            self.cloud_trial.set_enabled(
                self.cloud_key.text().trim().is_empty() && !self.unreadable.borrow()[4],
            );
            self.cloud_status
                .set_color(if ok { ds::BRAND } else { ds::DANGER });
            self.cloud_status.set_text(&text);
        }
    }

    fn buy_cloud(&self) {
        let key = cloud::normalize_key(&self.cloud_key.text());
        std::thread::spawn(move || {
            shell::open(&crate::app::engine::cloud::buy_url(key.as_deref()));
        });
    }

    /// Opens the Stripe portal for this licence, or the portal sign-in page.
    fn manage_cloud(&self) {
        let key = cloud::normalize_key(&self.cloud_key.text());
        std::thread::spawn(move || {
            let url = key
                .and_then(|k| crate::app::engine::cloud::portal_url(&k))
                .unwrap_or_else(|| cloud::PORTAL_LOGIN_URL.to_string());
            shell::open(&url);
        });
    }

    fn refresh_model(&self) {
        let s = model::status();
        let selected = Some(usize::from(model::large_selected()));
        if self.local_choice.selection() != selected {
            self.local_choice.set_selection(selected);
        }
        self.local_choice.button.set_enabled(!s.active);
        if !crate::app::engine::local::cpu_supported() {
            self.model_status.set_text(
                "This processor cannot run the local engine. Use Hlas Cloud or your own API key.",
            );
            self.model_button.set_text("Unavailable");
            self.model_button.set_enabled(false);
            self.model_meter.set(0.0);
        } else if model::present() {
            self.model_status.set_text(&format!(
                "Ready. Whisper {}, works offline.",
                model::label()
            ));
            self.model_button.set_text("Ready");
            self.model_button.set_enabled(false);
            self.model_meter.set(1.0);
        } else if s.active {
            let text = if s.verifying {
                "Verifying download...".to_string()
            } else {
                format!("Downloading model... {}%", s.percent)
            };
            self.model_status.set_text(&text);
            self.model_button.set_text("Cancel");
            self.model_button.set_enabled(true);
            self.model_meter.set(s.percent as f32 / 100.0);
        } else {
            let text = s
                .error
                .unwrap_or_else(|| format!("Download Whisper {} to work offline.", model::label()));
            self.model_status.set_text(&text);
            self.model_button.set_text("Download");
            self.model_button.set_enabled(true);
            self.model_meter.set(0.0);
        }
    }

    fn form_config(&self) -> Config {
        let engine = self.engine();
        let hotkey = self
            .hotkey
            .selection()
            .and_then(|i| hotkeys::KEYS.get(i))
            .map(|k| k.to_vk())
            .unwrap_or(hotkeys::DEFAULT_VK);
        let language = language_code(self.language.selection().unwrap_or(0));
        let favorites = languages::parse_list(&self.favorites.text());
        let output = if self.skin.selected(&self.output) == 1 {
            OutputMode::Smart
        } else {
            OutputMode::Transcript
        };
        let device = self
            .microphone
            .selection()
            .and_then(|i| self.mic_names.borrow().get(i).cloned())
            .unwrap_or_default();
        let memory = self
            .memory
            .selection()
            .and_then(|i| MEMORY.get(i))
            .map(|(s, _)| *s)
            .unwrap_or(180);
        let vocabulary: Vec<String> = c::box_text(&self.vocabulary)
            .lines()
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty())
            .collect();
        let replacements = parse_replacements(&c::box_text(&self.replacements));
        let retention = self
            .retention
            .selection()
            .and_then(|i| RETENTION.get(i))
            .map(|(d, _)| *d)
            .unwrap_or(0);
        let history_on = self.skin.is_on(&self.history_on.handle);
        let live_phrases = self.skin.is_on(&self.live_on.handle);
        let launch = self.skin.is_on(&self.launch.handle);

        let mut cfg = Config {
            engine,
            hotkey_vk: hotkey,
            output_mode: output,
            input_device: device,
            model_keep_alive_secs: memory,
            vocabulary,
            replacements,
            history_retention_days: retention,
            history_enabled: history_on,
            live_phrases,
            offline_only: self.skin.is_on(&self.offline_on.handle),
            check_updates: self.skin.is_on(&self.updates_on.handle),
            launch_at_login: launch,
            ..Config::default()
        };
        cfg.set_preferred(favorites, language);
        cfg
    }

    fn save(&self) {
        // Detach previous responses before validation, including a failed Save.
        self.key_check.replace(Arc::default());
        // Check only keys edited here, so an older saved key never blocks Save.
        let mut to_check = Vec::new();
        for (i, engine, field) in [
            (0, Engine::Groq, &self.groq_key),
            (1, Engine::OpenAI, &self.openai_key),
            (2, Engine::Gemini, &self.gemini_key),
            (3, Engine::ElevenLabs, &self.elevenlabs_key),
        ] {
            let text = field.text();
            if text == self.initial_keys.borrow()[i] {
                continue;
            }
            if let Some(problem) = crate::core::keys::format_problem(engine, &text) {
                self.status.set_text(problem);
                return;
            }
            if !text.trim().is_empty() && !self.unreadable.borrow()[i] {
                to_check.push((engine, text.trim().to_string()));
            }
        }
        let edited = self.form_config();
        // A locked vault or an edit in another window must not clear a saved key.
        let mut baseline = self.initial_keys.borrow_mut();
        let unreadable = *self.unreadable.borrow();
        let mut store = |i: usize, account: &str, value: &str| {
            if unreadable[i] || baseline[i] == value {
                return true;
            }
            let result = if value.trim().is_empty() {
                keystore::delete_key(account)
            } else {
                keystore::set_key(account, value.trim())
            };
            if result.is_err() {
                self.status
                    .set_text("Cannot save the key. Check Credential Manager and try again.");
                return false;
            }
            baseline[i] = value.to_owned();
            true
        };
        if !store(0, keystore::GROQ, &self.groq_key.text())
            || !store(1, keystore::OPENAI, &self.openai_key.text())
            || !store(2, keystore::GEMINI, &self.gemini_key.text())
            || !store(3, keystore::ELEVENLABS, &self.elevenlabs_key.text())
        {
            return;
        }
        let cloud_text = self.cloud_key.text();
        let cloud_key = cloud::normalize_key(&cloud_text);
        let cloud_typo = cloud_key.is_none() && !cloud_text.trim().is_empty();
        if !cloud_typo {
            if !store(4, keystore::HLAS_CLOUD, cloud_key.as_deref().unwrap_or("")) {
                return;
            }
            if let Some(k) = &cloud_key {
                self.cloud_key.set_text(k);
            }
        }
        if edited.launch_at_login != self.baseline.borrow().launch_at_login {
            if let Err(e) = autostart::set(edited.launch_at_login) {
                log::error!("autostart change failed: {e}");
            }
        }
        state::update_config(|cfg| {
            state::apply_settings_changes(cfg, &self.baseline.borrow(), &edited);
        });
        let saved = state::config();
        let engine = saved.engine;
        let (warning, color) = match engine {
            _ if cloud_typo => (
                "Saved, but the Hlas Cloud licence key looks wrong. Paste it again.",
                ds::DANGER,
            ),
            Engine::HlasCloud if !keystore::has_key(keystore::HLAS_CLOUD) => (
                "Saved. Add your licence on the Hlas Cloud page.",
                ds::DANGER,
            ),
            Engine::Groq if !keystore::has_key(keystore::GROQ) => {
                ("Saved. Add a Groq key to use Groq.", ds::DANGER)
            }
            Engine::OpenAI if !keystore::has_key(keystore::OPENAI) => {
                ("Saved. Add an OpenAI key to use OpenAI.", ds::DANGER)
            }
            Engine::Gemini if !keystore::has_key(keystore::GEMINI) => {
                ("Saved. Add a Gemini key to use Gemini.", ds::DANGER)
            }
            Engine::ElevenLabs if !keystore::has_key(keystore::ELEVENLABS) => (
                "Saved. Add an ElevenLabs key to use ElevenLabs.",
                ds::DANGER,
            ),
            Engine::Local if !model::present() && !model::status().active => (
                "Saved. Download the model to use the local engine.",
                ds::DANGER,
            ),
            _ => ("Saved.", ds::BRAND),
        };
        self.status.set_color(color);
        self.status.set_text(warning);
        if !to_check.is_empty() && color == ds::BRAND {
            self.status.set_text("Saved. Checking the key...");
            let slot = self.key_check.borrow().clone();
            std::thread::spawn(move || {
                let problems: Vec<String> = to_check
                    .iter()
                    .filter_map(|(engine, key)| crate::app::engine::cloud::check_key(*engine, key))
                    .collect();
                *slot.lock().unwrap() = Some(if problems.is_empty() {
                    "Saved. The key works.".into()
                } else {
                    problems.join(" ")
                });
            });
        }
        self.sync_tray_choices(&saved);
        *self.baseline.borrow_mut() = self.form_config();
    }

    // A concurrent tray change can win the merge. Show the effective choices
    // before taking the next baseline, without reloading keys or drafts.
    fn sync_tray_choices(&self, cfg: &Config) {
        self.language.set_selection(Some(language_index("auto")));
        self.favorites.set_text(&cfg.preferred().join(", "));
        self.skin.select(
            &self.output,
            if cfg.output_mode == OutputMode::Smart {
                1
            } else {
                0
            },
        );

        self.skin
            .set_on(&self.launch.handle, autostart::is_enabled());
        self.skin.select(
            &self.engine,
            ENGINES.iter().position(|e| *e == cfg.engine).unwrap_or(0),
        );
        self.refresh_engine();
    }
}
