//! "Hlas Settings": a sidebar (Dictation, Engine, Hlas Cloud, Vocabulary,
//! History, About) and one scrolling page of cards at a time, ported from
//! `win/ui/settings.rs`. Like on Windows nothing is written until Save,
//! except the model button, the Hlas Cloud buttons, a successful trial and
//! "Forget" for the paste permission, which are actions of their own.
//!
//! Linux differences: a keyboard shortcut card (`hlas --toggle`) replaces the
//! push-to-talk key, and `hotkey_vk` is left as it is.

use super::style;
use crate::app::engine::{local, model};
use crate::app::{keystore, mic, state};
use crate::core::cloud;
use crate::core::config::{Config, Engine, OutputMode};
use crate::core::languages;
use crate::core::text::{format_replacements, parse_replacements};
use crate::linux::{autostart, inject, shell};
use gtk::{glib, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::{Arc, Mutex};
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
    model_status: gtk::Label,
    model_button: gtk::Button,
    model_bar: gtk::ProgressBar,
    memory: gtk::DropDown,
    groq_key: gtk::PasswordEntry,
    openai_key: gtk::PasswordEntry,
    cloud_key: gtk::PasswordEntry,
    cloud_status: gtk::Label,
    cloud_trial: gtk::Button,
    /// Result of the last background licence check, picked up by the timer.
    cloud_result: Arc<Mutex<Option<String>>>,
    /// Result of "Try free for 7 days": the trial key, or a message.
    trial_result: Arc<Mutex<Option<Result<String, String>>>>,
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
    ticking: Cell<bool>,
}

thread_local! {
    static WINDOW: RefCell<Option<Rc<SettingsWindow>>> = const { RefCell::new(None) };
}

pub(super) fn present() {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    ui.load();
    start_timer(&ui);
    ui.window.present();
}

