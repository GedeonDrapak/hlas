//! "Hlas Settings": a sidebar (Dictation, Engine, Hlas Cloud, Vocabulary,
//! History, About) and one scrolling page of cards at a time, ported from
//! `win/ui/settings.rs`. Like on Windows nothing is written until Save,
//! except the model button, the Hlas Cloud buttons, a successful trial and
//! "Forget" for the paste permission, which are actions of their own.
//!
//! Linux differences: a keyboard shortcut card (`hlas --toggle`) replaces the
//! push-to-talk key, and `hotkey_vk` is left as it is.

use super::{common, style};
use crate::app::engine::model;
use crate::app::{keystore, mic, state};
use crate::core::cloud;
use crate::core::config::{Config, Engine, OutputMode};
use crate::core::languages;
use crate::core::text::{format_replacements, parse_replacements};
use crate::linux::{autostart, inject, shell};
use common::{
    language_at, language_index, language_items, mic_choices, ModelCard, SecretField, VisibleTimer,
};
use gtk::{glib, prelude::*};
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
/// Same order as the engine buttons.
const ENGINES: [Engine; 4] = Engine::ALL;
const ENGINE_NAMES: [&str; 4] = ["On this PC", "Hlas Cloud", "Groq", "OpenAI"];
/// Same page as `win::shell::PRIVACY`.
const PRIVACY: &str = "https://hlas.dev/en/privacy/";
/// Width of the controls on the right of a row, as on Windows.
const CONTROL_WIDTH: i32 = 250;

/// (stack name, title, line under the title)
const PAGES: [(&str, &str, &str); 6] = [
    ("dictation", "Dictation", "How you talk to Hlas."),
    (
        "engine",
        "Engine",
        "Where speech turns into text. API keys stay in your system keyring.",
    ),
    (
        "cloud",
        "Hlas Cloud",
        "Unlimited dictation without keys or a model download.",
    ),
    (
        "vocabulary",
        "Vocabulary",
        "Help Hlas spell names, brands and jargon.",
    ),
    (
        "history",
        "History",
        "Stored only on this PC, never synced.",
    ),
    ("about", "About", "Dictation. Not typing."),
];

fn engine_note(engine: Engine) -> &'static str {
    match engine {
        Engine::Local => {
            "Runs on this PC. Private, free and offline after a one-time 574 MB download."
        }
        Engine::HlasCloud => {
            "Hlas Cloud. Unlimited dictation for EUR 35 a year, no keys. Add your licence on the Hlas Cloud page."
        }
        Engine::Groq => "Groq cloud. The fastest, about $3 a month with your own key.",
        Engine::OpenAI => {
            "OpenAI cloud. Best accuracy and vocabulary, about $8 a month with your own key."
        }
    }
}

/// Colour of a status line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tone {
    Plain,
    Ok,
    Error,
}

fn set_tone(label: &gtk::Label, tone: Tone) {
    for class in ["dim-label", "hlas-ok", "error"] {
        label.remove_css_class(class);
    }
    label.add_css_class(match tone {
        Tone::Plain => "dim-label",
        Tone::Ok => "hlas-ok",
        Tone::Error => "error",
    });
}

fn show(label: &gtk::Label, text: &str, tone: Tone) {
    set_tone(label, tone);
    label.set_label(text);
}

struct SettingsWindow {
    window: gtk::Window,
    command: gtk::Label,
    keyboard: gtk::Button,
    language: gtk::DropDown,
    favorites: gtk::Entry,
    microphone: gtk::DropDown,
    smart: gtk::ToggleButton,
    transcript: gtk::ToggleButton,
    launch: gtk::Switch,
    launch_error: gtk::Label,
    forget_paste: gtk::Button,
    engines: Vec<gtk::ToggleButton>,
    engine_note: gtk::Label,
    model: ModelCard,
    memory: gtk::DropDown,
    groq_key: Rc<SecretField>,
    openai_key: Rc<SecretField>,
    cloud_key: Rc<SecretField>,
    cloud_status: gtk::Label,
    cloud_trial: gtk::Button,
    cloud_check: gtk::Button,
    requests: RefCell<common::Requests>,
    trial_pending: Cell<bool>,
    saving: Cell<bool>,
    save_button: gtk::Button,
    load_revision: Cell<u64>,
    vocabulary: gtk::TextBuffer,
    replacements: gtk::TextBuffer,
    history_on: gtk::Switch,
    retention: gtk::DropDown,
    clear_history: gtk::Button,
    status: gtk::Label,
    /// Device names behind the microphone list; "" is the system default.
    mic_names: RefCell<Vec<String>>,
    clear_armed: Cell<bool>,
    /// Whether the 400 ms timer runs. It stops while the window is hidden.
    timer: VisibleTimer,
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
            ui.model.refresh();
            ui.refresh_trial();
        },
    );
}

