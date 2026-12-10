//! "Welcome to Hlas": the four-step tour (Welcome, Microphone, Engine &
//! language, Try it), ported from `win/ui/onboarding.rs`. The left panel is
//! the same pre-rendered image per step; the right side uses the GTK theme.
//!
//! Linux differences: dictation runs from a desktop shortcut (`hlas
//! --toggle`), so the last step shows the command to bind instead of a held
//! key. There is no microphone privacy switch to link to. The microphone list
//! and the level test run on worker threads (ALSA enumeration can take a
//! second); a 100 ms timer picks their results up while the window is visible.

use super::{common, style};
use crate::app::mic::{self, Mic};
use crate::app::{keystore, state};
use crate::core::config::Engine;
use crate::core::languages;
use crate::linux::autostart;
use common::{
    language_at, language_index, language_items, mic_choices, ModelCard, SecretField, VisibleTimer,
};
use gtk::{gdk, glib, pango, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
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
const LAST_STEP: usize = 3;
const ENGINES: [Engine; 3] = [Engine::Local, Engine::Groq, Engine::OpenAI];
const ENGINE_LABELS: [&str; 3] = ["On this PC", "Groq", "OpenAI"];
/// Step 0 cards: a symbolic icon and the text.
const FEATURES: [(&str, &str); 4] = [
    (
        "audio-input-microphone-symbolic",
        "Press your shortcut, speak, press it again. The text pastes at your cursor in any app.",
    ),
    (
        "input-keyboard-symbolic",
        "You pick the shortcut in your keyboard settings. The last step shows the command it runs.",
    ),
    (
        "changes-prevent-symbolic",
        "Local by default: audio never leaves this PC. Cloud engines are opt-in.",
    ),
    (
        "media-flash-symbolic",
        "A tiny app. The model loads when you dictate and unloads when you stop.",
    ),
];
const MIC_TEST: Duration = Duration::from_secs(5);
const TEST_FINISHED: &str = "Test finished. If the bar moved, Hlas can hear you.";

fn subtitle(step: usize) -> &'static str {
    match step {
        0 => "Your own dictation app. No subscription, no account, no cloud unless you ask for it.",
        1 => "Hlas needs the microphone. Pick the one you speak into and test it.",
        2 => "Where transcription runs. You can switch any time from the tray icon.",
        _ => "Click into the box, press your shortcut, say something, press it again.",
    }
}

fn next_label(step: usize) -> &'static str {
    if step >= LAST_STEP {
        "Start dictating"
    } else {
        "Continue"
    }
}

fn engine_note(engine: Engine) -> &'static str {
    match engine {
        Engine::Local => "Runs on this PC. Private, free and offline after a one-time download.",
        Engine::Groq => "Groq cloud. The fastest, about $3 a month with your own key.",
        Engine::OpenAI => "OpenAI cloud. Best accuracy, about $8 a month with your own key.",
        Engine::HlasCloud => "Hlas Cloud. Unlimited dictation for EUR 35 a year, no keys.",
    }
}

/// The keystore account holding the API key of a bring-your-own-key engine.
fn key_account(engine: Engine) -> Option<&'static str> {
    match engine {
        Engine::Groq => Some(keystore::GROQ),
        Engine::OpenAI => Some(keystore::OPENAI),
        Engine::Local | Engine::HlasCloud => None,
    }
}

fn key_label(engine: Engine) -> &'static str {
    if engine == Engine::Groq {
        "Groq API key"
    } else {
        "OpenAI API key"
    }
}

fn mic_hint(devices: usize) -> &'static str {
    if devices == 0 {
        "No microphone found. Connect one, then test it."
    } else {
        "Microphone found. Test it to be sure."
    }
}

