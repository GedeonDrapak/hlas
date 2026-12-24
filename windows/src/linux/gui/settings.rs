use super::common::{self, *};
use super::style::*;
use crate::app::engine::{cloud as cloud_engine, model};
use crate::app::{keystore, state};
use crate::core::cloud;
use crate::core::config::{Config, Engine, OutputMode};
use crate::core::hotkeys;
use crate::core::languages;
use crate::core::text::{format_replacements, parse_replacements};
use crate::linux::{autostart, hotkey, inject, shell};
use gtk::prelude::*;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::Duration;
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
const PRIVACY: &str = "https://hlas.dev/en/privacy/";
const CONTROL_WIDTH: i32 = 250;
const SHORTCUT_HINT: &str = "Press your shortcut, speak, press it again. In your desktop's keyboard settings, add a custom shortcut that runs this command:";
const ABOUT_HINT: &str = "Free, local, no account. Press your shortcut, speak, press it again.";
#[rustfmt::skip]
const PAGES: [(&str, &str, &str); 6] = [
    ("dictation", "Dictation", "How you talk to Hlas."),
    ("engine", "Engine", "Where speech turns into text. API keys stay in your system keyring."),
    ("cloud", "Hlas Cloud", "No model download or API keys."),
    ("vocabulary", "Vocabulary", "Help Hlas spell names, brands and jargon."),
    ("history", "History", "Stored only on this PC, never synced."),
    ("about", "About", "Dictation. Not typing."),
];
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tone {
    Plain,
    Ok,
    Error,
}
fn show(label: &gtk::Label, text: &str, tone: Tone) {
    for class in ["dim-label", "hlas-ok", "error"] {
        label.remove_css_class(class);
    }
    label.add_css_class(match tone {
        Tone::Plain => "dim-label",
        Tone::Ok => "hlas-ok",
        Tone::Error => "error",
    });
    label.set_label(text);
}
struct SettingsWindow {
    window: gtk::Window,
    shortcut: Shortcut,
    portal_hint: gtk::Label,
    about_hint: gtk::Label,
    language: gtk::DropDown,
    favorites: gtk::Entry,
    microphone: Rc<Microphones>,
    smart: gtk::ToggleButton,
    transcript: gtk::ToggleButton,
    launch: gtk::Switch,
    launch_error: gtk::Label,
    forget_paste: gtk::Button,
    engines: EnginePicker,
    model: ModelCard,
    memory: gtk::DropDown,
    wayland_paste: gtk::Switch,
    local_choice: gtk::DropDown,
    live: gtk::Switch,
    api_keys: [Rc<SecretField>; 4],
    cloud_key: Rc<SecretField>,
    cloud_note: gtk::Label,
    cloud_trial: gtk::Button,
    cloud_check: gtk::Button,
    requests: common::Requests,
    trial_pending: Cell<bool>,
    saving: Cell<bool>,
    save_button: gtk::Button,
    vocabulary: gtk::TextBuffer,
    replacements: gtk::TextBuffer,
    history_on: gtk::Switch,
    offline_on: gtk::Switch,
    updates_on: gtk::Switch,
    hotkey: gtk::DropDown,
    retention: gtk::DropDown,
    clear_history: gtk::Button,
    status: gtk::Label,
    clear_armed: Cell<bool>,
    timer: VisibleTimer,
    baseline: RefCell<Config>,
}
thread_local! {
    static WINDOW: RefCell<Option<Rc<SettingsWindow>>> = const { RefCell::new(None) };
}
pub(super) fn present() {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    if !ui.window.is_visible() && !ui.saving.get() {
        ui.load();
    }
    ui.window.present();
    VisibleTimer::start(
        &ui,
        Duration::from_millis(400),
        |ui| (&ui.window, &ui.timer),
        |ui| {
            ui.refresh_shortcuts();
            ui.model.refresh();
            ui.local_choice.set_sensitive(!model::status().active);
            ui.local_choice
                .set_selected(u32::from(model::large_selected()));
            ui.live.set_active(state::config().live_phrases);
            ui.refresh_trial();
        },
    );
}
fn dropdown(items: &[&str]) -> gtk::DropDown {
    let choice = gtk::DropDown::from_strings(items);
    choice.set_size_request(CONTROL_WIDTH, -1);
    choice
}
fn page(stack: &gtk::Stack, index: usize, content: &[&dyn AsRef<gtk::Widget>]) {
    let (name, title, detail) = PAGES[index];
    let body = vbox(14);
    body.set_margin_top(20);
    body.set_margin_bottom(16);
    body.set_margin_start(28);
    body.set_margin_end(28);
    let head = column(2, &[&label(title, "hlas-heading"), &dim(detail)]);
    body.append(&head);
    for widget in content {
        body.append(widget.as_ref());
    }
    let scroll = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .child(&body)
        .build();
    stack.add_titled(&scroll, Some(name), title);
}
fn build() -> Rc<SettingsWindow> {
    let window = window("Hlas Settings", 780, 540);
    let stack = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .vexpand(true)
        .hexpand(true)
        .build();
    let portal_hint = dim("");
    portal_hint.set_visible(false);
    let shortcut = Shortcut::new("Keyboard shortcut", SHORTCUT_HINT);
    let language = common::language_choice();
    language.set_size_request(CONTROL_WIDTH, -1);
    let favorites = gtk::Entry::new();
    favorites.set_size_request(CONTROL_WIDTH, -1);
    let microphone = Microphones::new();
    microphone.choice.set_size_request(CONTROL_WIDTH, -1);
    let key_names: Vec<&str> = hotkeys::KEYS.iter().map(|k| k.name()).collect();
    let hotkey = dropdown(&key_names);
    let hotkey_card = section(&[&row(
        "Hold to talk",
        "Hold the key, speak, release.",
        &hotkey,
    )]);
    // On Wayland the desktop owns the shortcut and its settings change it.
    hotkey_card.set_visible(crate::linux::hotkey::has_key_picker());
    let speech = section(&[
        &row("Add language", "", &language),
        &separator(),
        &row("Preferred languages", "", &favorites),
        &separator(),
        &row("Microphone", "", &microphone.choice),
    ]);
    let (output, output_buttons) = segmented(&["Transcript", "Smart text"]);
    output.set_size_request(CONTROL_WIDTH, -1);
    let output_card = section(&[
        &row("Output", "", &output),
        &dim("Smart text cleans up punctuation and turns spoken lists into bullets. Smart text sends the transcript to your OpenAI, Groq or Hlas Cloud account - also with Local."),
    ]);
    let (system, launch, launch_error) = launch_control();
    system.append(&separator());
    let wayland_paste = gtk::Switch::new();
    if std::env::var_os("WAYLAND_DISPLAY").is_some() {
        system.append(&row(
            "Auto-paste on Wayland",
            "May insert into another window if you switch apps. Off shows text for review.",
            &wayland_paste,
        ));
        system.append(&separator());
    }
    let forget_paste = button("Forget", "");
    system.append(&row(
        "Paste permission",
        "Saved when you allow Hlas to paste. Forget it and Hlas asks again before the next paste.",
        &forget_paste,
    ));
    page(
        &stack,
        0,
        &[
            &portal_hint,
            &hotkey_card,
            &shortcut.widget,
            &speech,
            &output_card,
            &system,
        ],
    );
    let engines = EnginePicker::new(&Engine::ALL);
    let live = gtk::Switch::new();
    live.set_active(state::config().live_phrases);
    live.connect_active_notify(|toggle| {
        if toggle.is_active() != state::config().live_phrases {
            state::update_config(|c| c.live_phrases = toggle.is_active());
        }
    });
    let live_row = row(
        "Send phrases while speaking",
        "Esc cannot recall audio already sent.",
        &live,
    );
    let engine_card = section(&[&engines.widget, &live_row]);
    let model = ModelCard::new();
    model.widget.append(&separator());
    let local_choice = dropdown(&["Turbo · 574 MB", "Large v3 · 1.08 GB"]);
    local_choice.set_selected(u32::from(model::large_selected()));
    local_choice.connect_selected_notify(|choice| {
        let large = choice.selected() == 1;
        if large != model::large_selected() && !model::status().active {
            state::update_config(|c| c.large_model = large);
        }
    });
    model
        .widget
        .append(&row("Whisper model", "", &local_choice));
    model.widget.append(&separator());
    let memory_names: Vec<&str> = MEMORY.iter().map(|(_, name)| *name).collect();
    let memory = dropdown(&memory_names);
    model.widget.append(&row("Model memory", "", &memory));
    let groq_key = SecretField::new(keystore::GROQ, CONTROL_WIDTH);
    let openai_key = SecretField::new(keystore::OPENAI, CONTROL_WIDTH);
    let gemini_key = SecretField::new(keystore::GEMINI, CONTROL_WIDTH);
    let elevenlabs_key = SecretField::new(keystore::ELEVENLABS, CONTROL_WIDTH);
    let api_rows = [
        row("Groq API key", "", &groq_key.widget),
        row("OpenAI API key", "", &openai_key.widget),
        row(
            "Gemini API key",
            "Google may use audio from free-tier API keys to improve its products.",
            &gemini_key.widget,
        ),
        row(
            "ElevenLabs API key",
            "One key for dictation and meetings, with up to 32 speakers.",
            &elevenlabs_key.widget,
        ),
    ];
    let keys_card = section(&[&api_rows[0], &api_rows[1], &api_rows[2], &api_rows[3]]);
    let cloud_hint = dim("Open Hlas Cloud in the sidebar for a trial or licence.");
    let show_engine = {
        let local = model.widget.clone();
        let keys = keys_card.clone();
        let cloud = cloud_hint.clone();
        move |engine: Engine| {
            live_row.set_visible(matches!(engine, Engine::Gemini | Engine::HlasCloud));
            local.set_visible(engine == Engine::Local);
            keys.set_visible(matches!(
                engine,
                Engine::Groq | Engine::OpenAI | Engine::Gemini | Engine::ElevenLabs
            ));
            cloud.set_visible(engine == Engine::HlasCloud);
            for (provider, field) in [
                Engine::Groq,
                Engine::OpenAI,
                Engine::Gemini,
                Engine::ElevenLabs,
            ]
            .iter()
            .zip(&api_rows)
            {
                field.set_visible(engine == *provider);
            }
        }
    };
    show_engine(engines.selected());
    for (button, engine) in engines.buttons.iter().zip(Engine::ALL) {
        let show = show_engine.clone();
        button.connect_toggled(move |b| {
            if b.is_active() {
                show(engine);
            }
        });
    }
    page(
        &stack,
        1,
        &[&engine_card, &model.widget, &keys_card, &cloud_hint],
    );
    let cloud_key = SecretField::new(keystore::HLAS_CLOUD, CONTROL_WIDTH);
    let cloud_note = dim("");
    cloud_note.set_hexpand(true);
    let cloud_check = button("Check", "");
    cloud_check.set_size_request(110, -1);
    cloud_check.set_valign(gtk::Align::Center);
    let check_row = line(18, &[&cloud_note, &cloud_check]);
    let licence_card = section(&[
        &row("Licence key", "", &cloud_key.widget),
        &separator(),
        &check_row,
    ]);
    let cloud_terms = dim(
        "EUR 35 a year + VAT: dictation up to 3 hours/day, 30 hours of audio files a year. Audio goes via Hlas to Google or Groq, files to ElevenLabs. Smart text uses Groq.",
    );
    let cloud_trial = button("Try free for 5 days", "hlas-primary");
    let cloud_buy = button("Get Hlas Cloud", "");
    let cloud_manage = button("Manage subscription", "");
    let cloud_buttons = line(10, &[&cloud_trial, &cloud_buy, &cloud_manage]);
    page(&stack, 2, &[&licence_card, &cloud_terms, &cloud_buttons]);
    let mut areas = Vec::new();
    let mut cards = Vec::new();
    for (name, help) in [
        ("Words to recognize", "One per line: names, brands, jargon."),
        ("Replacements", "One per line:   eden makers => Edenmakers"),
    ] {
        let head = column(2, &[&bold(name), &dim(help)]);
        let (scroll, view) = text_area(114, true);
        let card = section(&[&head, &scroll]);
        areas.push(view.buffer());
        cards.push(card);
    }
    page(&stack, 3, &[&cards[0], &cards[1]]);
    let replacements = areas.pop().expect("two text areas");
    let vocabulary = areas.pop().expect("two text areas");
    let history_on = gtk::Switch::new();
    let retention_names: Vec<&str> = RETENTION.iter().map(|(_, name)| *name).collect();
    let retention = dropdown(&retention_names);
    let history_card = section(&[
        &row(
            "Save dictation history",
            "Search, copy and reformat past dictations.",
            &history_on,
        ),
        &separator(),
        &row("Keep history", "", &retention),
    ]);
    let open_history = button("Open history", "");
    let clear_history = button("Clear history", "hlas-danger");
    let history_buttons = line(10, &[&open_history, &clear_history]);
    let offline_on = gtk::Switch::new();
    let offline_card = section(&[&row(
        "Offline only",
        "Local Whisper and plain transcripts. No audio or text leaves this PC.",
        &offline_on,
    )]);
    page(&stack, 4, &[&history_card, &history_buttons, &offline_card]);
    // Also works in an unpacked AppImage, without a desktop icon cache.
    let mark = gtk::gdk::MemoryTexture::new(
        32,
        32,
        gtk::gdk::MemoryFormat::R8g8b8a8,
        &gtk::glib::Bytes::from_static(include_bytes!("../../../assets/tray-idle.rgba")),
        128,
    );
    let logo = gtk::Image::from_paintable(Some(&mark));
    logo.set_pixel_size(40);
    logo.set_valign(gtk::Align::Start);
    let about_hint = dim(ABOUT_HINT);
    let about_text = column(
        2,
        &[
            &bold(&format!("Hlas for Linux {}", env!("CARGO_PKG_VERSION"))),
            &about_hint,
        ],
    );
    let about_head = line(16, &[&logo, &about_text]);
    let open_log = button("Log folder", "");
    let privacy = button("Privacy", "");
    let updates = button("Check for updates", "");
    let about_buttons = line(10, &[&open_log, &privacy, &updates]);
    let about = section(&[&about_head, &about_buttons]);
    let updates_on = gtk::Switch::new();
    let updates_card = section(&[&row(
        "Check for updates at launch",
        "Reads one small file from hlas.dev. You decide when to install.",
        &updates_on,
    )]);
    page(&stack, 5, &[&about, &updates_card]);
    let sidebar = vbox(6);
    sidebar.add_css_class("hlas-sidebar");
    sidebar.set_size_request(200, -1);
    let brand_logo = gtk::Image::from_paintable(Some(&mark));
    brand_logo.set_pixel_size(26);
    let brand = line(10, &[&brand_logo, &label("HLAS", "hlas-title")]);
    brand.set_margin_top(20);
    brand.set_margin_start(20);
    sidebar.append(&brand);
    let tagline = label("Dictation. Not typing.", "");
    tagline.add_css_class("hlas-ok");
    tagline.set_margin_start(20);
    tagline.set_margin_bottom(12);
    sidebar.append(&tagline);
    let nav = gtk::StackSidebar::new();
    nav.set_stack(&stack);
    nav.set_vexpand(true);
    sidebar.append(&nav);
    let version = dim(&format!("Version {}", env!("CARGO_PKG_VERSION")));
    version.set_margin_start(20);
    version.set_margin_bottom(14);
    sidebar.append(&version);
    let status = dim("");
    status.set_hexpand(true);
    let save = button("Save", "hlas-primary");
    save.set_size_request(120, -1);
    save.set_valign(gtk::Align::Center);
    let footer = line(12, &[&status, &save]);
    footer.set_margin_top(10);
    footer.set_margin_bottom(14);
    footer.set_margin_start(28);
    footer.set_margin_end(28);
    let main = column(0, &[&stack, &separator(), &footer]);
    main.set_hexpand(true);
    let root = line(
        0,
        &[
            &sidebar,
            &gtk::Separator::new(gtk::Orientation::Vertical),
            &main,
        ],
    );
    window.set_child(Some(&root));
    let mut output_buttons = output_buttons.into_iter();
    let transcript = output_buttons.next().expect("two output buttons");
    let smart = output_buttons.next().expect("two output buttons");
    let ui = Rc::new(SettingsWindow {
        window,
        shortcut,
        portal_hint,
        about_hint,
        language,
        favorites,
        microphone,
        smart,
        transcript,
        launch,
        launch_error,
        forget_paste,
        engines,
        model,
        memory,
        wayland_paste,
        local_choice,
        live,
        api_keys: [groq_key, openai_key, gemini_key, elevenlabs_key],
        cloud_key,
        cloud_note,
        cloud_trial,
        cloud_check: cloud_check.clone(),
        requests: common::Requests::default(),
        trial_pending: Cell::new(false),
        saving: Cell::new(false),
        save_button: save.clone(),
        vocabulary,
        replacements,
        history_on,
        offline_on,
        updates_on,
        hotkey,
        retention,
        clear_history,
        status,
        clear_armed: Cell::new(false),
        timer: VisibleTimer::default(),
        baseline: RefCell::new(Config::default()),
    });
    let on = |button: &gtk::Button, action: fn(&Rc<SettingsWindow>)| {
        common::on_click(&ui, button, action)
    };
    on(&save, |ui| ui.save());
    on(&ui.forget_paste, |ui| ui.forget_paste());
    on(&cloud_check, |ui| ui.check_cloud());
    on(&ui.cloud_trial, |ui| ui.start_trial());
    on(&cloud_manage, |ui| ui.manage_cloud());
    on(&ui.clear_history, |ui| ui.clear_history());
    on(&cloud_buy, |ui| ui.buy_cloud());
    on(&open_history, |_| super::history::present());
    on(&open_log, |_| {
        if let Ok(dir) = Config::dir() {
            shell::open(&dir.to_string_lossy());
        }
    });
    on(&privacy, |_| shell::open(PRIVACY));
    on(&updates, |_| crate::app::update::check_in_background(true));
    let weak = Rc::downgrade(&ui);
    ui.cloud_key.entry.connect_changed(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.refresh_trial();
            show(
                &ui.cloud_note,
                "Licence changed. Use Check to verify it.",
                Tone::Plain,
            );
        }
    });
    ui
}
impl SettingsWindow {
    fn refresh_shortcuts(&self) {
        let trigger = hotkey::portal_trigger();
        self.portal_hint.set_visible(trigger.is_some());
        if let Some(trigger) = trigger {
            self.portal_hint.set_label(&format!(
                "Hold {trigger} to dictate. Change it in your desktop's keyboard settings."
            ));
            self.shortcut.set_hint("You can also toggle dictation with a custom shortcut. In your desktop's keyboard settings, add one that runs this command:");
            self.about_hint.set_label("Free, local, no account. Hold your shortcut to dictate, or tap for hands-free dictation.");
        } else {
            self.shortcut.set_hint(SHORTCUT_HINT);
            self.about_hint.set_label(ABOUT_HINT);
        }
    }