// ---------------------------------------------------------------- building

fn bold(text: &str) -> gtk::Label {
    let label = style::label("", "");
    label.set_markup(&format!("<b>{}</b>", glib::markup_escape_text(text)));
    label
}

fn separator() -> gtk::Separator {
    gtk::Separator::new(gtk::Orientation::Horizontal)
}

fn dropdown(items: &[&str]) -> gtk::DropDown {
    let dropdown = gtk::DropDown::from_strings(items);
    dropdown.set_size_request(CONTROL_WIDTH, -1);
    dropdown
}

/// Buttons that act as one choice, like the Windows segmented control.
fn segmented(names: &[&str]) -> (gtk::Box, Vec<gtk::ToggleButton>) {
    let group = style::hbox(0);
    group.add_css_class("linked");
    group.set_homogeneous(true);
    let mut buttons: Vec<gtk::ToggleButton> = Vec::new();
    for name in names {
        let button = gtk::ToggleButton::with_label(name);
        if let Some(first) = buttons.first() {
            button.set_group(Some(first));
        }
        group.append(&button);
        buttons.push(button);
    }
    (group, buttons)
}

/// An editable text area with a frame, for one item per line.
fn text_area() -> (gtk::ScrolledWindow, gtk::TextBuffer) {
    let view = gtk::TextView::builder()
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(6)
        .bottom_margin(6)
        .left_margin(8)
        .right_margin(8)
        .build();
    let buffer = view.buffer();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&view)
        .has_frame(true)
        .min_content_height(114)
        .build();
    (scroll, buffer)
}

/// A page: title, the line under it and the cards, scrolling as a whole.
fn page(stack: &gtk::Stack, index: usize, content: &[&gtk::Widget]) {
    let (name, title, detail) = PAGES[index];
    let body = style::vbox(14);
    body.set_margin_top(20);
    body.set_margin_bottom(16);
    body.set_margin_start(28);
    body.set_margin_end(28);
    let head = style::vbox(2);
    head.append(&style::label(title, "hlas-heading"));
    head.append(&style::dim(detail));
    body.append(&head);
    for widget in content {
        body.append(*widget);
    }
    let scroll = gtk::ScrolledWindow::builder()
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .child(&body)
        .build();
    stack.add_titled(&scroll, Some(name), title);
}

