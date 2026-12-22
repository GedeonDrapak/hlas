//! Welcome tour, ported from the macOS onboarding: Welcome, Microphone,
//! Engine & language, Try it. The left panel is a pre-rendered image per step
//! (tools/render_assets.py) so it matches the macOS split layout; the right
//! side uses the shared dark skin.

use super::controls::{self as c, Theme};
use super::skin::{self, ds, Dropdown, Kind, Meter, Segmented, Skin, Text};
use crate::app::engine::model;
use crate::app::mic::Mic;
use crate::app::{keystore, mic, state};
use crate::core::config::Engine;
use crate::core::{hotkeys, languages};
use crate::win::privacy::{self, MicAccess};
use crate::win::{autostart, shell};
use native_windows_gui as nwg;
use nwg::NwgError;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::{Duration, Instant};

const PANELS: [&[u8]; 4] = [
    include_bytes!("../../../assets/onboarding/step-0.jpg"),
    include_bytes!("../../../assets/onboarding/step-1.jpg"),
    include_bytes!("../../../assets/onboarding/step-2.jpg"),
    include_bytes!("../../../assets/onboarding/step-3.jpg"),
];
const TITLES: [&str; 4] = [
    "Welcome to Hlas",
    "Your microphone",
    "Engine & language",
    "Try it now",
];

// Visibility groups: steps 0-3 are groups 1-4; on the engine step the model
// row (local) or the key field (cloud) is added.
const LOCAL: u8 = 6;
const CLOUD: u8 = 7;
const TRIAL: u8 = 8;
type Trial = std::sync::mpsc::Receiver<Result<(String, bool), String>>;
const ENGINES: [Engine; 6] = [
    Engine::Local,
    Engine::HlasCloud,
    Engine::Groq,
    Engine::OpenAI,
    Engine::Gemini,
    Engine::ElevenLabs,
];
const X: i32 = 312;
const WIDE: i32 = 424;

pub struct Onboarding {
    window: nwg::Window,
    skin: Rc<Skin>,
    /// Kept alive: the skin paints them as the left panel.
    _bitmaps: Vec<nwg::Bitmap>,
    title: Text,
    subtitle: Text,
    // Step 1
    mic_status: Text,
    mic_choice: Dropdown,
    mic_test: nwg::Button,
    mic_meter: Meter,
    mic_privacy: nwg::Button,
    // Step 2
    engine: Segmented,
    engine_note: Text,
    model_status: Text,
    trial: nwg::Button,
    pending: RefCell<Option<Trial>>,
    updates: nwg::Button,
    model_button: nwg::Button,
    model_meter: Meter,
    key_label: Text,
    key: nwg::TextInput,
    language: Dropdown,
    preferred: nwg::TextInput,
    // Step 3
    try_box: nwg::TextBox,
    last: Text,
    launch: nwg::Button,
    // Footer
    back: nwg::Button,
    next: nwg::Button,
    timer: nwg::AnimationTimer,
    step: Cell<usize>,
    // Switching tabs changes only a draft. Continue commits the selected provider.
    key_account: Cell<Option<&'static str>>,
    drafts: RefCell<std::collections::HashMap<&'static str, String>>,
    mic_names: RefCell<Vec<String>>,
    tester: RefCell<Option<(Mic, Instant)>>,
    ticks: Cell<u32>,
    handler: RefCell<Option<nwg::EventHandler>>,
}

fn panel_bitmaps() -> Vec<nwg::Bitmap> {
    let Ok(decoder) = nwg::ImageDecoder::new() else {
        return Vec::new();
    };
    let scale = nwg::scale_factor();
    let size = [
        (280.0 * scale).round() as u32,
        (500.0 * scale).round() as u32,
    ];
    PANELS
        .iter()
        .filter_map(|bytes| {
            let source = decoder.from_stream(bytes).ok()?;
            let frame = source.frame(0).ok()?;
            let sized = decoder.resize_image(&frame, size).ok()?;
            sized.as_bitmap().ok()
        })
        .collect()
}

fn engine_note(engine: Engine) -> &'static str {
    match engine {
        Engine::Local => "Runs on this PC. Private, free and offline after a one-time download.",
        Engine::Groq => "Groq Whisper with your API key. Groq may charge for usage.",
        Engine::OpenAI => "OpenAI with your API key. OpenAI may charge for usage.",
        Engine::HlasCloud => "Hlas Cloud. 5 days free, no card. Audio via Hlas to Google or Groq.",
        Engine::Gemini => {
            "Gemini with your key. Google may charge or use free-tier audio for its products."
        }
        Engine::ElevenLabs => {
            "ElevenLabs Scribe v3 with your key. ElevenLabs may charge or use audio to improve its models."
        }
    }
}