    fn load(self: &Rc<Self>) {
        self.requests.begin();
        let cfg = state::config();
        self.shortcut.refresh();
        self.refresh_shortcuts();
        self.sync_tray_choices(&cfg);
        let ui = self.clone();
        self.microphone
            .scan(&self.window, &cfg.input_device, move |result| {
                if let Err(message) = result {
                    show(&ui.status, message, Tone::Error);
                }
            });
        self.launch.set_active(autostart::is_enabled());
        self.launch_error.set_visible(false);
        self.forget_paste
            .set_sensitive(inject::paste_permission_saved());
        self.local_choice
            .set_selected(u32::from(model::large_selected()));
        self.live.set_active(cfg.live_phrases);
        self.memory
            .set_selected(index_of(&MEMORY, cfg.model_keep_alive_secs, 1));
        for key in &self.api_keys {
            key.load(&self.window, |_| {});
        }
        let ui = self.clone();
        self.cloud_key.load(&self.window, move |loaded| {
            if loaded && ui.cloud_key.has_key() {
                ui.check_cloud();
            }
        });
        self.refresh_trial();
        show(
            &self.cloud_note,
            "Use Check to verify your licence.",
            Tone::Plain,
        );
        self.vocabulary.set_text(&cfg.vocabulary.join("\n"));
        self.replacements
            .set_text(&format_replacements(&cfg.replacements));
        self.history_on.set_active(cfg.history_enabled);
        self.wayland_paste.set_active(cfg.wayland_paste);
        self.offline_on.set_active(cfg.offline_only);
        self.updates_on.set_active(cfg.check_updates);
        self.hotkey.set_selected(
            hotkeys::KEYS
                .iter()
                .position(|k| k.to_vk() == cfg.hotkey_vk)
                .unwrap_or(0) as u32,
        );
        self.retention
            .set_selected(index_of(&RETENTION, cfg.history_retention_days, 0));
        self.clear_armed.set(false);
        self.clear_history.set_label("Clear history");
        show(&self.status, "", Tone::Plain);
        self.model.refresh();
        *self.baseline.borrow_mut() = self.form_config();
    }
    fn sync_tray_choices(&self, cfg: &Config) {
        self.engines.select(cfg.engine);
        self.language.set_selected(language_index("auto"));
        self.favorites.set_text(&cfg.preferred().join(", "));
        if cfg.output_mode == OutputMode::Smart {
            self.smart.set_active(true);
        } else {
            self.transcript.set_active(true);
        }
    }
    fn form_config(&self) -> Config {
        let mut cfg = Config {
            engine: self.engines.selected(),
            output_mode: if self.smart.is_active() {
                OutputMode::Smart
            } else {
                OutputMode::Transcript
            },
            input_device: self.microphone.selected(),
            model_keep_alive_secs: value_at(&MEMORY, self.memory.selected(), 180),
            vocabulary: parse_vocabulary(&buffer_text(&self.vocabulary)),
            replacements: parse_replacements(&buffer_text(&self.replacements)),
            history_retention_days: value_at(&RETENTION, self.retention.selected(), 0),
            history_enabled: self.history_on.is_active(),
            wayland_paste: self.wayland_paste.is_active(),
            offline_only: self.offline_on.is_active(),
            check_updates: self.updates_on.is_active(),
            hotkey_vk: hotkeys::KEYS
                .get(self.hotkey.selected() as usize)
                .copied()
                .unwrap_or(hotkeys::Key::DEFAULT)
                .to_vk(),
            launch_at_login: self.launch.is_active(),
            ..Config::default()
        };
        cfg.set_preferred(
            languages::parse_list(&self.favorites.text()),
            language_at(self.language.selected()),
        );
        cfg
    }
    fn forget_paste(&self) {
        let (text, tone) = match inject::forget_paste_permission() {
            Ok(()) => (
                "Paste permission forgotten. Hlas asks again before the next paste.",
                Tone::Ok,
            ),
            Err(e) => {
                log::error!("could not remove the paste permission: {}", e.kind());
                ("Could not forget the paste permission.", Tone::Error)
            }
        };
        show(&self.status, text, tone);
        self.forget_paste
            .set_sensitive(inject::paste_permission_saved());
    }
    fn clear_history(&self) {
        if self.clear_armed.replace(!self.clear_armed.get()) {
            state::clear_history();
            self.clear_history.set_label("Clear history");
            show(&self.status, "History cleared.", Tone::Plain);
        } else {
            self.clear_history.set_label("Click again to clear");
        }
    }
    fn accepts(&self, request: u64, revision: u64) -> bool {
        self.requests
            .accepts(request, revision, self.cloud_key.revision())
    }
    fn refresh_trial(&self) {
        self.cloud_trial.set_sensitive(
            self.cloud_key.empty_ready() && !self.trial_pending.get() && !self.saving.get(),
        );
        self.cloud_check.set_sensitive(!self.trial_pending.get());
    }
    fn check_cloud(self: &Rc<Self>) {
        if self.trial_pending.get() {
            return;
        }
        let key = match licence_key(&self.cloud_key.entry.text()) {
            Ok(key) => key,
            Err(message) => {
                show(&self.cloud_note, message, Tone::Error);
                return;
            }
        };
        let request = self.requests.begin();
        let revision = self.cloud_key.revision();
        show(&self.cloud_note, "Checking...", Tone::Plain);
        let ui = self.clone();
        common::background(
            move || match cloud_engine::account(&key) {
                Ok(status) => cloud::describe(&status),
                Err(e) => crate::core::errors::user_message(&e),
            },
            move |result| {
                if !ui.accepts(request, revision) {
                    return;
                }
                let text = result.unwrap_or_else(str::to_string);
                show(&ui.cloud_note, &text, licence_tone(&text));
            },
        );
    }
    fn start_trial(self: &Rc<Self>) {
        if !self.cloud_key.empty_ready() || self.trial_pending.get() || self.saving.get() {
            return;
        }
        let request = self.requests.begin();
        let revision = self.cloud_key.revision();
        let requested_generation = state::generation();
        self.trial_pending.set(true);
        self.refresh_trial();
        show(&self.cloud_note, "Starting your free trial...", Tone::Plain);
        let ui = self.clone();
        common::background(cloud_engine::start_trial, move |result| {
            if !ui.accepts(request, revision) || !ui.cloud_key.empty_ready() {
                ui.trial_pending.set(false);
                ui.refresh_trial();
                return;
            }
            let (key, active) = match result.map_err(str::to_string).and_then(|r| r) {
                Ok(trial) => trial,
                Err(message) => {
                    show(&ui.cloud_note, &message, Tone::Error);
                    ui.trial_pending.set(false);
                    ui.refresh_trial();
                    return;
                }
            };
            ui.cloud_key.edit(&key);
            let revision = ui.cloud_key.revision();
            let ui = ui.clone();
            common::save_secrets(vec![ui.cloud_key.clone()], move |saved| {
                ui.trial_pending.set(false);
                ui.refresh_trial();
                if !ui.accepts(request, revision) {
                    return;
                }
                if saved {
                    if should_switch_trial(active, requested_generation, state::generation()) {
                        state::update_config(|cfg| {
                            cfg.engine = Engine::HlasCloud;
                        });
                        ui.engines.select(Engine::HlasCloud);
                        ui.baseline.borrow_mut().engine = Engine::HlasCloud;
                    }
                    ui.check_cloud();
                } else {
                    show(
                        &ui.cloud_note,
                        "Trial licence was not saved. See the key field.",
                        Tone::Error,
                    );
                }
            });
        });
    }
    fn buy_cloud(&self) {
        let key = cloud::normalize_key(&self.cloud_key.entry.text());
        std::thread::spawn(move || shell::open(&cloud_engine::buy_url(key.as_deref())));
    }
    fn manage_cloud(&self) {
        let key = cloud::normalize_key(&self.cloud_key.entry.text());
        std::thread::spawn(move || {
            let url = key
                .and_then(|k| cloud_engine::portal_url(&k))
                .and_then(|url| trusted_portal_url(&url))
                .unwrap_or_else(|| cloud::PORTAL_LOGIN_URL.to_string());
            shell::open(&url);
        });
    }
    fn apply_launch(&self, wanted: bool) -> (bool, bool) {
        let failed = !common::set_launch(wanted, &self.launch_error);
        let actual = if failed {
            autostart::is_enabled()
        } else {
            wanted
        };
        self.launch.set_active(actual);
        (actual, failed)
    }
    fn save(self: &Rc<Self>) {
        if self.saving.replace(true) {
            return;
        }
        self.save_button.set_sensitive(false);
        self.refresh_trial();
        let mut edited = self.form_config();
        let cloud_text = self.cloud_key.entry.text();
        let cloud_typo =
            cloud::normalize_key(&cloud_text).is_none() && !cloud_text.trim().is_empty();
        let launch_failed = if edited.launch_at_login != self.baseline.borrow().launch_at_login {
            let (actual, failed) = self.apply_launch(edited.launch_at_login);
            edited.launch_at_login = actual;
            failed
        } else {
            false
        };
        state::update_config(|cfg| {
            state::apply_settings_changes(cfg, &self.baseline.borrow(), &edited);
        });
        let saved = state::config();
        let engine = saved.engine;
        self.sync_tray_choices(&saved);
        *self.baseline.borrow_mut() = self.form_config();
        show(&self.status, "Saving...", Tone::Plain);
        let ui = self.clone();
        common::save_secrets(
            vec![
                self.api_keys[0].clone(),
                self.api_keys[1].clone(),
                self.api_keys[2].clone(),
                self.api_keys[3].clone(),
                self.cloud_key.clone(),
            ],
            move |saved| {
                ui.saving.set(false);
                ui.save_button.set_sensitive(true);
                ui.refresh_trial();
                let (text, tone) = if saved {
                    save_status(
                        engine,
                        cloud_typo,
                        launch_failed,
                        |account| match account {
                            keystore::GROQ => ui.api_keys[0].has_key(),
                            keystore::OPENAI => ui.api_keys[1].has_key(),
                            keystore::GEMINI => ui.api_keys[2].has_key(),
                            keystore::ELEVENLABS => ui.api_keys[3].has_key(),
                            _ => ui.cloud_key.has_key(),
                        },
                        || model::present() || model::status().active,
                    )
                } else {
                    ("Settings saved, but some keys could not be read or saved. See the key fields.", Tone::Error)
                };
                show(&ui.status, text, tone);
            },
        );
    }
}
fn index_of<T: PartialEq>(items: &[(T, &str)], value: T, fallback: u32) -> u32 {
    items
        .iter()
        .position(|(v, _)| *v == value)
        .map_or(fallback, |i| i as u32)
}
fn value_at<T: Copy>(items: &[(T, &str)], index: u32, fallback: T) -> T {
    items
        .get(index as usize)
        .map_or(fallback, |(value, _)| *value)
}
fn parse_vocabulary(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(String::from)
        .collect()
}
fn licence_key(text: &str) -> Result<String, &'static str> {
    cloud::normalize_key(text).ok_or(if text.trim().is_empty() {
        "No licence yet."
    } else {
        "That does not look like a licence key (hlas_XXXXX-...)."
    })
}
fn licence_tone(text: &str) -> Tone {
    if text.starts_with("Active") {
        Tone::Ok
    } else {
        Tone::Error
    }
}
fn save_status(
    engine: Engine,
    cloud_typo: bool,
    launch_failed: bool,
    has_key: impl Fn(&str) -> bool,
    model_ready: impl Fn() -> bool,
) -> (&'static str, Tone) {
    let text = match engine {
        _ if cloud_typo => "Saved, but the Hlas Cloud licence key looks wrong. Paste it again.",
        _ if launch_failed => {
            "Saved, but launch at login could not be changed. See the Dictation page."
        }
        Engine::HlasCloud if !has_key(keystore::HLAS_CLOUD) => {
            "Saved. Add your licence on the Hlas Cloud page."
        }
        Engine::Groq if !has_key(keystore::GROQ) => "Saved. Add a Groq key to use Groq.",
        Engine::OpenAI if !has_key(keystore::OPENAI) => "Saved. Add an OpenAI key to use OpenAI.",
        Engine::Gemini if !has_key(keystore::GEMINI) => "Saved. Add a Gemini key to use Gemini.",
        Engine::ElevenLabs if !has_key(keystore::ELEVENLABS) => {
            "Saved. Add an ElevenLabs key to use ElevenLabs."
        }
        Engine::Local if !model_ready() => "Saved. Download the model to use the local engine.",
        _ => return ("Saved.", Tone::Ok),
    };
    (text, Tone::Error)
}
fn trusted_portal_url(text: &str) -> Option<String> {
    let url = reqwest::Url::parse(text).ok()?;
    (url.scheme() == "https"
        && url.host_str() == Some("billing.stripe.com")
        && url.username().is_empty()
        && url.password().is_none()
        && url.port_or_known_default() == Some(443))
    .then(|| url.to_string())
}
/// Any intervening save cancels the trial's automatic engine switch.
fn should_switch_trial(active: bool, requested: u64, current: u64) -> bool {
    active && requested == current
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trial_respects_activity_and_later_saves() {
        for requested in [1, 2, u64::MAX] {
            for current in [1, 2, u64::MAX] {
                assert!(!should_switch_trial(false, requested, current));
                assert_eq!(
                    should_switch_trial(true, requested, current),
                    requested == current
                );
            }
        }
    }
    #[test]
    fn forms_and_validation() {
        for (value, expected) in [(600, 2), (42, 1)] {
            assert_eq!(index_of(&MEMORY, value, 1), expected);
        }
        for (value, expected) in [(7, 2), (5, 0)] {
            assert_eq!(index_of(&RETENTION, value, 0), expected);
        }
        for (index, expected) in [(0, 0), (u32::MAX, 180)] {
            assert_eq!(value_at(&MEMORY, index, 180), expected);
        }
        for (index, expected) in [(3, 30), (9, 0)] {
            assert_eq!(value_at(&RETENTION, index, 0), expected);
        }
        for (text, expected) in [
            ("  Edenmakers \n\n\tHlas\n  \n", vec!["Edenmakers", "Hlas"]),
            ("", vec![]),
        ] {
            assert_eq!(parse_vocabulary(text), expected);
        }
        for (text, tone) in [
            ("Active until 1 Jan 2027.", Tone::Ok),
            ("Active: free trial, 30 minutes a day.", Tone::Ok),
            ("This licence key was not recognised.", Tone::Error),
        ] {
            assert_eq!(licence_tone(text), tone);
        }
        assert_eq!(licence_key("  "), Err("No licence yet."));
        let invalid = "That does not look like a licence key (hlas_XXXXX-...).";
        assert_eq!(licence_key("hlas_123"), Err(invalid));
        let normalized = licence_key("abcde fgh12 34567 89abc defgh").unwrap();
        assert_eq!(normalized, "hlas_ABCDE-FGH12-34567-89ABC-DEFGH");
        #[rustfmt::skip]
        let errors = [
            ("Launch at login needs Hlas installed from the .deb", "Launch at login needs Hlas installed from the .deb."),
            ("writing /x: Permission denied", "Could not change launch at login: writing /x: Permission denied"),
        ];
        for (error, expected) in errors {
            assert_eq!(launch_error_text(error), expected);
        }
    }
    #[test]
    fn portal_origin_and_selected_engine_warnings() {
        for (url, accepted) in [
            (cloud::PORTAL_LOGIN_URL, true),
            ("https://billing.stripe.com/p/session/test", true),
            ("http://billing.stripe.com/p", false),
            ("https://billing.stripe.com.evil.test/p", false),
            ("https://evil.test/p", false),
            ("file:///tmp/x", false),
            ("https://user@billing.stripe.com/p", false),
            ("https://billing.stripe.com:444/p", false),
            ("not a URL", false),
        ] {
            assert_eq!(trusted_portal_url(url).is_some(), accepted, "{url}");
        }
        use Engine::*;
        for (engine, typo, launch, key, model, expected) in [
            (Local, false, false, false, true, "Saved."),
            (Local, false, false, true, false, "Download the model"),
            (Groq, false, false, false, true, "Add a Groq key"),
            (OpenAI, false, false, false, true, "Add an OpenAI key"),
            (Gemini, false, false, false, true, "Add a Gemini key"),
            (
                ElevenLabs,
                false,
                false,
                false,
                true,
                "Add an ElevenLabs key",
            ),
            (HlasCloud, false, false, false, true, "Add your licence"),
            (HlasCloud, false, false, true, false, "Saved."),
            (Groq, true, true, true, true, "licence key looks wrong"),
            (Groq, false, true, true, true, "launch at login"),
        ] {
            let (text, tone) = save_status(engine, typo, launch, |_| key, || model);
            assert!(text.contains(expected), "{engine:?}: {text}");
            let expected_tone = if expected == "Saved." {
                Tone::Ok
            } else {
                Tone::Error
            };
            assert_eq!(tone, expected_tone);
        }
        let text = save_status(OpenAI, false, false, |a| a == keystore::GROQ, || true).0;
        assert!(text.contains("Add an OpenAI key"));
    }
}