fn build() -> Rc<SettingsWindow> {
    let window = style::window("Hlas Settings", 780, 540);
    let stack = gtk::Stack::builder()
        .transition_type(gtk::StackTransitionType::Crossfade)
        .vexpand(true)
        .hexpand(true)
        .build();

    // 1. Dictation.
    let shortcut = style::card();
    shortcut.append(&bold("Keyboard shortcut"));
    shortcut.append(&style::dim(
        "Press your shortcut, speak, press it again. In your desktop's keyboard settings, add a custom shortcut that runs this command:",
    ));
    let command = style::label("", "");
    command.set_selectable(true);
    command.set_wrap_mode(gtk::pango::WrapMode::Char);
    shortcut.append(&command);
    let shortcut_buttons = style::hbox(10);
    let copy_command = style::button("Copy command", "");
    let keyboard = style::button("Open keyboard settings", "");
    shortcut_buttons.append(&copy_command);
    shortcut_buttons.append(&keyboard);
    shortcut.append(&shortcut_buttons);

    let speech = style::card();
    let language_items = language_items();
    let language_refs: Vec<&str> = language_items.iter().map(String::as_str).collect();
    let language = dropdown(&language_refs);
    let favorites = gtk::Entry::new();
    favorites.set_size_request(CONTROL_WIDTH, -1);
    let microphone = dropdown(&[]);
    speech.append(&style::row("Language", "", &language));
    speech.append(&separator());
    speech.append(&style::row("Tray languages", "", &favorites));
    speech.append(&separator());
    speech.append(&style::row("Microphone", "", &microphone));

    let output_card = style::card();
    let (output, output_buttons) = segmented(&["Transcript", "Smart text"]);
    output.set_size_request(CONTROL_WIDTH, -1);
    output_card.append(&style::row("Output", "", &output));
    output_card.append(&style::dim(
        "Smart text cleans up punctuation and turns spoken lists into bullets.",
    ));

    let system = style::card();
    let launch = gtk::Switch::new();
    system.append(&style::row(
        "Start Hlas when I sign in",
        "Keep dictation ready in the tray.",
        &launch,
    ));
    let launch_error = style::label("", "error");
    launch_error.set_visible(false);
    system.append(&launch_error);
    system.append(&separator());
    let forget_paste = style::button("Forget", "");
    system.append(&style::row(
        "Paste permission",
        "Saved when you allow Hlas to paste. Forget it and Hlas asks again before the next paste.",
        &forget_paste,
    ));
    page(
        &stack,
        0,
        &[
            shortcut.upcast_ref(),
            speech.upcast_ref(),
            output_card.upcast_ref(),
            system.upcast_ref(),
        ],
    );

    // 2. Engine.
    let engine_card = style::card();
    let (engine_box, engines) = segmented(&ENGINE_NAMES);
    engine_card.append(&engine_box);
    let engine_note = style::dim("");
    engine_card.append(&engine_note);

    let model = ModelCard::new();
    model.widget.append(&separator());
    let memory_names: Vec<&str> = MEMORY.iter().map(|(_, name)| *name).collect();
    let memory = dropdown(&memory_names);
    model
        .widget
        .append(&style::row("Model memory", "", &memory));

    let keys_card = style::card();
    let groq_key = SecretField::new(keystore::GROQ, CONTROL_WIDTH);
    let openai_key = SecretField::new(keystore::OPENAI, CONTROL_WIDTH);
    keys_card.append(&style::row("Groq API key", "", &groq_key.widget));
    keys_card.append(&separator());
    keys_card.append(&style::row("OpenAI API key", "", &openai_key.widget));
    page(
        &stack,
        1,
        &[
            engine_card.upcast_ref(),
            model.widget.upcast_ref(),
            keys_card.upcast_ref(),
        ],
    );

    // 3. Hlas Cloud.
    let licence_card = style::card();
    let cloud_key = SecretField::new(keystore::HLAS_CLOUD, CONTROL_WIDTH);
    licence_card.append(&style::row("Licence key", "", &cloud_key.widget));
    licence_card.append(&separator());
    let cloud_status = style::dim("");
    cloud_status.set_hexpand(true);
    let cloud_check = style::button("Check", "");
    cloud_check.set_size_request(110, -1);
    cloud_check.set_valign(gtk::Align::Center);
    let check_row = style::hbox(18);
    check_row.append(&cloud_status);
    check_row.append(&cloud_check);
    licence_card.append(&check_row);
    let cloud_terms = style::dim(
        "EUR 35 a year + VAT, unlimited dictation with fair use up to 3 hours a day. After payment the welcome page opens Hlas and fills in your key. Audio goes through our server to Groq and is not stored.",
    );
    let cloud_buttons = style::hbox(10);
    let cloud_trial = style::button("Try free for 7 days", "hlas-primary");
    let cloud_buy = style::button("Get Hlas Cloud", "");
    let cloud_manage = style::button("Manage subscription", "");
    cloud_buttons.append(&cloud_trial);
    cloud_buttons.append(&cloud_buy);
    cloud_buttons.append(&cloud_manage);
    page(
        &stack,
        2,
        &[
            licence_card.upcast_ref(),
            cloud_terms.upcast_ref(),
            cloud_buttons.upcast_ref(),
        ],
    );

    // 4. Vocabulary.
    let mut areas = Vec::new();
    let mut cards = Vec::new();
    for (name, help) in [
        ("Words to recognize", "One per line: names, brands, jargon."),
        ("Replacements", "One per line:   eden makers => Edenmakers"),
    ] {
        let card = style::card();
        let head = style::vbox(2);
        head.append(&bold(name));
        head.append(&style::dim(help));
        card.append(&head);
        let (scroll, buffer) = text_area();
        card.append(&scroll);
        areas.push(buffer);
        cards.push(card);
    }
    page(&stack, 3, &[cards[0].upcast_ref(), cards[1].upcast_ref()]);
    let replacements = areas.pop().expect("two text areas");
    let vocabulary = areas.pop().expect("two text areas");

    // 5. History.
    let history_card = style::card();
    let history_on = gtk::Switch::new();
    history_card.append(&style::row(
        "Save dictation history",
        "Search, copy and reformat past dictations.",
        &history_on,
    ));
    history_card.append(&separator());
    let retention_names: Vec<&str> = RETENTION.iter().map(|(_, name)| *name).collect();
    let retention = dropdown(&retention_names);
    history_card.append(&style::row("Keep history", "", &retention));
    let history_buttons = style::hbox(10);
    let open_history = style::button("Open history", "");
    let clear_history = style::button("Clear history", "hlas-danger");
    history_buttons.append(&open_history);
    history_buttons.append(&clear_history);
    page(
        &stack,
        4,
        &[history_card.upcast_ref(), history_buttons.upcast_ref()],
    );

    // 6. About.
    let about = style::card();
    let about_head = style::hbox(16);
    let logo = gtk::Image::from_icon_name("hlas");
    logo.set_pixel_size(40);
    logo.set_valign(gtk::Align::Start);
    about_head.append(&logo);
    let about_text = style::vbox(2);
    about_text.append(&bold(&format!(
        "Hlas for Linux {}",
        env!("CARGO_PKG_VERSION")
    )));
    about_text.append(&style::dim(
        "Free, local, no account. Press your shortcut, speak, press it again.",
    ));
    about_head.append(&about_text);
    about.append(&about_head);
    let about_buttons = style::hbox(10);
    let open_log = style::button("Log folder", "");
    let privacy = style::button("Privacy", "");
    let updates = style::button("Check for updates", "");
    about_buttons.append(&open_log);
    about_buttons.append(&privacy);
    about_buttons.append(&updates);
    about.append(&about_buttons);
    page(&stack, 5, &[about.upcast_ref()]);

    // Sidebar.
    let sidebar = style::vbox(6);
    sidebar.add_css_class("hlas-sidebar");
    sidebar.set_size_request(200, -1);
    let brand = style::hbox(10);
    brand.set_margin_top(20);
    brand.set_margin_start(20);
    let brand_logo = gtk::Image::from_icon_name("hlas");
    brand_logo.set_pixel_size(26);
    brand.append(&brand_logo);
    brand.append(&style::label("HLAS", "hlas-title"));
    sidebar.append(&brand);
    let tagline = style::label("DICTATION. NOT TYPING.", "hlas-section");
    tagline.add_css_class("hlas-ok");
    tagline.set_margin_start(20);
    tagline.set_margin_bottom(12);
    sidebar.append(&tagline);
    let nav = gtk::StackSidebar::new();
    nav.set_stack(&stack);
    nav.set_vexpand(true);
    sidebar.append(&nav);
    let version = style::dim(&format!("Version {}", env!("CARGO_PKG_VERSION")));
    version.set_margin_start(20);
    version.set_margin_bottom(14);
    sidebar.append(&version);

    // Footer.
    let footer = style::hbox(12);
    footer.set_margin_top(10);
    footer.set_margin_bottom(14);
    footer.set_margin_start(28);
    footer.set_margin_end(28);
    let status = style::dim("");
    status.set_hexpand(true);
    let save = style::button("Save", "hlas-primary");
    save.set_size_request(120, -1);
    save.set_valign(gtk::Align::Center);
    footer.append(&status);
    footer.append(&save);

    let main = style::vbox(0);
    main.set_hexpand(true);
    main.append(&stack);
    main.append(&separator());
    main.append(&footer);
    let root = style::hbox(0);
    root.append(&sidebar);
    root.append(&gtk::Separator::new(gtk::Orientation::Vertical));
    root.append(&main);
    window.set_child(Some(&root));

    let mut output_buttons = output_buttons.into_iter();
    let transcript = output_buttons.next().expect("two output buttons");
    let smart = output_buttons.next().expect("two output buttons");

    let ui = Rc::new(SettingsWindow {
        window,
        command,
        keyboard,
        language,
        favorites,
        microphone,
        smart,
        transcript,
        launch,
        launch_error,
        forget_paste,
        engines,
        engine_note,
        model,
        memory,
        groq_key,
        openai_key,
        cloud_key,
        cloud_status,
        cloud_trial,
        cloud_check: cloud_check.clone(),
        requests: RefCell::new(common::Requests::default()),
        trial_pending: Cell::new(false),
        saving: Cell::new(false),
        save_button: save.clone(),
        load_revision: Cell::new(0),
        vocabulary,
        replacements,
        history_on,
        retention,
        clear_history,
        status,
        mic_names: RefCell::new(Vec::new()),
        clear_armed: Cell::new(false),
        timer: VisibleTimer::default(),
    });

    // Signals. Each holds the window weakly, so nothing keeps it alive in a cycle.
    let on = |button: &gtk::Button, action: fn(&Rc<SettingsWindow>)| {
        let weak = Rc::downgrade(&ui);
        button.connect_clicked(move |_| {
            if let Some(ui) = weak.upgrade() {
                action(&ui);
            }
        });
    };
    on(&save, |ui| ui.save());
    on(&ui.forget_paste, |ui| ui.forget_paste());
    on(&cloud_check, |ui| ui.check_cloud());
    on(&ui.cloud_trial, |ui| ui.start_trial());
    on(&cloud_manage, |ui| ui.manage_cloud());
    on(&ui.clear_history, |ui| ui.clear_history());
    on(&ui.keyboard, |_| style::open_keyboard_settings());
    on(&cloud_buy, |_| shell::open(cloud::BUY_URL));
    on(&open_history, |_| super::history::present());
    on(&open_log, |_| {
        if let Ok(dir) = Config::dir() {
            shell::open(&dir.to_string_lossy());
        }
    });
    on(&privacy, |_| shell::open(PRIVACY));
    on(&updates, |_| crate::app::update::check_in_background(true));
    copy_command.connect_clicked(|button| {
        style::copy(button, &style::toggle_command());
        style::flash(button, "Copied", "Copy command");
    });
    let weak = Rc::downgrade(&ui);
    ui.cloud_key.entry.connect_changed(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.refresh_trial();
            show(
                &ui.cloud_status,
                "Licence changed. Use Check to verify it.",
                Tone::Plain,
            );
        }
    });
    for button in &ui.engines {
        let weak = Rc::downgrade(&ui);
        button.connect_toggled(move |button| {
            if let (true, Some(ui)) = (button.is_active(), weak.upgrade()) {
                ui.refresh_engine();
            }
        });
    }
    ui
}