fn last_text(last: Option<&str>) -> String {
    match last {
        Some(text) => format!(
            "Last transcript: {}",
            text.chars().take(160).collect::<String>()
        ),
        None => String::new(),
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

#[derive(Clone)]
enum Probe {
    Opening,
    Listening(String),
    Failed(String),
    Finished,
}

/// A 5 s level test on its own thread; the window reads `level` and `state`.
struct MicTest {
    state: Mutex<Probe>,
    level: AtomicU32,
    stop: AtomicBool,
}

fn run_mic_test(device: &str, test: &MicTest) {
    let mut mic = Mic::new();
    match mic.begin(device) {
        Ok(name) => {
            *lock(&test.state) = Probe::Listening(name);
            let started = Instant::now();
            while !test.stop.load(Ordering::Relaxed) && started.elapsed() < MIC_TEST {
                test.level.store(mic.level().to_bits(), Ordering::Relaxed);
                std::thread::sleep(Duration::from_millis(50));
            }
            mic.cancel();
            *lock(&test.state) = Probe::Finished;
        }
        Err(e) => *lock(&test.state) = Probe::Failed(crate::core::errors::user_message(&e)),
    }
}

type Scan = Arc<Mutex<Option<Vec<String>>>>;

struct Onboarding {
    window: gtk::Window,
    picture: gtk::Picture,
    panels: Vec<Option<gdk::Texture>>,
    title: gtk::Label,
    subtitle: gtk::Label,
    stack: gtk::Stack,
    pages: [gtk::Box; 4],
    // Step 1
    mic_status: gtk::Label,
    mic_choice: gtk::DropDown,
    mic_test: gtk::Button,
    mic_meter: gtk::LevelBar,
    // Step 2
    engines: [gtk::ToggleButton; 3],
    engine_note: gtk::Label,
    model: ModelCard,
    key_card: gtk::Box,
    key_label: gtk::Label,
    keys: [Rc<SecretField>; 2],
    language: gtk::DropDown,
    // Step 3
    command: gtk::Label,
    copy_command: gtk::Button,
    open_keyboard: gtk::Button,
    try_view: gtk::TextView,
    last: gtk::Label,
    launch: gtk::Switch,
    launch_error: gtk::Label,
    // Footer
    back: gtk::Button,
    next: gtk::Button,
    step: Cell<usize>,
    /// Device names behind the microphone dropdown; "" is the system default.
    mic_names: RefCell<Vec<String>>,
    scan: RefCell<Option<Scan>>,
    tester: RefCell<Option<Arc<MicTest>>>,
    /// The engine shown before a toggle signal changed the selection.
    key_engine: Cell<Engine>,
    /// Set while the code changes a control, so its handler stays quiet.
    syncing: Cell<bool>,
    timer: VisibleTimer,
}

thread_local! {
    static WINDOW: RefCell<Option<Rc<Onboarding>>> = const { RefCell::new(None) };
}

pub(super) fn present(step: usize) {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    if !ui.window.is_visible() {
        for key in &ui.keys {
            key.load(|_| {});
        }
    }
    ui.go(step.min(LAST_STEP));
    ui.window.present();
    VisibleTimer::start(
        &ui,
        Duration::from_millis(100),
        |ui| (&ui.window, &ui.timer),
        Onboarding::tick,
    );
}

fn panels() -> Vec<Option<gdk::Texture>> {
    PANELS
        .iter()
        .map(
            |bytes| match gdk::Texture::from_bytes(&glib::Bytes::from_static(bytes)) {
                Ok(texture) => Some(texture),
                Err(e) => {
                    log::warn!("onboarding image failed to load: {e}");
                    None
                }
            },
        )
        .collect()
}

fn build() -> Rc<Onboarding> {
    let window = style::window("Welcome to Hlas", 760, 500);
    let body = style::hbox(0);

    // Left: the step image. An overlay child does not count towards the
    // size, so the 560x1000 image scales into a 280 px wide column.
    let sizer = style::vbox(0);
    sizer.set_size_request(280, -1);
    let left = gtk::Overlay::new();
    left.set_child(Some(&sizer));
    let picture = gtk::Picture::new();
    picture.set_can_shrink(true);
    left.add_overlay(&picture);
    left.set_clip_overlay(&picture, true);
    body.append(&left);

    // Right: title, subtitle, the step page and the footer.
    let right = style::vbox(10);
    right.set_hexpand(true);
    right.set_margin_top(32);
    right.set_margin_bottom(20);
    right.set_margin_start(32);
    right.set_margin_end(32);
    let title = style::label(TITLES[0], "hlas-title");
    let subtitle = style::dim("");
    right.append(&title);
    right.append(&subtitle);

    let stack = gtk::Stack::new();
    stack.set_transition_type(gtk::StackTransitionType::None);
    stack.set_vhomogeneous(false);
    let scroll = gtk::ScrolledWindow::builder()
        .child(&stack)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .build();
    scroll.set_margin_top(10);
    right.append(&scroll);

    // Step 0: what Hlas is.
    let page0 = style::vbox(10);
    for (icon, text) in FEATURES {
        let card = style::card();
        let line = style::hbox(14);
        let image = gtk::Image::from_icon_name(icon);
        image.set_pixel_size(24);
        image.set_valign(gtk::Align::Center);
        line.append(&image);
        let label = style::label(text, "");
        label.set_hexpand(true);
        line.append(&label);
        card.append(&line);
        page0.append(&card);
    }

    // Step 1: microphone.
    let page1 = style::vbox(12);
    let mic_card = style::card();
    let mic_status = style::label("", "");
    mic_card.append(&mic_status);
    let mic_choice = gtk::DropDown::from_strings(&["System default"]);
    mic_choice.set_hexpand(true);
    let mic_row = style::hbox(12);
    mic_row.append(&style::dim("Microphone"));
    mic_row.append(&mic_choice);
    mic_card.append(&mic_row);
    let mic_test = style::button("Test microphone", "");
    let mic_meter = gtk::LevelBar::for_interval(0.0, 1.0);
    mic_meter.set_hexpand(true);
    mic_meter.set_valign(gtk::Align::Center);
    let test_row = style::hbox(18);
    test_row.append(&mic_test);
    test_row.append(&mic_meter);
    mic_card.append(&test_row);
    page1.append(&mic_card);
    page1.append(&style::dim(
        "Hlas listens only from one press of your shortcut to the next. Your desktop may show a microphone icon while it is in use.",
    ));

    // Step 2: engine and language.
    let page2 = style::vbox(12);
    let engine_box = style::hbox(0);
    engine_box.add_css_class("linked");
    engine_box.set_homogeneous(true);
    let engines: [gtk::ToggleButton; 3] = std::array::from_fn(|i| {
        let button = gtk::ToggleButton::with_label(ENGINE_LABELS[i]);
        engine_box.append(&button);
        button
    });
    for button in &engines[1..] {
        button.set_group(Some(&engines[0]));
    }
    engines[0].set_active(true);
    page2.append(&engine_box);
    let engine_note = style::dim("");
    page2.append(&engine_note);

    let model = ModelCard::new();
    page2.append(&model.widget);

    let key_card = style::card();
    let key_label = style::dim("API key");
    let keys = [
        SecretField::new(keystore::GROQ, -1),
        SecretField::new(keystore::OPENAI, -1),
    ];
    key_card.append(&key_label);
    for key in &keys {
        key_card.append(&key.widget);
    }
    page2.append(&key_card);

    let items = language_items();
    let item_refs: Vec<&str> = items.iter().map(String::as_str).collect();
    let language = gtk::DropDown::from_strings(&item_refs);
    language.set_hexpand(true);
    let language_row = style::hbox(12);
    language_row.append(&style::dim("Language"));
    language_row.append(&language);
    page2.append(&language_row);

    // Step 3: set the shortcut, try it.
    let page3 = style::vbox(12);
    let shortcut_card = style::card();
    let shortcut_title = style::label("", "");
    shortcut_title.set_markup("<b>Set your shortcut</b>");
    shortcut_card.append(&shortcut_title);
    shortcut_card.append(&style::dim(
        "In your keyboard settings, add a custom shortcut that runs this command:",
    ));
    let command = style::label("", "monospace");
    command.set_selectable(true);
    command.set_wrap_mode(pango::WrapMode::Char);
    shortcut_card.append(&command);
    let shortcut_buttons = style::hbox(10);
    let copy_command = style::button("Copy command", "");
    let open_keyboard = style::button("Open keyboard settings", "");
    shortcut_buttons.append(&copy_command);
    shortcut_buttons.append(&open_keyboard);
    shortcut_card.append(&shortcut_buttons);
    page3.append(&shortcut_card);

    let try_view = gtk::TextView::builder()
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(8)
        .bottom_margin(8)
        .left_margin(8)
        .right_margin(8)
        .build();
    let try_scroll = gtk::ScrolledWindow::builder()
        .child(&try_view)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .min_content_height(72)
        .has_frame(true)
        .build();
    page3.append(&try_scroll);
    let last = style::dim("");
    page3.append(&last);

    let launch_card = style::card();
    let launch = gtk::Switch::new();
    launch_card.append(&style::row(
        "Start Hlas when I sign in",
        "Keep dictation ready in the tray.",
        &launch,
    ));
    let launch_error = style::label("", "error");
    launch_error.set_visible(false);
    launch_card.append(&launch_error);
    page3.append(&launch_card);
    page3.append(&style::dim(
        "Add names and jargon in Settings > Vocabulary. The tray icon opens Settings, History and this tour.",
    ));

    let pages = [page0, page1, page2, page3];
    for page in &pages {
        stack.add_child(page);
    }

    let footer = style::hbox(12);
    let back = style::button("Back", "flat");
    let spacer = style::hbox(0);
    spacer.set_hexpand(true);
    let next = style::button("Continue", "hlas-primary");
    next.set_size_request(170, -1);
    footer.append(&back);
    footer.append(&spacer);
    footer.append(&next);
    right.append(&footer);

    body.append(&right);
    window.set_child(Some(&body));

    let ui = Rc::new(Onboarding {
        window,
        picture,
        panels: panels(),
        title,
        subtitle,
        stack,
        pages,
        mic_status,
        mic_choice,
        mic_test,
        mic_meter,
        engines,
        engine_note,
        model,
        key_card,
        key_label,
        keys,
        language,
        command,
        copy_command,
        open_keyboard,
        try_view,
        last,
        launch,
        launch_error,
        back,
        next,
        step: Cell::new(0),
        mic_names: RefCell::new(vec![String::new()]),
        scan: RefCell::new(None),
        tester: RefCell::new(None),
        key_engine: Cell::new(Engine::Local),
        syncing: Cell::new(false),
        timer: VisibleTimer::default(),
    });
    connect(&ui);
    ui
}

fn connect(ui: &Rc<Onboarding>) {
    let weak = Rc::downgrade(ui);
    ui.window.connect_close_request(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.finish(false);
        }
        glib::Propagation::Proceed
    });
    let weak = Rc::downgrade(ui);
    ui.next.connect_clicked(move |_| {
        let Some(ui) = weak.upgrade() else { return };
        ui.commit_step();
        if ui.step.get() >= LAST_STEP {
            ui.finish(true);
        } else {
            ui.go(ui.step.get() + 1);
        }
    });
    let weak = Rc::downgrade(ui);
    ui.back.connect_clicked(move |_| {
        let Some(ui) = weak.upgrade() else { return };
        ui.commit_step();
        ui.go(ui.step.get().saturating_sub(1));
    });
    let weak = Rc::downgrade(ui);
    ui.mic_test.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.start_mic_test();
        }
    });
    for button in &ui.engines {
        let weak = Rc::downgrade(ui);
        button.connect_toggled(move |button| {
            let Some(ui) = weak.upgrade() else { return };
            if button.is_active() && !ui.syncing.get() {
                ui.commit_step();
                ui.layout_engine();
                ui.tick();
            }
        });
    }
    let weak = Rc::downgrade(ui);
    ui.copy_command.connect_clicked(move |button| {
        if let Some(ui) = weak.upgrade() {
            style::copy(button, &ui.command.label());
            style::flash(button, "Copied", "Copy command");
        }
    });
    ui.open_keyboard
        .connect_clicked(|_| style::open_keyboard_settings());
    let weak = Rc::downgrade(ui);
    ui.launch.connect_state_set(move |switch, on| {
        let Some(ui) = weak.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if !ui.syncing.get() && !ui.set_launch(on) {
            // Flip the switch back once this signal is over.
            let (weak, switch) = (weak.clone(), switch.downgrade());
            glib::idle_add_local_once(move || {
                if let (Some(ui), Some(switch)) = (weak.upgrade(), switch.upgrade()) {
                    ui.syncing.set(true);
                    switch.set_active(!on);
                    ui.syncing.set(false);
                }
            });
        }
        glib::Propagation::Proceed
    });
}

