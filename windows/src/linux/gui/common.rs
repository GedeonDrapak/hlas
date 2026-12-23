//! Shared GTK controls and worker handoff. No keyring or ALSA calls on GTK.
use super::style::*;
use crate::app::engine::{local, model};
use crate::app::keystore;
use crate::core::{cloud, config::Engine, languages};
use gtk::{glib, prelude::*};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::{mpsc, Mutex};
use std::time::Duration;
pub(super) type UiResult<T> = Result<T, &'static str>;
const WORK_FAILED: &str = "Background work failed. Try again.";
static KEYRING: Mutex<()> = Mutex::new(());
pub(super) fn set_if_changed(label: &gtk::Label, text: &str) {
    if label.label() != text {
        label.set_label(text);
    }
}
pub(super) fn submit(event: crate::app::coordinator::Event) -> UiResult<()> {
    use crate::app::coordinator::{self, Phase};
    if coordinator::phase() != Phase::Idle {
        return Err(
            "Hlas is busy. Stop dictation or wait for processing to finish, then try again.",
        );
    }
    // The phase can change before send; this small check/send race is acceptable for GUI actions.
    coordinator::send(event);
    Ok(())
}
/// Signals hold their window weakly to avoid reference cycles.
pub(super) fn on_click<T: 'static>(ui: &Rc<T>, button: &gtk::Button, action: fn(&Rc<T>)) {
    let weak = Rc::downgrade(ui);
    button.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            action(&ui);
        }
    });
}
type Task<T> = Rc<RefCell<Vec<Observer<T>>>>;
type Observer<T> = (Box<dyn Fn() -> bool>, Box<dyn FnOnce(UiResult<T>)>);
fn deliver<T: Clone>(task: &Task<T>, result: UiResult<T>) {
    let observers = std::mem::take(&mut *task.borrow_mut());
    for (active, done) in observers {
        if active() {
            done(result.clone());
        }
    }
}
fn complete(id: u64) {
    let done = COMPLETIONS.with_borrow_mut(|pending| pending.remove(&id));
    if let Some(done) = done {
        done();
    }
}
/// One GTK handoff, including worker panic; no polling timer for writes or HTTP.
pub(super) fn background<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
    done: impl FnOnce(UiResult<T>) + 'static,
) {
    let (tx, rx) = mpsc::sync_channel(1);
    let id = NEXT.with(|next| next.replace(next.get() + 1));
    let completion = move || done(rx.try_recv().unwrap_or(Err(WORK_FAILED)));
    COMPLETIONS.with_borrow_mut(|pending| pending.insert(id, Box::new(completion)));
    if std::thread::Builder::new()
        .name("hlas-ui-work".into())
        .spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(work))
                .map_err(|_| WORK_FAILED);
            let _ = tx.send(result);
            super::invoke(move || complete(id));
        })
        .is_err()
    {
        glib::idle_add_local_once(move || complete(id));
    }
}
/// Keep one worker per slot; obsolete or hidden subscribers receive nothing.
fn shared<T: Clone + Send + 'static>(
    task: &Task<T>,
    work: impl FnOnce() -> T + Send + 'static,
    active: impl Fn() -> bool + 'static,
    done: impl FnOnce(UiResult<T>) + 'static,
) {
    let running = !task.borrow().is_empty();
    {
        let mut observers = task.borrow_mut();
        observers.retain(|(active, _)| active());
        observers.push((Box::new(active), Box::new(done)));
    }
    if !running {
        let task = task.clone();
        background(work, move |result| deliver(&task, result));
    }
}
thread_local! {
    static NEXT: Cell<u64> = const { Cell::new(0) };
    static COMPLETIONS: RefCell<HashMap<u64, Box<dyn FnOnce()>>> = RefCell::new(HashMap::new());
    static KEYS: RefCell<HashMap<&'static str, Task<UiResult<Option<String>>>>> = RefCell::new(HashMap::new());
    static DEVICES: Task<Vec<String>> = Task::default();
}
/// One weak timer per visible window; reopening before a tick cannot duplicate it.
#[derive(Default)]
pub(super) struct VisibleTimer(Cell<bool>);
impl VisibleTimer {
    pub fn start<T: 'static>(
        ui: &Rc<T>,
        interval: Duration,
        state: fn(&T) -> (&gtk::Window, &VisibleTimer),
        tick: fn(&T),
    ) {
        let (_, timer) = state(ui);
        if timer.0.replace(true) {
            return;
        }
        let weak = Rc::downgrade(ui);
        glib::timeout_add_local(interval, move || {
            let Some(ui) = weak.upgrade() else {
                return glib::ControlFlow::Break;
            };
            let (window, timer) = state(&ui);
            if !window.is_visible() {
                timer.0.set(false);
                return glib::ControlFlow::Break;
            }
            tick(&ui);
            glib::ControlFlow::Continue
        });
    }
}
pub(super) struct EnginePicker {
    pub widget: gtk::Box,
    pub buttons: Vec<gtk::ToggleButton>,
    engines: &'static [Engine],
    selection: Rc<Cell<Engine>>,
    note: gtk::Label,
}
impl EnginePicker {
    pub fn new(engines: &'static [Engine]) -> Self {
        let names: Vec<_> = engines
            .iter()
            .map(|engine| match engine {
                Engine::Local => "On this PC",
                Engine::HlasCloud => "Hlas Cloud",
                Engine::Groq => "Groq",
                Engine::OpenAI => "OpenAI",
                Engine::Gemini => "Gemini",
                Engine::ElevenLabs => "ElevenLabs",
            })
            .collect();
        let (group, buttons) = segmented(&names);
        let note = dim("");
        let widget = column(10, &[&group, &note]);
        let selection = Rc::new(Cell::new(engines[0]));
        for (button, engine) in buttons.iter().zip(engines.iter().copied()) {
            let selection = selection.clone();
            let note = note.clone();
            button.connect_toggled(move |button| {
                if button.is_active() {
                    selection.set(engine);
                    note.set_label(engine_note(engine));
                }
            });
        }
        buttons[0].set_active(true);
        Self {
            widget,
            buttons,
            engines,
            selection,
            note,
        }
    }
    pub fn selected(&self) -> Engine {
        self.selection.get()
    }
    pub fn select(&self, engine: Engine) {
        for (button, value) in self.buttons.iter().zip(self.engines) {
            button.set_active(*value == engine);
        }
        self.selection.set(engine);
        self.note.set_label(engine_note(engine));
    }
}
pub(super) fn engine_note(engine: Engine) -> &'static str {
    match engine {
        Engine::Local => {
            "Free offline transcription. Turbo uses less memory. Large v3 takes longer."
        }
        Engine::HlasCloud => "Hlas Cloud. 5 days free, no card. Audio via Hlas to Google or Groq.",
        Engine::Groq => "Groq Whisper with your API key. Groq may charge for usage.",
        Engine::OpenAI => "OpenAI with your API key. OpenAI may charge for usage.",
        Engine::Gemini => "Gemini Transcribe 1 with your key. Google may charge for usage.",
        Engine::ElevenLabs => {
            "ElevenLabs Scribe v3 with your key. ElevenLabs may charge or use audio to improve its models."
        }
    }
}
pub(super) fn language_choice() -> gtk::DropDown {
    let items = language_items();
    gtk::DropDown::from_strings(&items.iter().map(String::as_str).collect::<Vec<_>>())
}
/// Selection survives enumeration, including disconnected saved microphones.
pub(super) struct Microphones {
    pub choice: gtk::DropDown,
    names: RefCell<Vec<String>>,
    revision: Cell<u64>,
}
impl Microphones {
    pub fn new() -> Rc<Self> {
        Rc::new(Self {
            choice: gtk::DropDown::from_strings(&["System default"]),
            names: RefCell::new(vec![String::new()]),
            revision: Cell::new(0),
        })
    }
    pub fn selected(&self) -> String {
        self.names
            .borrow()
            .get(self.choice.selected() as usize)
            .cloned()
            .unwrap_or_default()
    }
    pub fn set(&self, devices: Vec<String>, wanted: &str) -> usize {
        let count = devices.len();
        let names = mic_choices(devices, wanted);
        let labels: Vec<_> = names
            .iter()
            .map(|name| {
                if name.is_empty() {
                    "System default"
                } else {
                    name.as_str()
                }
            })
            .collect();
        self.choice.set_model(Some(&gtk::StringList::new(&labels)));
        self.choice.set_selected(mic_index(&names, wanted));
        *self.names.borrow_mut() = names;
        count
    }
    pub fn scan(
        self: &Rc<Self>,
        window: &gtk::Window,
        saved: &str,
        done: impl FnOnce(UiResult<usize>) + 'static,
    ) {
        let revision = self.revision.get() + 1;
        self.revision.set(revision);
        self.set(Vec::new(), saved);
        let (window, current, ui) = (window.downgrade(), self.clone(), self.clone());
        let active = move || {
            window.upgrade().is_some_and(|w| w.is_visible()) && current.revision.get() == revision
        };
        let done = move |result: UiResult<Vec<String>>| {
            let wanted = ui.selected();
            done(result.map(|devices| ui.set(devices, &wanted)));
        };
        DEVICES.with(|task| shared(task, crate::app::mic::device_names, active, done));
    }
}
pub(super) fn language_items() -> Vec<String> {
    std::iter::once(languages::AUTO)
        .chain(languages::ALL.iter().copied())
        .map(|(code, name)| format!("{name} ({code})"))
        .collect()
}
pub(super) fn language_index(code: &str) -> u32 {
    languages::ALL
        .iter()
        .position(|(c, _)| *c == code)
        .map_or(0, |i| (i + 1) as u32)
}
pub(super) fn language_at(index: u32) -> String {
    (index as usize)
        .checked_sub(1)
        .and_then(|i| languages::ALL.get(i))
        .map_or(languages::AUTO.0, |(code, _)| *code)
        .to_string()
}
pub(super) fn mic_choices(devices: Vec<String>, saved: &str) -> Vec<String> {
    let mut names = vec![String::new()];
    names.extend(devices.into_iter().filter(|name| !name.is_empty()));
    if !saved.is_empty() && !names.iter().any(|name| name == saved) {
        names.push(saved.to_string());
    }
    names
}
pub(super) fn mic_index(names: &[String], wanted: &str) -> u32 {
    names
        .iter()
        .position(|name| name == wanted)
        .map_or(0, |i| i as u32)
}
pub(super) fn set_launch(wanted: bool, error: &gtk::Label) -> bool {
    use crate::linux::autostart;
    error.set_visible(false);
    if wanted == autostart::is_enabled() {
        return true;
    }
    match autostart::set(wanted) {
        Ok(()) => true,
        Err(e) => {
            log::error!("autostart change failed: {e:#}");
            error.set_label(&launch_error_text(&format!("{e:#}")));
            error.set_visible(true);
            false
        }
    }
}
pub(super) fn launch_error_text(error: &str) -> String {
    if error.starts_with("Launch at login") {
        format!("{error}.")
    } else {
        format!("Could not change launch at login: {error}")
    }
}
pub(super) struct ModelCard {
    pub widget: gtk::Box,
    status: gtk::Label,
    button: gtk::Button,
    bar: gtk::ProgressBar,
}
impl ModelCard {
    pub fn new() -> Self {
        let title = bold("Local model");
        let status = dim("");
        status.set_hexpand(true);
        let button = button("Download", "");
        button.set_valign(gtk::Align::Center);
        let row = line(18, &[&status, &button]);
        let bar = gtk::ProgressBar::new();
        let widget = section(&[&title, &row, &bar]);
        button.connect_clicked(|_| {
            if model::status().active {
                model::cancel();
            } else {
                model::start();
            }
        });
        Self {
            widget,
            status,
            button,
            bar,
        }
    }
    pub fn refresh(&self) {
        let (text, button, enabled, fraction) =
            model_view(local::cpu_supported(), model::present(), &model::status());
        set_if_changed(&self.status, &text);
        self.button.set_label(button);
        self.button.set_sensitive(enabled);
        self.bar.set_fraction(fraction);
    }
}
fn model_view(
    cpu: bool,
    present: bool,
    status: &model::Status,
) -> (String, &'static str, bool, f64) {
    let text = if !cpu {
        "This processor cannot run the local engine. Use Hlas Cloud or your own API key.".into()
    } else if present {
        format!("Ready. Whisper {}, works offline.", model::label())
    } else if status.active && status.verifying {
        "Verifying download...".into()
    } else if status.active {
        format!("Downloading model... {}%", status.percent)
    } else {
        status
            .error
            .clone()
            .unwrap_or_else(|| format!("Download Whisper {} to work offline.", model::label()))
    };
    let (button, enabled, fraction) = match (cpu, present, status.active) {
        (false, _, _) => ("Unavailable", false, 0.0),
        (_, true, _) => ("Ready", false, 1.0),
        (_, _, true) => ("Cancel", true, f64::from(status.percent.min(100)) / 100.0),
        _ => ("Download", true, 0.0),
    };
    (text, button, enabled, fraction)
}
/// None means unreadable/loading; Some(None) means successfully read and absent.
#[derive(Default)]
struct SecretState {
    baseline: Option<Option<String>>,
    dirty: bool,
    revision: u64,
}
impl SecretState {
    fn reset(&mut self) -> u64 {
        self.baseline = None;
        self.dirty = false;
        self.revision += 1;
        self.revision
    }
    fn edited(&mut self) {
        self.dirty = true;
        self.revision += 1;
    }
    fn pending(&self, account: &'static str, text: &str) -> UiResult<Option<SecretWrite>> {
        if !self.dirty {
            return Ok(None);
        }
        let expected = self
            .baseline
            .clone()
            .ok_or("Could not read this key. Reopen this window to retry.")?;
        let value = if account == keystore::HLAS_CLOUD && !text.trim().is_empty() {
            cloud::normalize_key(text)
                .ok_or("That does not look like a licence key (hlas_XXXXX-...).")?
        } else {
            text.trim().to_string()
        };
        // A key typed back to the saved one is unchanged, whatever its format.
        if expected.as_deref().unwrap_or("") == value {
            return Ok(None);
        }
        let engine = match account {
            keystore::GROQ => Some(Engine::Groq),
            keystore::OPENAI => Some(Engine::OpenAI),
            keystore::GEMINI => Some(Engine::Gemini),
            keystore::ELEVENLABS => Some(Engine::ElevenLabs),
            _ => None,
        };
        if let Some(problem) = engine.and_then(|e| crate::core::keys::format_problem(e, &value)) {
            return Err(problem);
        }
        Ok(Some(SecretWrite {
            account,
            expected,
            value,
        }))
    }
}
struct SecretWrite {
    account: &'static str,
    expected: Option<String>,
    value: String,
}
/// Check again on the worker so an activation link or another window wins over
/// a stale form. Secret Service offers no atomic compare-and-swap operation.
fn write_secret(write: &SecretWrite) -> UiResult<()> {
    let _write = KEYRING.lock().unwrap_or_else(|e| e.into_inner());
    let current = keystore::read_key(write.account)
        .map_err(|_| "Could not read the system keyring. Key was not saved.")?;
    check_secret(write.expected.as_deref(), current.as_deref(), &write.value)?;
    if current.as_deref().unwrap_or("") == write.value {
        return Ok(());
    }
    let result = if write.value.is_empty() {
        keystore::delete_key(write.account)
    } else {
        keystore::set_key(write.account, &write.value)
    };
    result.map_err(|_| "Could not save this key to the system keyring. Try again.")
}
fn check_secret(expected: Option<&str>, current: Option<&str>, wanted: &str) -> UiResult<()> {
    if current != expected && current.unwrap_or("") != wanted {
        Err("This key changed elsewhere. Reopen this window before saving it.")
    } else {
        Ok(())
    }
}
pub(super) struct SecretField {
    pub widget: gtk::Box,
    pub entry: gtk::PasswordEntry,
    account: &'static str,
    note: gtk::Label,
    state: RefCell<SecretState>,
    syncing: Cell<bool>,
    busy: Cell<bool>,
}
impl SecretField {
    pub fn new(account: &'static str, width: i32) -> Rc<Self> {
        let entry = gtk::PasswordEntry::new();
        entry.set_show_peek_icon(true);
        entry.set_size_request(width, -1);
        let note = dim("");
        let widget = column(4, &[&entry, &note]);
        let field = Rc::new(Self {
            widget,
            entry,
            account,
            note,
            state: RefCell::new(SecretState::default()),
            syncing: Cell::new(false),
            busy: Cell::new(false),
        });
        let weak = Rc::downgrade(&field);
        field.entry.connect_changed(move |_| {
            if let Some(field) = weak.upgrade() {
                if !field.syncing.get() {
                    field.state.borrow_mut().edited();
                }
            }
        });
        field
    }
    pub fn revision(&self) -> u64 {
        self.state.borrow().revision
    }
    pub fn has_key(&self) -> bool {
        matches!(self.state.borrow().baseline, Some(Some(_)))
    }
    pub fn empty_ready(&self) -> bool {
        !self.busy.get()
            && self.state.borrow().baseline == Some(None)
            && self.entry.text().trim().is_empty()
    }
    pub fn available(&self) -> bool {
        self.state.borrow().baseline.is_some()
    }
    fn set_text(&self, value: &str) {
        self.syncing.set(true);
        self.entry.set_text(value);
        self.syncing.set(false);
    }
    /// For an explicitly accepted trial result, never for a keyring load.
    pub fn edit(&self, value: &str) {
        self.set_text(value);
        self.state.borrow_mut().edited();
    }
    pub fn load(self: &Rc<Self>, window: &gtk::Window, done: impl FnOnce(bool) + 'static) {
        if self.busy.get() {
            done(false);
            return;
        }
        let revision = self.state.borrow_mut().reset();
        self.set_text("");
        self.entry.set_sensitive(false);
        self.note.set_label("Reading system keyring...");
        let (account, field) = (self.account, self.clone());
        let (window, current) = (window.downgrade(), self.clone());
        let active = move || {
            window.upgrade().is_some_and(|w| w.is_visible()) && current.revision() == revision
        };
        let done = move |result: UiResult<UiResult<Option<String>>>| match result.and_then(|r| r) {
            Ok(value) => {
                field.state.borrow_mut().baseline = Some(value.clone());
                field.set_text(value.as_deref().unwrap_or(""));
                field.note.set_label("");
                field.entry.set_sensitive(true);
                done(true);
            }
            Err(message) => {
                field.note.set_label(message);
                done(false);
            }
        };
        let unreadable = "Could not read the system keyring. Unlock it and try again.";
        let read = move || {
            let _read = KEYRING.lock().unwrap_or_else(|e| e.into_inner());
            keystore::read_key(account).map_err(|_| unreadable)
        };
        KEYS.with_borrow_mut(|slots| shared(slots.entry(account).or_default(), read, active, done));
    }
}
/// Save only explicit edits. Each result belongs to its original account and
/// field; failed writes keep the draft and remain retryable.
pub(super) fn save_secrets(fields: Vec<Rc<SecretField>>, done: impl FnOnce(bool) + 'static) {
    let mut writes = Vec::new();
    let mut pending = Vec::new();
    let mut valid = true;
    for field in &fields {
        if field.busy.get() {
            valid = false;
            continue;
        }
        let write = field
            .state
            .borrow()
            .pending(field.account, &field.entry.text());
        match write {
            Ok(Some(write)) => {
                field.busy.set(true);
                field.entry.set_sensitive(false);
                field.note.set_label("Saving key...");
                writes.push(write);
                pending.push((field.clone(), field.revision()));
            }
            Ok(None) => {
                if field.available() {
                    field.state.borrow_mut().dirty = false;
                    field.note.set_label("");
                } else {
                    valid = false;
                }
            }
            Err(message) => {
                field.note.set_label(message);
                valid = false;
            }
        }
    }
    if writes.is_empty() {
        done(valid);
        return;
    }
    background(
        move || {
            writes
                .into_iter()
                .map(|w| write_secret(&w).map(|()| w.value))
                .collect::<Vec<_>>()
        },
        move |result| {
            let results =
                result.unwrap_or_else(|message| pending.iter().map(|_| Err(message)).collect());
            for ((field, revision), result) in pending.into_iter().zip(results) {
                field.busy.set(false);
                if field.revision() != revision {
                    valid = false;
                    continue;
                }
                field.entry.set_sensitive(true);
                match result {
                    Ok(value) => {
                        let mut state = field.state.borrow_mut();
                        state.baseline = Some((!value.is_empty()).then(|| value.clone()));
                        state.dirty = false;
                        drop(state);
                        field.set_text(&value);
                        field.note.set_label("");
                        check_saved_key(&field, value);
                    }
                    Err(message) => {
                        field.note.set_label(message);
                        valid = false;
                    }
                }
            }
            done(valid);
        },
    );
}
/// Ask the provider whether a newly saved API key works. A later edit of the
/// field wins over this answer.
fn check_saved_key(field: &Rc<SecretField>, value: String) {
    let engine = match field.account {
        keystore::GROQ => Engine::Groq,
        keystore::OPENAI => Engine::OpenAI,
        keystore::GEMINI => Engine::Gemini,
        keystore::ELEVENLABS => Engine::ElevenLabs,
        _ => return,
    };
    if value.is_empty() {
        return;
    }
    let field = field.clone();
    let revision = field.revision();
    field.note.set_label("Checking the key...");
    background(
        move || crate::app::engine::cloud::check_key(engine, &value),
        move |result| {
            if field.revision() != revision {
                return;
            }
            let message = match result {
                Ok(None) => "Key works.",
                Ok(Some(message)) => {
                    field.note.set_label(&message);
                    return;
                }
                Err(_) => "",
            };
            field.note.set_label(message);
        },
    );
}
/// A new request or field edit invalidates all older HTTP completions.
#[derive(Default)]
pub(super) struct Requests(Cell<u64>);
impl Requests {
    pub fn begin(&self) -> u64 {
        self.0.set(self.0.get() + 1);
        self.0.get()
    }
    pub fn current(&self, request: u64) -> bool {
        self.0.get() == request
    }
    pub fn accepts(&self, request: u64, revision: u64, current: u64) -> bool {
        self.current(request) && revision == current
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn linux_copy_uses_short_dashes() {
        for source in [
            include_str!("settings.rs"),
            include_str!("onboarding.rs"),
            include_str!("history.rs"),
            include_str!("common.rs"),
            include_str!("style.rs"),
            include_str!("result.rs"),
            include_str!("mod.rs"),
        ] {
            assert!(!source.contains(['\u{2013}', '\u{2014}']));
        }
        let tour = include_str!("onboarding.rs");
        for unsupported in ["Windows", "Hold"] {
            assert!(!tour.contains(unsupported));
        }
    }
    #[test]
    fn secret_edits_external_changes_and_stale_requests() {
        let mut state = SecretState::default();
        state.reset();
        assert!(state.pending(keystore::GROQ, "").unwrap().is_none());
        state.baseline = Some(Some("saved".into()));
        assert!(state.pending(keystore::GROQ, "").unwrap().is_none());
        state.edited();
        assert_eq!(
            state.pending(keystore::GROQ, "").unwrap().unwrap().value,
            ""
        );
        state.baseline = None;
        assert!(state.pending(keystore::GROQ, "new").is_err());
        for wanted in ["", "trial"] {
            assert!(check_secret(None, Some("paid"), wanted).is_err());
            assert!(check_secret(Some("old"), Some("paid"), wanted).is_err());
        }
        assert!(check_secret(Some("old"), Some("old"), "new").is_ok());
        assert!(check_secret(None, Some("new"), "new").is_ok());
        let requests = Requests::default();
        let trial = requests.begin();
        assert!(requests.accepts(trial, 1, 1));
        assert!(!requests.accepts(trial, 1, 2));
        let check = requests.begin();
        assert!(!requests.accepts(trial, 1, 1));
        assert!(requests.accepts(check, 3, 3));
    }
    #[test]
    fn language_microphone_and_model_views() {
        assert_eq!(language_items()[0], "Auto-detect (auto)");
        for (code, _) in languages::ALL {
            assert_eq!(language_at(language_index(code)), *code);
        }
        assert_eq!(language_at(u32::MAX), "auto");
        assert_eq!(language_index("unknown"), 0);
        let names = mic_choices(vec!["USB".into(), String::new()], "Headset");
        assert_eq!(names, ["", "USB", "Headset"]);
        assert_eq!(mic_index(&names, "Headset"), 2);
        assert_eq!(mic_index(&names, "unknown"), 0);
        let idle = model::Status::default();
        assert!(!model_view(false, false, &idle).2);
        assert_eq!(model_view(true, true, &idle).3, 1.0);
        let downloading = model::Status {
            active: true,
            percent: 240,
            ..Default::default()
        };
        let view = model_view(true, false, &downloading);
        assert_eq!((view.1, view.2, view.3), ("Cancel", true, 1.0));
        let failed = model::Status {
            error: Some("No connection.".into()),
            ..Default::default()
        };
        assert_eq!(model_view(true, false, &failed).0, "No connection.");
    }
}