// ------------------------------------------------------------------- logic

impl SettingsWindow {
    /// Fills every control from the current config, on each opening.
    fn load(self: &Rc<Self>) {
        let revision = self.load_revision.get() + 1;
        self.load_revision.set(revision);
        self.requests.borrow_mut().begin();
        let cfg = state::config();
        self.command.set_markup(&format!(
            "<tt>{}</tt>",
            glib::markup_escape_text(&style::toggle_command())
        ));
        self.keyboard
            .set_visible(style::keyboard_settings().is_some());
        self.language.set_selected(language_index(&cfg.language));
        self.favorites.set_text(&cfg.favorite_languages.join(", "));
        if cfg.output_mode == OutputMode::Smart {
            self.smart.set_active(true);
        } else {
            self.transcript.set_active(true);
        }

        let names = mic_choices(Vec::new(), &cfg.input_device);
        common::set_microphones(&self.microphone, &names, &cfg.input_device);
        *self.mic_names.borrow_mut() = names;
        let weak = Rc::downgrade(self);
        common::background(mic::device_names, move |result| {
            let Some(ui) = weak.upgrade() else {
                return;
            };
            if ui.load_revision.get() != revision {
                return;
            }
            match result {
                Ok(devices) => {
                    let wanted = ui.selected_mic();
                    let names = mic_choices(devices, &wanted);
                    common::set_microphones(&ui.microphone, &names, &wanted);
                    *ui.mic_names.borrow_mut() = names;
                }
                Err(message) => show(&ui.status, message, Tone::Error),
            }
        });

        self.launch.set_active(autostart::is_enabled());
        self.launch_error.set_visible(false);
        self.forget_paste
            .set_sensitive(inject::paste_permission_saved());
        self.engines[engine_index(cfg.engine)].set_active(true);
        self.memory
            .set_selected(index_of(&MEMORY, cfg.model_keep_alive_secs, 1));
        self.groq_key.load(|_| {});
        self.openai_key.load(|_| {});
        let weak = Rc::downgrade(self);
        self.cloud_key.load(move |loaded| {
            if let Some(ui) = weak.upgrade() {
                if loaded && ui.cloud_key.has_key() {
                    ui.check_cloud();
                }
            }
        });
        self.refresh_trial();
        show(
            &self.cloud_status,
            "Use Check to verify your licence.",
            Tone::Plain,
        );
        self.vocabulary.set_text(&cfg.vocabulary.join("\n"));
        self.replacements
            .set_text(&format_replacements(&cfg.replacements));
        self.history_on.set_active(cfg.history_enabled);
        self.retention
            .set_selected(index_of(&RETENTION, cfg.history_retention_days, 0));
        self.clear_armed.set(false);
        self.clear_history.set_label("Clear history");
        show(&self.status, "", Tone::Plain);
        self.refresh_engine();
        self.model.refresh();
    }