impl Onboarding {
    fn engine(&self) -> Engine {
        self.engines
            .iter()
            .position(|b| b.is_active())
            .map_or(Engine::Local, |i| ENGINES[i])
    }

    fn go(self: &Rc<Self>, step: usize) {
        self.step.set(step);
        self.title.set_label(TITLES[step]);
        self.subtitle.set_label(subtitle(step));
        self.back.set_visible(step > 0);
        self.next.set_label(next_label(step));
        self.stack.set_visible_child(&self.pages[step]);
        self.picture
            .set_paintable(self.panels.get(step).and_then(Option::as_ref));

        let cfg = state::config();
        match step {
            1 => {
                self.stop_mic_test();
                // Keep the saved device selectable until the scan finishes,
                // so Continue meanwhile does not reset it.
                let names = mic_choices(Vec::new(), &cfg.input_device);
                self.set_mic_names(names, &cfg.input_device);
                self.mic_status.set_label("Looking for microphones...");
                self.scan_microphones();
            }
            2 => {
                let index = ENGINES.iter().position(|e| *e == cfg.engine).unwrap_or(0);
                self.syncing.set(true);
                self.engines[index].set_active(true);
                self.syncing.set(false);
                self.language.set_selected(language_index(&cfg.language));
            }
            3 => {
                self.syncing.set(true);
                self.launch.set_active(autostart::is_enabled());
                self.syncing.set(false);
                self.launch_error.set_visible(false);
                self.command.set_label(&style::toggle_command());
                self.copy_command.set_label("Copy command");
                self.open_keyboard
                    .set_visible(style::keyboard_settings().is_some());
                self.try_view.grab_focus();
            }
            _ => {}
        }
        self.layout_engine();
        self.tick();
    }