/// The API key a cloud engine in the tour needs: Credential Manager account
/// and field label. None for Local.
fn engine_key(engine: Engine) -> Option<(&'static str, &'static str)> {
    match engine {
        Engine::Groq => Some((keystore::GROQ, "Groq API key")),
        Engine::OpenAI => Some((keystore::OPENAI, "OpenAI API key")),
        Engine::Gemini => Some((keystore::GEMINI, "Gemini API key")),
        Engine::ElevenLabs => Some((keystore::ELEVENLABS, "ElevenLabs API key")),
        Engine::HlasCloud => Some((keystore::HLAS_CLOUD, "Licence key")),
        Engine::Local => None,
    }
}

impl Onboarding {
    pub fn build(theme: Rc<Theme>) -> Result<Rc<Onboarding>, NwgError> {
        let t = theme.clone();
        let w = c::window(&t, "Welcome to Hlas", (760, 500), false)?;
        let skin = Skin::new(theme, &w, ds::BG);
        let s = &*skin;
        let bitmaps = panel_bitmaps();
        s.fill(0, (0, 0, 280, 500), 0x0F0F0F);
        for (step, b) in bitmaps.iter().enumerate() {
            s.bitmap(step as u8 + 1, (0, 0, 280, 500), b);
        }

        let title = s.label(
            0,
            TITLES[0],
            (X, 32, WIDE, 40),
            &t.title,
            ds::FG,
            skin::LINE,
        );
        let subtitle = s.label(0, "", (X, 76, WIDE, 44), &t.body, ds::FG2, skin::WRAP);

        // Step 0: what Hlas is.
        let key = hotkeys::name(state::config().hotkey_vk);
        let features = [
            (
                '\u{E720}',
                format!(
                    "Hold {key} and speak. Release, and the text pastes at your cursor in any app."
                ),
            ),
            (
                '\u{E7C9}',
                format!(
                    "Quick-tap {key} to keep listening hands-free. Tap again to stop. Esc cancels."
                ),
            ),
            (
                '\u{E72E}',
                "Local by default: audio never leaves this PC. Cloud engines are opt-in."
                    .to_string(),
            ),
            (
                '\u{E945}',
                "No Hlas subscription for your own key. Your API provider may charge for usage."
                    .to_string(),
            ),
        ];
        for (i, (icon, text)) in features.iter().enumerate() {
            let y = 134 + i as i32 * 72;
            s.card(1, (X, y, WIDE, 62));
            s.glyph(1, *icon, (X + 12, y, 32, 62), ds::BRAND);
            s.label(
                1,
                text,
                (X + 52, y + 11, WIDE - 66, 42),
                &t.body,
                ds::FG,
                skin::WRAP,
            );
        }

        // Step 1: microphone.
        s.card(2, (X, 134, WIDE, 158));
        let mic_status = s.label(
            2,
            "",
            (X + 18, 134 + 14, WIDE - 36, 40),
            &t.medium,
            ds::FG,
            skin::WRAP,
        );
        s.label(
            2,
            "Microphone",
            (X + 18, 134 + 58, 100, 34),
            &t.body,
            ds::FG2,
            skin::LINE,
        );
        let mic_choice = s.combo(2, vec![], (X + 120, 134 + 58, WIDE - 138))?;
        let mic_test = s.button(
            2,
            "Test microphone",
            (X + 18, 134 + 106, 150, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let mic_meter = s.meter(2, (X + 186, 134 + 121, WIDE - 204, 4));
        let mic_privacy = s.button(
            2,
            "Open microphone privacy settings",
            (X, 304, 272, 34),
            Kind::Ghost,
            ds::BG,
        )?;
        s.label(
            2,
            "Hlas listens only while you hold the key. Windows shows a microphone icon in the taskbar while it is in use.",
            (X, 350, WIDE, 40),
            &t.small,
            ds::FG3,
            skin::WRAP,
        );

        // Step 2: engine and language.
        let engine = s.segmented(
            3,
            &[
                "Local",
                "Hlas Cloud",
                "Groq",
                "OpenAI",
                "Gemini",
                "ElevenLabs",
            ],
            (X, 134, WIDE, 36),
            0,
        )?;
        let engine_note = s.label(3, "", (X, 178, WIDE, 36), &t.small, ds::FG2, skin::WRAP);
        s.card(3, (X, 222, WIDE, 84));
        let model_status = s.label(
            LOCAL,
            "",
            (X + 18, 222 + 14, WIDE - 176, 38),
            &t.small,
            ds::FG2,
            skin::WRAP,
        );
        let model_button = s.button(
            LOCAL,
            "Download",
            (X + WIDE - 138, 222 + 14, 120, 34),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let model_meter = s.meter(LOCAL, (X + 18, 222 + 64, WIDE - 36, 4));
        let key_label = s.label(
            CLOUD,
            "API key",
            (X + 18, 222 + 12, WIDE - 36, 20),
            &t.small,
            ds::FG2,
            skin::LINE,
        );
        let trial = s.button(
            TRIAL,
            "Try 5 days free",
            (X + WIDE - 167, 229, 150, 25),
            Kind::Secondary,
            ds::SURFACE,
        )?;
        let key_input = s.input(CLOUD, (X + 18, 222 + 38, WIDE - 36, 34), true)?;
        s.label(
            3,
            "Add language",
            (X, 322, 130, 34),
            &t.body,
            ds::FG2,
            skin::LINE,
        );
        let lang_items: Vec<String> = std::iter::once(languages::AUTO)
            .chain(languages::ALL.iter().copied())
            .map(|(code, name)| format!("{name} ({code})"))
            .collect();
        let language = s.combo(3, lang_items, (X + 155, 322, WIDE - 155))?;
        s.label(
            3,
            "Preferred languages",
            (X, 366, 155, 34),
            &t.body,
            ds::FG2,
            skin::LINE,
        );
        let preferred = s.input(3, (X + 155, 366, WIDE - 155, 34), false)?;
        s.label(
            3,
            "Use codes like cs, en, sk. Multiple languages switch automatically.",
            (X, 406, WIDE, 32),
            &t.small,
            ds::FG2,
            skin::WRAP,
        );

        // Step 3: try it.
        let try_box = s.text_box(4, (X, 134, WIDE, 108), false)?;
        let last = s.label(4, "", (X, 250, WIDE, 38), &t.small, ds::FG2, skin::WRAP);
        s.card(4, (X, 296, WIDE, 60));
        s.label(
            4,
            "Start Hlas when I sign in",
            (X + 18, 296 + 10, WIDE - 96, 22),
            &t.medium,
            ds::FG,
            skin::LINE,
        );
        s.label(
            4,
            "Keep dictation ready in the tray.",
            (X + 18, 296 + 32, WIDE - 96, 18),
            &t.small,
            ds::FG3,
            skin::LINE,
        );
        let launch = s.toggle(4, X + WIDE - 58, 296 + 19, ds::SURFACE, false)?;
        s.label(
            4,
            "Add names and jargon in Settings > Vocabulary. The tray icon opens Settings, History and this tour.",
            (X, 368, WIDE, 40),
            &t.small,
            ds::FG3,
            skin::WRAP,
        );

        let updates = s.toggle(4, X + WIDE - 58, 406, ds::BG, false)?;
        s.label(
            4,
            "Check for updates at launch",
            (X, 406, WIDE - 65, 24),
            &t.small,
            ds::FG2,
            skin::LINE,
        );
        let back = s.button(0, "Back", (X, 444, 100, 36), Kind::Ghost, ds::BG)?;
        let next = s.button(
            0,
            "Continue",
            (X + WIDE - 170, 444, 170, 36),
            Kind::Primary,
            ds::BG,
        )?;
        let timer = c::timer(&w, 100)?;

        let ui = Rc::new(Onboarding {
            window: w,
            skin,
            _bitmaps: bitmaps,
            title,
            subtitle,
            mic_status,
            mic_choice,
            mic_test,
            mic_meter,
            mic_privacy,
            engine,
            engine_note,
            model_status,
            trial,
            pending: RefCell::new(None),
            updates,
            model_button,
            model_meter,
            key_label,
            key: key_input,
            language,
            preferred,
            try_box,
            last,
            launch,
            back,
            next,
            timer,
            step: Cell::new(0),
            key_account: Cell::new(None),
            drafts: RefCell::default(),
            mic_names: RefCell::new(Vec::new()),
            tester: RefCell::new(None),
            ticks: Cell::new(0),
            handler: RefCell::new(None),
        });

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
                    ui.finish(false);
                }
                E::OnButtonClick if handle == ui.trial.handle => {
                    if ui.engine() != Engine::HlasCloud
                        || ui.pending.borrow().is_some()
                        || !ui.key.text().is_empty()
                    {
                        return;
                    }
                    let (tx, rx) = std::sync::mpsc::channel();
                    ui.pending.replace(Some(rx));
                    ui.trial.set_enabled(false);
                    ui.engine_note.set_text("Starting your trial...");
                    std::thread::spawn(move || {
                        let _ = tx.send(crate::app::engine::cloud::start_trial());
                    });
                }
                E::OnButtonClick if handle == ui.next.handle => {
                    if ui.step.get() == 2 {
                        if ui.engine() == Engine::Local && !model::present() {
                            ui.engine_note
                                .set_text("Download Whisper first, use your own API key or choose Hlas Cloud.");
                            return;
                        }
                        if ui.engine() != Engine::Local && ui.key.text().trim().is_empty() {
                            ui.engine_note
                                .set_text("Enter a key or try Hlas Cloud free for 5 days.");
                            return;
                        }
                        if let Some((account, _)) = engine_key(ui.engine()) {
                            let input = ui.key.text();
                            let key = if ui.engine() == Engine::HlasCloud {
                                let Some(key) = crate::core::cloud::normalize_key(&input) else {
                                    ui.engine_note.set_text(
                                        "That does not look like a licence key (hlas_XXXXX-...).",
                                    );
                                    return;
                                };
                                key
                            } else {
                                input.trim().to_string()
                            };
                            let stored = keystore::read_key(account);
                            // A key saved earlier never blocks a returning user.
                            let unchanged = stored
                                .as_ref()
                                .is_ok_and(|s| s.as_deref() == Some(key.as_str()));
                            if let Some(problem) = (!unchanged)
                                .then(|| crate::core::keys::format_problem(ui.engine(), &key))
                                .flatten()
                            {
                                ui.engine_note.set_text(problem);
                                return;
                            }
                            let key = key.as_str();
                            let saved = match stored {
                                Ok(value) => {
                                    value.as_deref() == Some(key)
                                        || keystore::set_key(account, key).is_ok()
                                }
                                Err(_) => false,
                            };
                            if !saved {
                                ui.engine_note.set_text(
                                    "Cannot save this key. Check Credential Manager and try again.",
                                );
                                return;
                            }
                        }
                    }
                    ui.commit_step();
                    if ui.step.get() == 3 {
                        ui.finish(true);
                    } else {
                        ui.go(ui.step.get() + 1);
                    }
                }
                E::OnButtonClick if handle == ui.back.handle => {
                    if ui.step.get() == 2 {
                        ui.remember_key();
                    } else {
                        ui.commit_step();
                    }
                    ui.go(ui.step.get().saturating_sub(1));
                }
                E::OnButtonClick if handle == ui.mic_privacy.handle => {
                    shell::open(shell::MIC_PRIVACY)
                }
                E::OnButtonClick if handle == ui.mic_test.handle => ui.start_mic_test(),
                E::OnButtonClick if handle == ui.model_button.handle => {
                    if model::status().active {
                        model::cancel();
                    } else {
                        model::start();
                    }
                }
                E::OnButtonClick if ui.engine.index_of(&handle).is_some() => {
                    ui.remember_key();
                    ui.layout_engine();
                }
                E::OnTimerTick if handle == ui.timer.handle => ui.tick(),
                _ => {}
            }
        });
        *ui.handler.borrow_mut() = Some(handler);
        ui.timer.start();
        Ok(ui)
    }

    pub fn show(&self, step: usize) {
        self.go(step.min(3));
        c::present(&self.window);
    }

    fn engine(&self) -> Engine {
        ENGINES[self.skin.selected(&self.engine).min(ENGINES.len() - 1)]
    }

    fn go(&self, step: usize) {
        self.step.set(step);
        self.title.set_text(TITLES[step]);
        let key = hotkeys::name(state::config().hotkey_vk);
        let subtitle = match step {
            0 => "Hlas Free works offline with Whisper or with your own Gemini, ElevenLabs, Groq or OpenAI API key.".to_string(),
            1 => "Hlas needs the microphone. Windows controls it under Privacy & security.".to_string(),
            2 => "Hlas Free: offline Whisper or your own Gemini, ElevenLabs, Groq or OpenAI key. Hlas Cloud is optional.".to_string(),
            _ => format!("Click into the box, hold {key}, say something, release."),
        };
        self.subtitle.set_text(&subtitle);
        self.back.set_visible(step > 0);
        self.next.set_text(if step == 3 {
            "Start dictating"
        } else {
            "Continue"
        });

        let cfg = state::config();
        match step {
            1 => {
                let mut names = vec![String::new()];
                names.extend(mic::device_names());
                let labels: Vec<String> = names
                    .iter()
                    .map(|n| {
                        if n.is_empty() {
                            "Windows default".into()
                        } else {
                            n.clone()
                        }
                    })
                    .collect();
                self.mic_choice.set_collection(labels);
                self.mic_choice.set_selection(
                    names
                        .iter()
                        .position(|n| *n == cfg.input_device)
                        .or(Some(0)),
                );
                *self.mic_names.borrow_mut() = names;
                self.mic_meter.set(0.0);
            }
            2 => {
                self.skin.select(
                    &self.engine,
                    ENGINES.iter().position(|e| *e == cfg.engine).unwrap_or(0),
                );
                self.language.set_selection(Some(0));
                self.preferred.set_text(&cfg.preferred().join(", "));
            }
            3 => {
                self.skin
                    .set_on(&self.launch.handle, autostart::is_enabled());
                self.skin.set_on(&self.updates.handle, cfg.check_updates);
                self.try_box.set_focus();
            }
            _ => {}
        }
        self.layout_engine();
        self.tick();
    }

    fn remember_key(&self) {
        if let Some(account) = self.key_account.get() {
            self.drafts.borrow_mut().insert(account, self.key.text());
        }
    }

    /// Shows the current step; on the engine step, the model download for
    /// Local or the key field for a cloud engine.
    fn layout_engine(&self) {
        let step = self.step.get();
        let local = self.engine() == Engine::Local;
        let mut mask = 1u64 << (step + 1);
        if step == 2 {
            mask |= 1u64 << if local { LOCAL } else { CLOUD };
            if self.engine() == Engine::HlasCloud {
                mask |= 1u64 << TRIAL;
            }
            self.engine_note.set_text(engine_note(self.engine()));
        }
        self.skin.set_visible(mask);
        self.key_account.set(None);
        self.key.set_text("");
        if step != 2 {
            return;
        }
        if let Some((account, label)) = engine_key(self.engine()) {
            let value = self
                .drafts
                .borrow()
                .get(account)
                .cloned()
                .or_else(|| keystore::get_key(account));
            self.key.set_text(value.as_deref().unwrap_or_default());
            self.key_label.set_text(label);
            self.key_account.set(Some(account));
        }
    }

    /// Saves what the current step edits.
    fn commit_step(&self) {
        match self.step.get() {
            1 => {
                let device = self
                    .mic_choice
                    .selection()
                    .and_then(|i| self.mic_names.borrow().get(i).cloned())
                    .unwrap_or_default();
                state::update_config(|cfg| cfg.input_device = device);
                self.stop_mic_test();
            }
            2 => {
                let engine = self.engine();
                self.drafts.borrow_mut().clear();
                let index = self.language.selection().unwrap_or(0);
                let language = if index == 0 {
                    "auto".to_string()
                } else {
                    languages::ALL
                        .get(index - 1)
                        .map(|(c, _)| c.to_string())
                        .unwrap_or_else(|| "auto".into())
                };
                let codes = languages::parse_list(&self.preferred.text());
                state::update_config(|cfg| {
                    cfg.engine = engine;
                    cfg.set_preferred(codes, language);
                });
            }
            3 => {
                let on = self.skin.is_on(&self.launch.handle);
                if let Err(e) = autostart::set(on) {
                    log::error!("autostart change failed: {e}");
                }
                let updates = self.skin.is_on(&self.updates.handle);
                state::update_config(|cfg| {
                    cfg.launch_at_login = on;
                    cfg.check_updates = updates;
                });
            }
            _ => {}
        }
    }

    fn finish(&self, completed: bool) {
        if completed {
            self.commit_step();
        }
        self.stop_mic_test();
        self.drafts.borrow_mut().clear();
        self.key.set_text("");
        self.key_account.set(None);
        state::update_config(|cfg| cfg.has_onboarded = true);
        self.window.set_visible(false);
    }

    fn start_mic_test(&self) {
        self.stop_mic_test();
        let device = self
            .mic_choice
            .selection()
            .and_then(|i| self.mic_names.borrow().get(i).cloned())
            .unwrap_or_default();
        let mut m = Mic::new();
        match m.begin(&device) {
            Ok(name) => {
                self.mic_status
                    .set_text(&format!("Listening on {name}. Say something..."));
                *self.tester.borrow_mut() = Some((m, Instant::now()));
            }
            Err(e) => self
                .mic_status
                .set_text(&crate::core::errors::user_message(&e)),
        }
    }

    fn stop_mic_test(&self) {
        if let Some((mut m, _)) = self.tester.borrow_mut().take() {
            m.cancel();
        }
        self.mic_meter.set(0.0);
    }

    fn tick(&self) {
        if !self.window.visible() {
            return;
        }
        let result = self.pending.borrow().as_ref().map(|r| r.try_recv());
        if let Some(result) =
            result.filter(|r| !matches!(r, Err(std::sync::mpsc::TryRecvError::Empty)))
        {
            self.pending.replace(None);
            if self.step.get() == 2
                && self.engine() == Engine::HlasCloud
                && self.key.text().is_empty()
                && !keystore::has_key(keystore::HLAS_CLOUD)
            {
                match result {
                    Ok(Ok((key, true))) => {
                        self.key.set_text(&key);
                        self.engine_note
                            .set_text("Trial ready. Select Continue to save your key and dictate.");
                    }
                    Ok(Ok((_, false))) => self
                        .engine_note
                        .set_text("Trial ended. Choose Local or subscribe from Settings."),
                    Ok(Err(message)) => self.engine_note.set_text(&message),
                    Err(_) => self.engine_note.set_text("Trial unavailable. Try again."),
                }
            }
        }
        if self.step.get() == 2 && self.engine() == Engine::HlasCloud {
            self.trial
                .set_enabled(self.pending.borrow().is_none() && self.key.text().is_empty());
        }
        let tick = self.ticks.get().wrapping_add(1);
        self.ticks.set(tick);
        match self.step.get() {
            1 => {
                let finished = {
                    let tester = self.tester.borrow();
                    match tester.as_ref() {
                        Some((m, started)) => {
                            self.mic_meter.set(m.level());
                            started.elapsed() > Duration::from_secs(5)
                        }
                        None => false,
                    }
                };
                if finished {
                    self.stop_mic_test();
                    self.mic_status
                        .set_text("Test finished. If the bar moved, Hlas can hear you.");
                } else if self.tester.borrow().is_none() && tick % 10 == 1 {
                    let access = privacy::mic_access();
                    let devices = mic::device_names().len();
                    let text = match (access, devices) {
                        (MicAccess::Allowed, 0) => {
                            "No microphone found. Connect one, then test it.".to_string()
                        }
                        (MicAccess::Allowed, _) => {
                            "Microphone access is on. Test it to be sure.".to_string()
                        }
                        (blocked, _) => {
                            format!("{} Turn it on in the privacy settings.", blocked.message())
                        }
                    };
                    if self.mic_status.text() != text
                        && !self.mic_status.text().starts_with("Test finished")
                    {
                        self.mic_status.set_text(&text);
                    }
                }
            }
            2 => {
                if self.engine() == Engine::Local {
                    let s = model::status();
                    let (text, button, pos) = if !crate::app::engine::local::cpu_supported() {
                        (
                            "This processor cannot run the local engine. Pick Groq above."
                                .to_string(),
                            "Unavailable",
                            0,
                        )
                    } else if model::present() {
                        ("Model ready. Works offline.".to_string(), "Ready", 100)
                    } else if s.active {
                        let t = if s.verifying {
                            "Verifying...".to_string()
                        } else {
                            format!("Downloading... {}%", s.percent)
                        };
                        (t, "Cancel", s.percent as u32)
                    } else {
                        (
                            s.error.unwrap_or_else(|| {
                                format!("One-time download. Whisper {}.", model::label())
                            }),
                            "Download",
                            0,
                        )
                    };
                    self.model_status.set_text(&text);
                    if self.model_button.text() != button {
                        self.model_button.set_text(button);
                    }
                    self.model_button.set_enabled(
                        !model::present() && crate::app::engine::local::cpu_supported(),
                    );
                    self.model_meter.set(pos as f32 / 100.0);
                }
            }
            3 => {
                let text = match state::last() {
                    Some(last) => format!(
                        "Last transcript: {}",
                        last.text.chars().take(160).collect::<String>()
                    ),
                    None => String::new(),
                };
                self.last.set_text(&text);
            }
            _ => {}
        }
    }
}