/// Polls the model download and the background Hlas Cloud work while the
/// window is visible, like the Windows timer.
fn start_timer(ui: &Rc<SettingsWindow>) {
    if ui.ticking.replace(true) {
        return;
    }
    let weak = Rc::downgrade(ui);
    glib::timeout_add_local(Duration::from_millis(400), move || {
        let Some(ui) = weak.upgrade() else {
            return glib::ControlFlow::Break;
        };
        if !ui.window.is_visible() {
            ui.ticking.set(false);
            return glib::ControlFlow::Break;
        }
        ui.refresh_model();
        ui.refresh_cloud();
        glib::ControlFlow::Continue
    });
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

fn secret() -> gtk::PasswordEntry {
    let entry = gtk::PasswordEntry::new();
    entry.set_show_peek_icon(true);
    entry.set_size_request(CONTROL_WIDTH, -1);
    entry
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

    let model_card = style::card();
    let model_text = style::vbox(2);
    model_text.set_hexpand(true);
    model_text.append(&bold("Local model"));
    let model_status = style::dim("");
    model_text.append(&model_status);
    let model_button = style::button("Download", "");
    model_button.set_size_request(120, -1);
    model_button.set_valign(gtk::Align::Center);
    let model_head = style::hbox(18);
    model_head.append(&model_text);
    model_head.append(&model_button);
    model_card.append(&model_head);
    let model_bar = gtk::ProgressBar::new();
    model_card.append(&model_bar);
    model_card.append(&separator());
    let memory_names: Vec<&str> = MEMORY.iter().map(|(_, name)| *name).collect();
    let memory = dropdown(&memory_names);
    model_card.append(&style::row("Model memory", "", &memory));

    let keys_card = style::card();
    let groq_key = secret();
    let openai_key = secret();
    keys_card.append(&style::row("Groq API key", "", &groq_key));
    keys_card.append(&separator());
    keys_card.append(&style::row("OpenAI API key", "", &openai_key));
    page(
        &stack,
        1,
        &[
            engine_card.upcast_ref(),
            model_card.upcast_ref(),
            keys_card.upcast_ref(),
        ],
    );

    // 3. Hlas Cloud.
    let licence_card = style::card();
    let cloud_key = secret();
    licence_card.append(&style::row("Licence key", "", &cloud_key));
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
        model_status,
        model_button,
        model_bar,
        memory,
        groq_key,
        openai_key,
        cloud_key,
        cloud_status,
        cloud_trial,
        cloud_result: Arc::new(Mutex::new(None)),
        trial_result: Arc::new(Mutex::new(None)),
        vocabulary,
        replacements,
        history_on,
        retention,
        clear_history,
        status,
        mic_names: RefCell::new(Vec::new()),
        clear_armed: Cell::new(false),
        ticking: Cell::new(false),
    });

    // Signals. Each holds the window weakly, so nothing keeps it alive in a cycle.
    let on = |button: &gtk::Button, action: fn(&SettingsWindow)| {
        let weak = Rc::downgrade(&ui);
        button.connect_clicked(move |_| {
            if let Some(ui) = weak.upgrade() {
                action(&ui);
            }
        });
    };
    on(&save, SettingsWindow::save);
    on(&ui.forget_paste, SettingsWindow::forget_paste);
    on(&cloud_check, SettingsWindow::check_cloud);
    on(&ui.cloud_trial, SettingsWindow::start_trial);
    on(&cloud_manage, SettingsWindow::manage_cloud);
    on(&ui.model_button, SettingsWindow::toggle_model);
    on(&ui.clear_history, SettingsWindow::clear_history);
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
    fn load(&self) {
        let cfg = state::config();
        self.command.set_markup(&format!(
            "<tt>{}</tt>",
            glib::markup_escape_text(&style::toggle_command())
        ));
        self.keyboard
            .set_visible(style::keyboard_settings().is_some());
        self.language
            .set_selected(language_index(&cfg.language) as u32);
        self.favorites.set_text(&cfg.favorite_languages.join(", "));
        if cfg.output_mode == OutputMode::Smart {
            self.smart.set_active(true);
        } else {
            self.transcript.set_active(true);
        }

        let names = mic_choices(mic::device_names(), &cfg.input_device);
        let labels: Vec<&str> = names.iter().map(|name| mic_label(name)).collect();
        self.microphone
            .set_model(Some(&gtk::StringList::new(&labels)));
        self.microphone.set_selected(
            names
                .iter()
                .position(|name| *name == cfg.input_device)
                .unwrap_or(0) as u32,
        );
        *self.mic_names.borrow_mut() = names;

        self.launch.set_active(autostart::is_enabled());
        self.launch_error.set_visible(false);
        self.forget_paste
            .set_sensitive(inject::paste_permission_saved());
        self.engines[engine_index(cfg.engine)].set_active(true);
        self.memory
            .set_selected(index_of(&MEMORY, cfg.model_keep_alive_secs, 1));
        self.groq_key
            .set_text(&keystore::get_key(keystore::GROQ).unwrap_or_default());
        self.openai_key
            .set_text(&keystore::get_key(keystore::OPENAI).unwrap_or_default());
        let cloud_key = keystore::get_key(keystore::HLAS_CLOUD);
        self.cloud_key
            .set_text(cloud_key.as_deref().unwrap_or_default());
        self.cloud_trial.set_sensitive(cloud_key.is_none());
        if cloud_key.is_some() {
            self.check_cloud();
        } else {
            show(&self.cloud_status, "No licence yet.", Tone::Plain);
        }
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
        self.refresh_model();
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

    fn toggle_model(&self) {
        if model::status().active {
            model::cancel();
        } else {
            model::start();
        }
        self.refresh_model();
    }

    fn refresh_model(&self) {
        let view = model_view(local::cpu_supported(), model::present(), &model::status());
        self.model_status.set_label(&view.text);
        self.model_button.set_label(view.button);
        self.model_button.set_sensitive(view.enabled);
        self.model_bar.set_fraction(view.fraction);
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

    /// Checks the licence in the background; the timer shows the answer.
    fn check_cloud(&self) {
        let key = match licence_key(&self.cloud_key.text()) {
            Ok(key) => key,
            Err(message) => {
                show(&self.cloud_status, message, Tone::Error);
                return;
            }
        };
        show(&self.cloud_status, "Checking...", Tone::Plain);
        let slot = self.cloud_result.clone();
        std::thread::spawn(move || {
            let text = match crate::app::engine::cloud::account(&key) {
                Ok(status) => cloud::describe(&status),
                Err(e) => crate::core::errors::user_message(&e),
            };
            *slot.lock().unwrap_or_else(|e| e.into_inner()) = Some(text);
        });
    }

    /// Starts the free trial in the background; the timer stores the key.
    fn start_trial(&self) {
        show(
            &self.cloud_status,
            "Starting your free trial...",
            Tone::Plain,
        );
        // One request at a time; the answer enables it again if needed.
        self.cloud_trial.set_sensitive(false);
        let slot = self.trial_result.clone();
        std::thread::spawn(move || {
            let result = crate::app::engine::cloud::start_trial().map(|(key, _)| key);
            *slot.lock().unwrap_or_else(|e| e.into_inner()) = Some(result);
        });
    }

    fn refresh_cloud(&self) {
        let trial = self
            .trial_result
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        match trial {
            Some(Ok(key)) => {
                self.cloud_key.set_text(&key);
                self.engines[engine_index(Engine::HlasCloud)].set_active(true);
                self.save();
                self.check_cloud();
            }
            Some(Err(message)) => {
                show(&self.cloud_status, &message, Tone::Error);
                self.cloud_trial
                    .set_sensitive(self.cloud_key.text().trim().is_empty());
            }
            None => {}
        }
        let checked = self
            .cloud_result
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if let Some(text) = checked {
            self.cloud_trial
                .set_sensitive(self.cloud_key.text().trim().is_empty());
            show(&self.cloud_status, &text, licence_tone(&text));
        }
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

    fn save(&self) {
        let engine = self.engine();
        let language = language_code(self.language.selected() as usize);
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

        keystore::persist(keystore::GROQ, &self.groq_key.text());
        keystore::persist(keystore::OPENAI, &self.openai_key.text());
        let cloud_text = self.cloud_key.text();
        let cloud_key = cloud::normalize_key(&cloud_text);
        let cloud_typo = cloud_key.is_none() && !cloud_text.trim().is_empty();
        if !cloud_typo {
            keystore::persist(keystore::HLAS_CLOUD, cloud_key.as_deref().unwrap_or(""));
            if let Some(key) = &cloud_key {
                self.cloud_key.set_text(key);
            }
        }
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
        let (text, tone) =
            save_status(engine, cloud_typo, launch_failed, keystore::has_key, || {
                model::present() || model::status().active
            });
        show(&self.status, text, tone);
        self.favorites
            .set_text(&state::config().favorite_languages.join(", "));
    }
}

// ----------------------------------------------------------- pure helpers

fn language_items() -> Vec<String> {
    std::iter::once(languages::AUTO)
        .chain(languages::ALL.iter().copied())
        .map(|(code, name)| format!("{name} ({code})"))
        .collect()
}

fn language_code(index: usize) -> String {
    index
        .checked_sub(1)
        .and_then(|i| languages::ALL.get(i))
        .map(|(code, _)| code.to_string())
        .unwrap_or_else(|| "auto".into())
}

fn language_index(code: &str) -> usize {
    languages::ALL
        .iter()
        .position(|(c, _)| *c == code)
        .map(|i| i + 1)
        .unwrap_or(0)
}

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

/// "" (the system default) first, then the devices, then the saved device
/// when it is not connected now, so Save does not drop it.
fn mic_choices(devices: Vec<String>, saved: &str) -> Vec<String> {
    let mut names = vec![String::new()];
    names.extend(devices.into_iter().filter(|name| !name.is_empty()));
    if !saved.is_empty() && !names.iter().any(|name| name == saved) {
        names.push(saved.to_string());
    }
    names
}

fn mic_label(name: &str) -> &str {
    if name.is_empty() {
        "System default"
    } else {
        name
    }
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

/// What the model card shows.
#[derive(Debug, PartialEq)]
struct ModelView {
    text: String,
    button: &'static str,
    enabled: bool,
    fraction: f64,
}

fn model_view(cpu_supported: bool, present: bool, status: &model::Status) -> ModelView {
    let view = |text: String, button, enabled, fraction| ModelView {
        text,
        button,
        enabled,
        fraction,
    };
    if !cpu_supported {
        view(
            "This processor cannot run the local engine. Use Hlas Cloud, Groq or OpenAI.".into(),
            "Unavailable",
            false,
            0.0,
        )
    } else if present {
        view(
            "Ready. large-v3-turbo, 574 MB, works offline.".into(),
            "Ready",
            false,
            1.0,
        )
    } else if status.active {
        let text = if status.verifying {
            "Verifying download...".to_string()
        } else {
            format!("Downloading model... {}%", status.percent)
        };
        view(
            text,
            "Cancel",
            true,
            f64::from(status.percent.min(100)) / 100.0,
        )
    } else {
        let text = status
            .error
            .clone()
            .unwrap_or_else(|| "The local engine needs a one-time 574 MB download.".into());
        view(text, "Download", true, 0.0)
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
    fn languages_round_trip_through_the_dropdown() {
        let items = language_items();
        assert_eq!(items.len(), languages::ALL.len() + 1);
        assert_eq!(items[0], "Auto-detect (auto)");
        assert_eq!(language_code(0), "auto");
        assert_eq!(language_index("auto"), 0);
        assert_eq!(language_index("xx-unknown"), 0);
        for (code, _) in languages::ALL {
            assert_eq!(language_code(language_index(code)), *code);
        }
        assert_eq!(language_code(items.len() + 5), "auto");
        assert_eq!(language_code(u32::MAX as usize), "auto");
    }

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
    fn microphones_keep_the_default_and_a_missing_saved_device() {
        let devices = || vec!["USB".to_string(), "Built-in".to_string()];
        assert_eq!(mic_choices(devices(), ""), ["", "USB", "Built-in"]);
        assert_eq!(mic_choices(devices(), "USB"), ["", "USB", "Built-in"]);
        assert_eq!(
            mic_choices(devices(), "Headset"),
            ["", "USB", "Built-in", "Headset"]
        );
        assert_eq!(mic_choices(vec![String::new()], ""), [""]);
        assert_eq!(mic_label(""), "System default");
        assert_eq!(mic_label("USB"), "USB");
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
    fn model_card_states() {
        let idle = model::Status::default();
        let unsupported = model_view(false, true, &idle);
        assert_eq!(unsupported.button, "Unavailable");
        assert!(!unsupported.enabled);
        let ready = model_view(true, true, &idle);
        assert_eq!(
            (ready.button, ready.enabled, ready.fraction),
            ("Ready", false, 1.0)
        );
        let downloading = model::Status {
            active: true,
            percent: 42,
            ..Default::default()
        };
        assert_eq!(
            model_view(true, false, &downloading),
            ModelView {
                text: "Downloading model... 42%".into(),
                button: "Cancel",
                enabled: true,
                fraction: 0.42,
            }
        );
        let verifying = model::Status {
            verifying: true,
            ..downloading
        };
        assert_eq!(
            model_view(true, false, &verifying).text,
            "Verifying download..."
        );
        let missing = model_view(true, false, &idle);
        assert_eq!((missing.button, missing.fraction), ("Download", 0.0));
        assert_eq!(
            missing.text,
            "The local engine needs a one-time 574 MB download."
        );
        let failed = model::Status {
            error: Some("No space left.".into()),
            ..Default::default()
        };
        assert_eq!(model_view(true, false, &failed).text, "No space left.");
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