    fn set_mic_names(&self, names: Vec<String>, wanted: &str) {
        common::set_microphones(&self.mic_choice, &names, wanted);
        *self.mic_names.borrow_mut() = names;
    }

    fn selected_mic(&self) -> String {
        let index = usize::try_from(self.mic_choice.selected()).unwrap_or(0);
        self.mic_names
            .borrow()
            .get(index)
            .cloned()
            .unwrap_or_default()
    }

    /// Lists input devices on a worker; `tick` fills the dropdown.
    fn scan_microphones(&self) {
        if self.scan.borrow().is_some() {
            return;
        }
        let result: Scan = Arc::new(Mutex::new(None));
        let slot = result.clone();
        let spawned = std::thread::Builder::new()
            .name("hlas-mic-scan".into())
            .spawn(move || {
                let names = mic::device_names();
                *lock(&slot) = Some(names);
            });
        match spawned {
            Ok(_) => *self.scan.borrow_mut() = Some(result),
            Err(e) => {
                log::warn!("microphone scan failed to start: {e}");
                self.mic_status.set_label(mic_hint(0));
            }
        }
    }

    /// Shows the step's own controls; on the engine step, the model card for
    /// Local or the key field for a cloud engine.
    fn layout_engine(&self) {
        if self.step.get() != 2 {
            return;
        }
        let engine = self.engine();
        self.engine_note.set_label(engine_note(engine));
        let account = key_account(engine);
        self.model.widget.set_visible(account.is_none());
        self.key_card.set_visible(account.is_some());
        self.keys[0].widget.set_visible(engine == Engine::Groq);
        self.keys[1].widget.set_visible(engine == Engine::OpenAI);
        self.key_label.set_label(key_label(engine));
        self.key_engine.set(engine);
    }