    fn engine(&self) -> Engine {
        let index = self
            .engines
            .iter()
            .position(|button| button.is_active())
            .unwrap_or(0);
        ENGINES[index.min(ENGINES.len() - 1)]
    }

    fn refresh_engine(&self) {
        self.engine_note.set_label(engine_note(self.engine()));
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
        if self.clear_armed.get() {
            state::clear_history();
            self.clear_armed.set(false);
            self.clear_history.set_label("Clear history");
            show(&self.status, "History cleared.", Tone::Plain);
        } else {
            self.clear_armed.set(true);
            self.clear_history.set_label("Click again to clear");
        }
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
                show(&self.cloud_status, message, Tone::Error);
                return;
            }
        };
        let request = self.requests.borrow_mut().begin();
        let revision = self.cloud_key.revision();
        show(&self.cloud_status, "Checking...", Tone::Plain);
        let weak = Rc::downgrade(self);
        common::background(
            move || match crate::app::engine::cloud::account(&key) {
                Ok(status) => cloud::describe(&status),
                Err(e) => crate::core::errors::user_message(&e),
            },
            move |result| {
                let Some(ui) = weak.upgrade() else {
                    return;
                };
                if !ui
                    .requests
                    .borrow()
                    .accepts(request, revision, ui.cloud_key.revision())
                {
                    return;
                }
                let text = result.unwrap_or_else(str::to_string);
                show(&ui.cloud_status, &text, licence_tone(&text));
            },
        );
    }

    fn start_trial(self: &Rc<Self>) {
        if !self.cloud_key.empty_ready() || self.trial_pending.get() || self.saving.get() {
            return;
        }
        let request = self.requests.borrow_mut().begin();
        let revision = self.cloud_key.revision();
        self.trial_pending.set(true);
        self.refresh_trial();
        show(
            &self.cloud_status,
            "Starting your free trial...",
            Tone::Plain,
        );
        let weak = Rc::downgrade(self);
        common::background(
            move || crate::app::engine::cloud::start_trial().map(|(key, _)| key),
            move |result| {
                let Some(ui) = weak.upgrade() else {
                    return;
                };
                if !ui
                    .requests
                    .borrow()
                    .accepts(request, revision, ui.cloud_key.revision())
                    || !ui.cloud_key.empty_ready()
                {
                    ui.trial_pending.set(false);
                    ui.refresh_trial();
                    return;
                }
                match result {
                    Ok(Ok(key)) => {
                        ui.cloud_key.edit(&key);
                        let revision = ui.cloud_key.revision();
                        let weak = Rc::downgrade(&ui);
                        common::save_secrets(vec![ui.cloud_key.clone()], move |saved| {
                            let Some(ui) = weak.upgrade() else {
                                return;
                            };
                            ui.trial_pending.set(false);
                            ui.refresh_trial();
                            if !ui.requests.borrow().accepts(
                                request,
                                revision,
                                ui.cloud_key.revision(),
                            ) {
                                return;
                            }
                            if saved {
                                state::update_config(|cfg| cfg.engine = Engine::HlasCloud);
                                ui.engines[engine_index(Engine::HlasCloud)].set_active(true);
                                ui.check_cloud();
                            } else {
                                show(
                                    &ui.cloud_status,
                                    "Trial licence was not saved. See the key field.",
                                    Tone::Error,
                                );
                            }
                        });
                    }
                    result => {
                        let message = match result {
                            Err(message) => message.to_string(),
                            Ok(Err(message)) => message,
                            Ok(Ok(_)) => unreachable!(),
                        };
                        show(&ui.cloud_status, &message, Tone::Error);
                        ui.trial_pending.set(false);
                        ui.refresh_trial();
                    }
                }
            },
        );
    }

    fn manage_cloud(&self) {
        let key = cloud::normalize_key(&self.cloud_key.entry.text());
        std::thread::spawn(move || {
            let url = key
                .and_then(|k| crate::app::engine::cloud::portal_url(&k))
                .and_then(|url| trusted_portal_url(&url))
                .unwrap_or_else(|| cloud::PORTAL_LOGIN_URL.to_string());
            shell::open(&url);
        });
    }

    fn selected_mic(&self) -> String {
        self.mic_names
            .borrow()
            .get(self.microphone.selected() as usize)
            .cloned()
            .unwrap_or_default()
    }

    /// Changes launch at login only when the switch differs from the entry
    /// on disk, so Save never rewrites a working entry. Returns the state
    /// now on disk and whether a change failed.
    fn apply_launch(&self, wanted: bool) -> (bool, bool) {
        self.launch_error.set_visible(false);
        if wanted == autostart::is_enabled() {
            return (wanted, false);
        }
        match autostart::set(wanted) {
            Ok(()) => (wanted, false),
            Err(e) => {
                log::error!("autostart change failed: {e:#}");
                self.launch_error
                    .set_label(&launch_error_text(&format!("{e:#}")));
                self.launch_error.set_visible(true);
                let now = autostart::is_enabled();
                self.launch.set_active(now);
                (now, true)
            }
        }
    }

    fn save(self: &Rc<Self>) {
        if self.saving.replace(true) {
            return;
        }
        self.save_button.set_sensitive(false);
        self.refresh_trial();
        let engine = self.engine();
        let language = language_at(self.language.selected());
        let favorites = languages::parse_list(&self.favorites.text());
        let output = if self.smart.is_active() {
            OutputMode::Smart
        } else {
            OutputMode::Transcript
        };
        let device = self
            .mic_names
            .borrow()
            .get(self.microphone.selected() as usize)
            .cloned()
            .unwrap_or_default();
        let memory = value_at(&MEMORY, self.memory.selected(), 180);
        let vocabulary = parse_vocabulary(&style::buffer_text(&self.vocabulary));
        let replacements = parse_replacements(&style::buffer_text(&self.replacements));
        let retention = value_at(&RETENTION, self.retention.selected(), 0);
        let history_on = self.history_on.is_active();

        let cloud_text = self.cloud_key.entry.text();
        let cloud_typo =
            cloud::normalize_key(&cloud_text).is_none() && !cloud_text.trim().is_empty();
        let (launch, launch_failed) = self.apply_launch(self.launch.is_active());
        state::update_config(|cfg| {
            cfg.engine = engine;
            cfg.language = language;
            if !favorites.is_empty() {
                cfg.favorite_languages = favorites;
            }
            cfg.output_mode = output;
            cfg.input_device = device;
            cfg.model_keep_alive_secs = memory;
            cfg.vocabulary = vocabulary;
            cfg.replacements = replacements;
            cfg.history_retention_days = retention;
            cfg.history_enabled = history_on;
            cfg.launch_at_login = launch;
        });
        self.favorites
            .set_text(&state::config().favorite_languages.join(", "));
        show(&self.status, "Saving...", Tone::Plain);
        let weak = Rc::downgrade(self);
        common::save_secrets(
            vec![
                self.groq_key.clone(),
                self.openai_key.clone(),
                self.cloud_key.clone(),
            ],
            move |saved| {
                let Some(ui) = weak.upgrade() else {
                    return;
                };
                ui.saving.set(false);
                ui.save_button.set_sensitive(true);
                ui.refresh_trial();
                let (text, tone) = if saved {
                    save_status(
                        engine,
                        cloud_typo,
                        launch_failed,
                        |account| {
                            if account == keystore::GROQ {
                                ui.groq_key.has_key()
                            } else if account == keystore::OPENAI {
                                ui.openai_key.has_key()
                            } else {
                                ui.cloud_key.has_key()
                            }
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

// ----------------------------------------------------------- pure helpers

fn engine_index(engine: Engine) -> usize {
    ENGINES.iter().position(|e| *e == engine).unwrap_or(0)
}

/// Dropdown position of `value`, or `fallback` for a value not in the list.
fn index_of<T: PartialEq>(items: &[(T, &str)], value: T, fallback: u32) -> u32 {
    items
        .iter()
        .position(|(v, _)| *v == value)
        .map_or(fallback, |i| i as u32)
}

/// The value at a dropdown position; `fallback` for none selected.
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

/// The canonical licence key, or the message for the field.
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

/// The footer line after Save. `has_key` and `model_ready` are asked only
/// for the chosen engine, like on Windows.
fn save_status(
    engine: Engine,
    cloud_typo: bool,
    launch_failed: bool,
    has_key: impl Fn(&str) -> bool,
    model_ready: impl Fn() -> bool,
) -> (&'static str, Tone) {
    match engine {
        _ if cloud_typo => (
            "Saved, but the Hlas Cloud licence key looks wrong. Paste it again.",
            Tone::Error,
        ),
        _ if launch_failed => (
            "Saved, but launch at login could not be changed. See the Dictation page.",
            Tone::Error,
        ),
        Engine::HlasCloud if !has_key(keystore::HLAS_CLOUD) => (
            "Saved. Add your licence on the Hlas Cloud page.",
            Tone::Error,
        ),
        Engine::Groq if !has_key(keystore::GROQ) => {
            ("Saved. Add a Groq key to use Groq.", Tone::Error)
        }
        Engine::OpenAI if !has_key(keystore::OPENAI) => {
            ("Saved. Add an OpenAI key to use OpenAI.", Tone::Error)
        }
        Engine::Local if !model_ready() => (
            "Saved. Download the model to use the local engine.",
            Tone::Error,
        ),
        _ => ("Saved.", Tone::Ok),
    }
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

/// The line under the launch switch. `autostart` already explains where the
/// AppImage must live; other failures get a generic lead.
fn launch_error_text(error: &str) -> String {
    if error.starts_with("Launch at login") {
        format!("{error}.")
    } else {
        format!("Could not change launch at login: {error}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn engines_match_the_button_order() {
        assert_eq!(ENGINES.len(), ENGINE_NAMES.len());
        assert_eq!(engine_index(Engine::Local), 0);
        assert_eq!(engine_index(Engine::HlasCloud), 1);
        assert_eq!(ENGINE_NAMES[engine_index(Engine::Groq)], "Groq");
        assert_eq!(ENGINE_NAMES[engine_index(Engine::OpenAI)], "OpenAI");
    }

    #[test]
    fn dropdown_values_map_both_ways() {
        assert_eq!(index_of(&MEMORY, 600, 1), 2);
        assert_eq!(index_of(&MEMORY, 42, 1), 1);
        assert_eq!(index_of(&RETENTION, 7, 0), 2);
        assert_eq!(index_of(&RETENTION, 5, 0), 0);
        assert_eq!(value_at(&MEMORY, 0, 180), 0);
        assert_eq!(value_at(&MEMORY, u32::MAX, 180), 180);
        assert_eq!(value_at(&RETENTION, 3, 0), 30);
        assert_eq!(value_at(&RETENTION, 9, 0), 0);
    }

    #[test]
    fn vocabulary_drops_blank_lines() {
        assert_eq!(
            parse_vocabulary("  Edenmakers \n\n\tHlas\n  \n"),
            ["Edenmakers", "Hlas"]
        );
        assert!(parse_vocabulary("").is_empty());
    }

    #[test]
    fn portal_accepts_only_the_expected_https_origin() {
        assert!(trusted_portal_url(cloud::PORTAL_LOGIN_URL).is_some());
        assert!(trusted_portal_url("https://billing.stripe.com/p/session/test").is_some());
        for url in [
            "http://billing.stripe.com/p",
            "https://billing.stripe.com.evil.test/p",
            "https://evil.test/p",
            "file:///tmp/x",
            "https://user@billing.stripe.com/p",
            "https://billing.stripe.com:444/p",
            "not a URL",
        ] {
            assert!(trusted_portal_url(url).is_none(), "{url}");
        }
    }

    #[test]
    fn licence_field_messages() {
        assert_eq!(licence_key("  "), Err("No licence yet."));
        assert_eq!(
            licence_key("hlas_123"),
            Err("That does not look like a licence key (hlas_XXXXX-...).")
        );
        assert_eq!(
            licence_key("abcde fgh12 34567 89abc defgh"),
            Ok("hlas_ABCDE-FGH12-34567-89ABC-DEFGH".into())
        );
        assert_eq!(licence_tone("Active until 1 Jan 2027."), Tone::Ok);
        assert_eq!(
            licence_tone("Active: free trial, 30 minutes a day."),
            Tone::Ok
        );
        assert_eq!(
            licence_tone("This licence key was not recognised."),
            Tone::Error
        );
    }

    #[test]
    fn save_status_warns_about_the_chosen_engine_only() {
        let none = |_: &str| false;
        let all = |_: &str| true;
        let ready = || true;
        let missing = || false;
        assert_eq!(
            save_status(Engine::Local, false, false, none, ready),
            ("Saved.", Tone::Ok)
        );
        assert_eq!(
            save_status(Engine::Local, false, false, all, missing).1,
            Tone::Error
        );
        assert_eq!(
            save_status(Engine::Groq, false, false, none, ready).0,
            "Saved. Add a Groq key to use Groq."
        );
        assert_eq!(
            save_status(
                Engine::OpenAI,
                false,
                false,
                |a: &str| a == keystore::GROQ,
                ready
            )
            .0,
            "Saved. Add an OpenAI key to use OpenAI."
        );
        assert_eq!(
            save_status(Engine::HlasCloud, false, false, none, ready).0,
            "Saved. Add your licence on the Hlas Cloud page."
        );
        assert_eq!(
            save_status(Engine::HlasCloud, false, false, all, missing),
            ("Saved.", Tone::Ok)
        );
        assert!(save_status(Engine::Groq, true, true, all, ready)
            .0
            .contains("licence key looks wrong"));
        assert!(save_status(Engine::Groq, false, true, all, ready)
            .0
            .contains("launch at login"));
    }

    #[test]
    fn launch_errors_explain_the_appimage_or_lead_generically() {
        assert_eq!(
            launch_error_text("Launch at login needs Hlas installed from the .deb"),
            "Launch at login needs Hlas installed from the .deb."
        );
        assert_eq!(
            launch_error_text("writing /x: Permission denied"),
            "Could not change launch at login: writing /x: Permission denied"
        );
    }

    #[test]
    fn texts_use_short_dashes_only() {
        let mut texts: Vec<&str> = PAGES
            .iter()
            .flat_map(|(_, title, detail)| [*title, *detail])
            .collect();
        texts.extend(MEMORY.iter().map(|(_, name)| *name));
        texts.extend(RETENTION.iter().map(|(_, name)| *name));
        texts.extend(ENGINES.iter().map(|e| engine_note(*e)));
        for text in texts {
            assert!(!text.contains(['\u{2013}', '\u{2014}']), "{text}");
        }
    }
}
