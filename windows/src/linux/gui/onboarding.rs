use super::common::{self, *};
use super::style::*;
use crate::app::mic::Mic;
use crate::app::{keystore, state};
use crate::core::config::Engine;
use crate::core::languages;
use crate::linux::autostart;
use gtk::{gdk, glib, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};
const PANELS: [&[u8]; 4] = [
    include_bytes!("../../../assets/onboarding/linux-step-0.jpg"),
    include_bytes!("../../../assets/onboarding/linux-step-1.jpg"),
    include_bytes!("../../../assets/onboarding/linux-step-2.jpg"),
    include_bytes!("../../../assets/onboarding/linux-step-3.jpg"),
];
#[rustfmt::skip]
const STEPS: [(&str, &str, &str); 4] = [
    ("Welcome to Hlas", "Hlas Free works offline with Whisper or with your own Gemini, ElevenLabs, Groq or OpenAI API key.", "Continue"),
    ("Your microphone", "Hlas needs the microphone. Pick the one you speak into and test it.", "Continue"),
    ("Engine & language", "Hlas Free: offline Whisper or your own Gemini, ElevenLabs, Groq or OpenAI key. Hlas Cloud is optional.", "Continue"),
    ("Try it now", "Click into the box, press your shortcut, say something, press it again.", "Start dictating"),
];
const LAST_STEP: usize = 3;
const ENGINES: [Engine; 6] = [
    Engine::Local,
    Engine::HlasCloud,
    Engine::Groq,
    Engine::OpenAI,
    Engine::Gemini,
    Engine::ElevenLabs,
];
#[rustfmt::skip]
const FEATURES: [(&str, &str); 4] = [
    ("audio-input-microphone-symbolic", "Press your shortcut, speak, press it again. The text pastes at your cursor in any app."),
    ("input-keyboard-symbolic", "You pick the shortcut in your keyboard settings. The last step shows the command it runs."),
    ("changes-prevent-symbolic", "Local by default: audio never leaves this PC. Cloud engines are opt-in."),
    ("media-flash-symbolic", "No Hlas subscription for your own key. Your API provider may charge for usage."),
];
const MIC_TEST: Duration = Duration::from_secs(5);
const TEST_FINISHED: &str = "Test finished. If the bar moved, Hlas can hear you.";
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
struct Onboarding {
    window: gtk::Window,
    picture: gtk::Picture,
    panels: Vec<Option<gdk::Texture>>,
    title: gtk::Label,
    subtitle: gtk::Label,
    stack: gtk::Stack,
    pages: [gtk::Box; 4],
    mic_status: gtk::Label,
    microphones: Rc<Microphones>,
    mic_test: gtk::Button,
    mic_meter: gtk::LevelBar,
    engines: EnginePicker,
    model: ModelCard,
    key_card: gtk::Box,
    keys: [Rc<SecretField>; 5],
    trial: gtk::Button,
    trial_note: gtk::Label,
    engine_error: gtk::Label,
    language: gtk::DropDown,
    preferred: gtk::Entry,
    shortcut: Shortcut,
    try_view: gtk::TextView,
    last: gtk::Label,
    launch: gtk::Switch,
    launch_error: gtk::Label,
    back: gtk::Button,
    next: gtk::Button,
    step: Cell<usize>,
    tester: RefCell<Option<Arc<MicTest>>>,
    /// Set while the code changes a control, so its handler stays quiet.
    syncing: Cell<bool>,
    navigation: Requests,
    timer: VisibleTimer,
}
thread_local! {
    static WINDOW: RefCell<Option<Rc<Onboarding>>> = const { RefCell::new(None) };
}
pub(super) fn present(step: usize) {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    if !ui.window.is_visible() {
        for key in &ui.keys {
            let weak = Rc::downgrade(&ui);
            key.load(&ui.window, move |_| {
                if let Some(ui) = weak.upgrade() {
                    ui.layout_engine();
                }
            });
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
        .map(|bytes| {
            gdk::Texture::from_bytes(&glib::Bytes::from_static(bytes))
                .inspect_err(|e| log::warn!("onboarding image failed to load: {e}"))
                .ok()
        })
        .collect()
}
fn build() -> Rc<Onboarding> {
    let window = window("Welcome to Hlas", 760, 500);
    // Left: the step image. An overlay child does not count towards the
    // size, so the 560x1000 image scales into a 280 px wide column.
    let sizer = vbox(0);
    sizer.set_size_request(280, -1);
    let left = gtk::Overlay::new();
    left.set_child(Some(&sizer));
    let picture = gtk::Picture::new();
    picture.set_can_shrink(true);
    left.add_overlay(&picture);
    left.set_clip_overlay(&picture, true);
    let title = label(STEPS[0].0, "hlas-title");
    let subtitle = dim("");
    let stack = gtk::Stack::new();
    stack.set_transition_type(gtk::StackTransitionType::None);
    stack.set_vhomogeneous(false);
    let scroll = gtk::ScrolledWindow::builder()
        .child(&stack)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .build();
    scroll.set_margin_top(10);
    let page0 = vbox(10);
    for (icon, text) in FEATURES {
        let card = card();
        let image = gtk::Image::from_icon_name(icon);
        image.set_pixel_size(24);
        image.set_valign(gtk::Align::Center);
        let label = label(text, "");
        label.set_hexpand(true);
        let line = line(14, &[&image, &label]);
        card.append(&line);
        page0.append(&card);
    }
    let mic_status = label("", "");
    let microphones = Microphones::new();
    microphones.choice.set_hexpand(true);
    let mic_row = line(12, &[&dim("Microphone"), &microphones.choice]);
    let mic_test = button("Test microphone", "");
    let mic_meter = gtk::LevelBar::for_interval(0.0, 1.0);
    mic_meter.set_hexpand(true);
    mic_meter.set_valign(gtk::Align::Center);
    let test_row = line(18, &[&mic_test, &mic_meter]);
    let mic_card = section(&[&mic_status, &mic_row, &test_row]);
    let page1 = column(12, &[&mic_card, &dim(
        "Hlas listens only from one press of your shortcut to the next. Your desktop may show a microphone icon while it is in use.",
    )]);
    let engines = EnginePicker::new(&ENGINES);
    let model = ModelCard::new();
    let key_card = card();
    let keys = [
        SecretField::new(keystore::GROQ, -1),
        SecretField::new(keystore::OPENAI, -1),
        SecretField::new(keystore::GEMINI, -1),
        SecretField::new(keystore::ELEVENLABS, -1),
        SecretField::new(keystore::HLAS_CLOUD, -1),
    ];
    for (key, name) in keys.iter().zip([
        "Groq API key",
        "OpenAI API key",
        "Gemini API key",
        "ElevenLabs API key",
        "Hlas Cloud licence",
    ]) {
        key.widget.prepend(&dim(name));
        key_card.append(&key.widget);
    }
    keys[2].widget.append(&dim(
        "Google may use audio from free-tier API keys to improve its products.",
    ));
    let trial = button("Try 5 days free", "hlas-primary");
    let trial_note = dim("5 days, 30 min/day. Then EUR 35 a year + VAT.");
    keys[4].widget.append(&trial);
    keys[4].widget.append(&trial_note);
    let language = common::language_choice();
    language.set_hexpand(true);
    let add_title = dim("Add language");
    let preferred_title = dim("Preferred languages");
    for title in [&add_title, &preferred_title] {
        title.set_width_chars(20);
        title.set_wrap(false);
    }
    let language_row = line(12, &[&add_title, &language]);
    let preferred = gtk::Entry::new();
    preferred.set_hexpand(true);
    preferred.set_placeholder_text(Some("cs, en, sk"));
    let preferences = line(12, &[&preferred_title, &preferred]);
    let engine_error = label("", "hlas-validation");
    for field in &keys {
        let message = engine_error.clone();
        field
            .entry
            .connect_changed(move |_| message.set_visible(false));
    }
    engine_error.set_visible(false);
    let page2 = column(
        12,
        &[
            &engines.widget,
            &model.widget,
            &key_card,
            &engine_error,
            &language_row,
            &preferences,
            &dim("Use codes like cs, en, sk. Multiple languages switch automatically."),
        ],
    );
    let shortcut = Shortcut::new(
        "Set your shortcut",
        "In your keyboard settings, add a custom shortcut that runs this command:",
    );
    let (try_scroll, try_view) = text_area(72, true);
    let last = dim("");
    let (launch_card, launch, launch_error) = launch_control();
    let page3 = column(12, &[&shortcut.widget, &try_scroll, &last, &launch_card, &dim(
        "Add names and jargon in Settings > Vocabulary. The tray icon opens Settings, History and this tour.",
    )]);
    let pages = [page0, page1, page2, page3];
    for page in &pages {
        stack.add_child(page);
    }
    let back = button("Back", "flat");
    let spacer = hbox(0);
    spacer.set_hexpand(true);
    let next = button("Continue", "hlas-primary");
    next.set_size_request(170, -1);
    let footer = line(12, &[&back, &spacer, &next]);
    let right = column(10, &[&title, &subtitle, &scroll, &footer]);
    right.set_hexpand(true);
    right.set_margin_top(32);
    right.set_margin_bottom(20);
    right.set_margin_start(32);
    right.set_margin_end(32);
    let body = line(0, &[&left, &right]);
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
        microphones,
        mic_test,
        mic_meter,
        engines,
        model,
        key_card,
        keys,
        trial,
        trial_note,
        engine_error,
        language,
        preferred,
        shortcut,
        try_view,
        last,
        launch,
        launch_error,
        back,
        next,
        step: Cell::new(0),
        tester: RefCell::new(None),
        syncing: Cell::new(false),
        navigation: Requests::default(),
        timer: VisibleTimer::default(),
    });
    connect(&ui);
    ui
}
fn connect(ui: &Rc<Onboarding>) {
    let weak = Rc::downgrade(ui);
    ui.window.connect_close_request(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.navigation.begin();
            ui.stop_mic_test();
            ui.window.set_visible(false);
        }
        glib::Propagation::Proceed
    });
    common::on_click(ui, &ui.next, |ui| ui.navigate(true));
    common::on_click(ui, &ui.back, |ui| ui.navigate(false));
    common::on_click(ui, &ui.mic_test, |ui| ui.start_mic_test());
    common::on_click(ui, &ui.trial, |ui| {
        if !ui.keys[4].empty_ready() {
            return;
        }
        let ui = ui.clone();
        let revision = ui.keys[4].revision();
        ui.trial.set_sensitive(false);
        ui.trial_note.set_label("Starting trial...");
        common::background(crate::app::engine::cloud::start_trial, move |result| {
            ui.trial.set_sensitive(true);
            if ui.engines.selected() != Engine::HlasCloud
                || ui.step.get() != 2
                || !ui.window.is_visible()
                || ui.keys[4].revision() != revision
                || !ui.keys[4].empty_ready()
            {
                return;
            }
            match result.map_err(str::to_string).and_then(|r| r) {
                Ok((key, true)) => {
                    ui.keys[4].edit(&key);
                    ui.trial_note.set_label("Trial ready. Select Continue.");
                }
                Ok((_, false)) => ui
                    .trial_note
                    .set_label("Trial ended. Choose Local or subscribe in Settings."),
                Err(message) => ui.trial_note.set_label(&message),
            }
        });
    });
    for button in &ui.engines.buttons {
        let weak = Rc::downgrade(ui);
        button.connect_toggled(move |button| {
            let Some(ui) = weak.upgrade() else { return };
            if button.is_active() && !ui.syncing.get() {
                ui.layout_engine();
                ui.tick();
            }
        });
    }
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
    fn go(self: &Rc<Self>, step: usize) {
        self.navigation.begin();
        self.next.set_sensitive(true);
        self.back.set_sensitive(true);
        self.stack.set_sensitive(true);
        self.step.set(step);
        self.title.set_label(STEPS[step].0);
        self.subtitle.set_label(STEPS[step].1);
        self.back.set_visible(step > 0);
        self.next.set_label(STEPS[step].2);
        self.stack.set_visible_child(&self.pages[step]);
        self.picture
            .set_paintable(self.panels.get(step).and_then(Option::as_ref));
        let cfg = state::config();
        match step {
            1 => {
                self.stop_mic_test();
                self.mic_status.set_label("Looking for microphones...");
                let ui = self.clone();
                self.microphones
                    .scan(&self.window, &cfg.input_device, move |result| {
                        if ui.step.get() == 1
                            && ui.tester.borrow().is_none()
                            && ui.mic_status.label() != TEST_FINISHED
                        {
                            ui.mic_status.set_label(match result {
                                Ok(0) => "No microphone found. Connect one, then test it.",
                                Ok(_) => "Microphone found. Test it to be sure.",
                                Err(message) => message,
                            });
                        }
                    });
            }
            2 => {
                self.syncing.set(true);
                self.engines.select(cfg.engine);
                self.syncing.set(false);
                self.language.set_selected(0);
                self.preferred.set_text(&cfg.preferred().join(", "));
            }
            3 => {
                self.syncing.set(true);
                self.launch.set_active(autostart::is_enabled());
                self.syncing.set(false);
                self.launch_error.set_visible(false);
                self.shortcut.refresh();
                self.try_view.grab_focus();
            }
            _ => {}
        }
        self.layout_engine();
        self.tick();
    }
    fn layout_engine(&self) {
        if self.step.get() != 2 {
            return;
        }
        self.engine_error.set_visible(false);
        self.engine_error.set_label("");
        let engine = self.engines.selected();
        let ready = match engine {
            Engine::Groq => self.keys[0].available(),
            Engine::OpenAI => self.keys[1].available(),
            Engine::Gemini => self.keys[2].available(),
            Engine::ElevenLabs => self.keys[3].available(),
            Engine::HlasCloud => self.keys[4].available(),
            Engine::Local => true,
        };
        self.next
            .set_label(if ready { STEPS[2].2 } else { "Retry keyring" });
        self.trial.set_sensitive(self.keys[4].empty_ready());
        self.model.widget.set_visible(engine == Engine::Local);
        self.key_card.set_visible(matches!(
            engine,
            Engine::Groq | Engine::OpenAI | Engine::Gemini | Engine::ElevenLabs | Engine::HlasCloud
        ));
        self.keys[4].widget.set_visible(engine == Engine::HlasCloud);
        self.trial.set_visible(self.keys[4].entry.text().is_empty());
        self.keys[0].widget.set_visible(engine == Engine::Groq);
        self.keys[1].widget.set_visible(engine == Engine::OpenAI);
        self.keys[2].widget.set_visible(engine == Engine::Gemini);
        self.keys[3]
            .widget
            .set_visible(engine == Engine::ElevenLabs);
    }
    fn navigate(self: &Rc<Self>, forward: bool) {
        if !self.next.is_sensitive() {
            return;
        }
        if !forward && self.step.get() == 2 {
            // Keep the text fields in memory, but do not activate an unconfirmed provider.
            self.go(1);
            return;
        }
        if forward && self.step.get() == 2 {
            let engine = self.engines.selected();
            let key = match engine {
                Engine::Groq => Some(&self.keys[0]),
                Engine::OpenAI => Some(&self.keys[1]),
                Engine::Gemini => Some(&self.keys[2]),
                Engine::ElevenLabs => Some(&self.keys[3]),
                Engine::HlasCloud => Some(&self.keys[4]),
                Engine::Local => None,
            };
            // The field already explains a busy or unavailable keyring. Asking
            // for input while it is disabled would be contradictory.
            if let Some(field) = key.filter(|field| !field.available()) {
                self.engine_error.set_visible(false);
                self.next.set_sensitive(false);
                let ui = self.clone();
                let request = self.navigation.begin();
                field.load(&self.window, move |_| {
                    if ui.navigation.current(request) {
                        ui.next.set_sensitive(true);
                        ui.layout_engine();
                    }
                });
                return;
            }
            if let Some(message) = engine_requirement(
                engine,
                crate::app::engine::model::present(),
                key.is_some_and(|k| !k.entry.text().trim().is_empty()),
            ) {
                self.engine_error.set_label(message);
                self.engine_error.set_visible(true);
                return;
            }
        }
        let target = self
            .step
            .get()
            .saturating_add_signed(if forward { 1 } else { -1 });
        let request = self.navigation.begin();
        self.next.set_sensitive(false);
        self.back.set_sensitive(false);
        self.stack.set_sensitive(false);
        let ui = self.clone();
        self.commit_step(request, move |saved| {
            if !ui.navigation.current(request) {
                return;
            }
            ui.next.set_sensitive(true);
            ui.back.set_sensitive(true);
            ui.stack.set_sensitive(true);
            if saved && ui.window.is_visible() {
                if target > LAST_STEP {
                    ui.finish();
                } else {
                    ui.go(target);
                }
            }
        });
    }
    fn commit_step(self: &Rc<Self>, request: u64, done: impl FnOnce(bool) + 'static) {
        match self.step.get() {
            1 => {
                let device = self.microphones.selected();
                state::update_config(|cfg| cfg.input_device = device);
                self.stop_mic_test();
                done(true);
            }
            2 => {
                // Each provider keeps its own draft even during a slow keyring write.
                let field = match self.engines.selected() {
                    Engine::Groq => Some(self.keys[0].clone()),
                    Engine::OpenAI => Some(self.keys[1].clone()),
                    Engine::Gemini => Some(self.keys[2].clone()),
                    Engine::ElevenLabs => Some(self.keys[3].clone()),
                    Engine::HlasCloud => Some(self.keys[4].clone()),
                    _ => None,
                }
                .filter(|field| !field.entry.text().trim().is_empty());
                let engine = self.engines.selected();
                let language = language_at(self.language.selected());
                let codes = languages::parse_list(&self.preferred.text());
                let generation = state::generation();
                let ui = self.clone();
                common::save_secrets(field.into_iter().collect(), move |saved| {
                    if !ui.navigation.current(request) {
                        return;
                    }
                    let saved = saved && state::generation() == generation;
                    if saved {
                        state::update_config(|cfg| {
                            cfg.engine = engine;
                            cfg.set_preferred(codes, language);
                        });
                    }
                    done(saved);
                });
            }
            _ => done(true),
        }
    }
    fn set_launch(&self, on: bool) -> bool {
        let saved = common::set_launch(on, &self.launch_error);
        if saved {
            state::update_config(|cfg| cfg.launch_at_login = on);
        }
        saved
    }
    fn finish(self: &Rc<Self>) {
        self.navigation.begin();
        self.stop_mic_test();
        state::update_config(|cfg| cfg.has_onboarded = true);
        self.window.set_visible(false);
    }
    fn start_mic_test(&self) {
        self.stop_mic_test();
        let device = self.microphones.selected();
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
            2 if self.engines.selected() == Engine::Local => self.model.refresh(),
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
fn engine_requirement(engine: Engine, model_present: bool, has_key: bool) -> Option<&'static str> {
    match engine {
        Engine::Local if !model_present => {
            Some("Download the Whisper model first, or choose another engine.")
        }
        Engine::Groq if !has_key => Some("Enter your Groq API key to continue."),
        Engine::OpenAI if !has_key => Some("Enter your OpenAI API key to continue."),
        Engine::Gemini if !has_key => Some("Enter your Gemini API key to continue."),
        Engine::ElevenLabs if !has_key => Some("Enter your ElevenLabs API key to continue."),
        Engine::HlasCloud if !has_key => Some("Start the trial or enter your licence."),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn engine_validation_explains_the_missing_requirement() {
        assert_eq!(
            engine_requirement(Engine::Local, false, true),
            Some("Download the Whisper model first, or choose another engine.")
        );
        assert_eq!(engine_requirement(Engine::Local, true, false), None);
        for (engine, name) in [
            (Engine::Groq, "Groq"),
            (Engine::OpenAI, "OpenAI"),
            (Engine::Gemini, "Gemini"),
            (Engine::ElevenLabs, "ElevenLabs"),
        ] {
            assert_eq!(
                engine_requirement(engine, true, false),
                Some(format!("Enter your {name} API key to continue.").as_str())
            );
            assert_eq!(engine_requirement(engine, false, true), None);
        }
        assert_eq!(
            engine_requirement(Engine::HlasCloud, true, false),
            Some("Start the trial or enter your licence.")
        );
        assert_eq!(engine_requirement(Engine::HlasCloud, false, true), None);
    }
    #[test]
    fn steps_images_and_unicode_preview() {
        assert_eq!(STEPS.len(), LAST_STEP + 1);
        assert_eq!(STEPS[2].0, "Engine & language");
        assert_eq!(STEPS[0].2, "Continue");
        assert_eq!(STEPS[2].2, "Continue");
        assert_eq!(STEPS[LAST_STEP].2, "Start dictating");
        assert!(STEPS[LAST_STEP].1.contains("press your shortcut"));
        assert_eq!(last_text(None), "");
        assert_eq!(last_text(Some("Hi")), "Last transcript: Hi");
        let text = last_text(Some(&"é".repeat(200)));
        assert_eq!(text.chars().count(), "Last transcript: ".len() + 160);
        for bytes in PANELS {
            assert_eq!(&bytes[..2], &[0xFF, 0xD8], "JPEG header");
        }
    }
}