    /// Saves what the current step edits.
    fn commit_step(self: &Rc<Self>) {
        match self.step.get() {
            1 => {
                let device = self.selected_mic();
                state::update_config(|cfg| cfg.input_device = device);
                self.stop_mic_test();
            }
            2 => {
                // Each provider keeps its own draft even during a slow keyring write.
                let field = match self.key_engine.get() {
                    Engine::Groq => Some(self.keys[0].clone()),
                    Engine::OpenAI => Some(self.keys[1].clone()),
                    _ => None,
                };
                if let Some(field) = field {
                    common::save_secrets(vec![field], |_| {});
                }
                let engine = self.engine();
                let language = language_at(self.language.selected());
                state::update_config(|cfg| {
                    cfg.engine = engine;
                    if language != languages::AUTO.0 && !cfg.favorite_languages.contains(&language)
                    {
                        cfg.favorite_languages.insert(0, language.clone());
                    }
                    cfg.language = language;
                });
            }
            // Launch at login is applied when the switch moves, so a failure
            // can still be shown.
            _ => {}
        }
    }

    /// Applies launch at login at once, so a failure can be shown. False
    /// when it failed.
    fn set_launch(&self, on: bool) -> bool {
        match autostart::set(on) {
            Ok(()) => {
                state::update_config(|cfg| cfg.launch_at_login = on);
                self.launch_error.set_visible(false);
                true
            }
            Err(e) => {
                log::error!("autostart change failed: {e:#}");
                self.launch_error
                    .set_label(&format!("Could not change this: {e}"));
                self.launch_error.set_visible(true);
                false
            }
        }
    }

    fn finish(self: &Rc<Self>, completed: bool) {
        if completed {
            self.commit_step();
        }
        self.stop_mic_test();
        state::update_config(|cfg| cfg.has_onboarded = true);
        if completed {
            self.window.set_visible(false);
        }
    }

    fn start_mic_test(&self) {
        self.stop_mic_test();
        let device = self.selected_mic();
        let test = Arc::new(MicTest {
            state: Mutex::new(Probe::Opening),
            level: AtomicU32::new(0),
            stop: AtomicBool::new(false),
        });
        let worker = test.clone();
        let spawned = std::thread::Builder::new()
            .name("hlas-mic-test".into())
            .spawn(move || run_mic_test(&device, &worker));
        match spawned {
            Ok(_) => {
                self.mic_status.set_label("Opening the microphone...");
                *self.tester.borrow_mut() = Some(test);
            }
            Err(e) => {
                log::warn!("microphone test failed to start: {e}");
                self.mic_status
                    .set_label("Could not start the test. Try again.");
            }
        }
    }

    fn stop_mic_test(&self) {
        if let Some(test) = self.tester.borrow_mut().take() {
            test.stop.store(true, Ordering::Relaxed);
        }
        self.mic_meter.set_value(0.0);
    }

    fn tick(&self) {
        if !self.window.is_visible() {
            return;
        }
        match self.step.get() {
            1 => self.tick_microphone(),
            2 if self.engine() == Engine::Local => self.model.refresh(),
            3 => {
                let last = state::last();
                set_if_changed(
                    &self.last,
                    &last_text(last.as_ref().map(|l| l.text.as_str())),
                );
            }
            _ => {}
        }
    }

    fn tick_microphone(&self) {
        let scanned = self.scan.borrow().as_ref().and_then(|s| lock(s).take());
        if let Some(devices) = scanned {
            *self.scan.borrow_mut() = None;
            let wanted = self.selected_mic();
            let names = mic_choices(devices, &wanted);
            self.set_mic_names(names, &wanted);
            if self.tester.borrow().is_none() && self.mic_status.label() != TEST_FINISHED {
                self.mic_status
                    .set_label(mic_hint(self.mic_names.borrow().len() - 1));
            }
        }

        let Some(test) = self.tester.borrow().clone() else {
            return;
        };
        let probe = lock(&test.state).clone();
        match probe {
            Probe::Opening => {}
            Probe::Listening(name) => {
                set_if_changed(
                    &self.mic_status,
                    &format!("Listening on {name}. Say something..."),
                );
                let level = f32::from_bits(test.level.load(Ordering::Relaxed));
                self.mic_meter.set_value(f64::from(level.clamp(0.0, 1.0)));
            }
            Probe::Failed(message) => {
                self.stop_mic_test();
                self.mic_status.set_label(&message);
            }
            Probe::Finished => {
                self.stop_mic_test();
                self.mic_status.set_label(TEST_FINISHED);
            }
        }
    }
}

/// Avoids relayout every tick when the text is the same.
fn set_if_changed(label: &gtk::Label, text: &str) {
    if label.label() != text {
        label.set_label(text);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steps_have_titles_and_the_last_one_starts_dictating() {
        assert_eq!(TITLES.len(), LAST_STEP + 1);
        assert_eq!(TITLES[2], "Engine & language");
        assert_eq!(next_label(0), "Continue");
        assert_eq!(next_label(2), "Continue");
        assert_eq!(next_label(LAST_STEP), "Start dictating");
        assert!(subtitle(LAST_STEP).contains("press your shortcut"));
    }

    #[test]
    fn texts_use_short_dashes_and_no_held_key() {
        let mut texts: Vec<&str> = TITLES.to_vec();
        texts.extend((0..=LAST_STEP).map(subtitle));
        texts.extend(FEATURES.iter().map(|(_, t)| *t));
        texts.extend(ENGINES.iter().map(|e| engine_note(*e)));
        texts.extend([mic_hint(0), mic_hint(1), TEST_FINISHED]);
        for text in texts {
            assert!(!text.contains(['\u{2013}', '\u{2014}']), "{text}");
            assert!(!text.contains("Windows"), "{text}");
            assert!(!text.contains("Hold"), "{text}");
        }
    }

    #[test]
    fn engines_map_to_key_accounts() {
        assert_eq!(key_account(Engine::Local), None);
        assert_eq!(key_account(Engine::Groq), Some(keystore::GROQ));
        assert_eq!(key_account(Engine::OpenAI), Some(keystore::OPENAI));
        assert_eq!(key_label(Engine::Groq), "Groq API key");
        assert_eq!(key_label(Engine::OpenAI), "OpenAI API key");
        assert_eq!(ENGINES.len(), ENGINE_LABELS.len());
    }

    #[test]
    fn last_transcript_is_cut_to_160_characters() {
        assert_eq!(last_text(None), "");
        assert_eq!(last_text(Some("Hi")), "Last transcript: Hi");
        let text = last_text(Some(&"é".repeat(200)));
        assert_eq!(text.chars().count(), "Last transcript: ".len() + 160);
    }

    #[test]
    fn panels_are_embedded() {
        for bytes in PANELS {
            assert_eq!(&bytes[..2], &[0xFF, 0xD8], "JPEG header");
        }
    }
}
