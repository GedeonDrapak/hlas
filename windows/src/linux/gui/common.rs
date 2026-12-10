//! Shared GTK controls and worker handoff. No keyring or ALSA calls on GTK.

use super::style;
use crate::app::engine::{local, model};
use crate::app::keystore;
use crate::core::{cloud, languages};
use gtk::{glib, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::{mpsc, Mutex};
use std::time::Duration;

/// The completion runs on GTK, even when the window was hidden meanwhile.
pub(super) fn background<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
    done: impl FnOnce(Result<T, &'static str>) + 'static,
) {
    let (tx, rx) = mpsc::sync_channel(1);
    if std::thread::Builder::new()
        .name("hlas-ui-work".into())
        .spawn(move || {
            let _ = tx.send(work());
        })
        .is_err()
    {
        done(Err("Could not start background work. Try again."));
        return;
    }
    let mut done = Some(done);
    glib::timeout_add_local(Duration::from_millis(50), move || {
        let result = match rx.try_recv() {
            Ok(value) => Ok(value),
            Err(mpsc::TryRecvError::Empty) => return glib::ControlFlow::Continue,
            Err(mpsc::TryRecvError::Disconnected) => Err("Background work failed. Try again."),
        };
        done.take().expect("one completion")(result);
        glib::ControlFlow::Break
    });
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

/// Keep a disconnected saved device selectable while a scan is pending too.
pub(super) fn mic_choices(devices: Vec<String>, saved: &str) -> Vec<String> {
    let mut names = vec![String::new()];
    names.extend(devices.into_iter().filter(|name| !name.is_empty()));
    if !saved.is_empty() && !names.iter().any(|name| name == saved) {
        names.push(saved.to_string());
    }
    names
}

pub(super) fn mic_label(name: &str) -> &str {
    if name.is_empty() {
        "System default"
    } else {
        name
    }
}

pub(super) fn mic_index(names: &[String], wanted: &str) -> u32 {
    names
        .iter()
        .position(|name| name == wanted)
        .map_or(0, |i| i as u32)
}

pub(super) fn set_microphones(choice: &gtk::DropDown, names: &[String], wanted: &str) {
    let labels: Vec<&str> = names.iter().map(|name| mic_label(name)).collect();
    choice.set_model(Some(&gtk::StringList::new(&labels)));
    choice.set_selected(mic_index(names, wanted));
}

pub(super) struct ModelCard {
    pub widget: gtk::Box,
    status: gtk::Label,
    button: gtk::Button,
    bar: gtk::ProgressBar,
}

impl ModelCard {
    pub fn new() -> Self {
        let widget = style::card();
        let title = style::label("", "");
        title.set_markup("<b>Local model</b>");
        widget.append(&title);
        let status = style::dim("");
        status.set_hexpand(true);
        let button = style::button("Download", "");
        button.set_valign(gtk::Align::Center);
        let row = style::hbox(18);
        row.append(&status);
        row.append(&button);
        widget.append(&row);
        let bar = gtk::ProgressBar::new();
        widget.append(&bar);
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
        let view = model_view(local::cpu_supported(), model::present(), &model::status());
        if self.status.label() != view.text {
            self.status.set_label(&view.text);
        }
        self.button.set_label(view.button);
        self.button.set_sensitive(view.enabled);
        self.bar.set_fraction(view.fraction);
    }
}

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
            "Verifying download...".into()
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
        view(
            status
                .error
                .clone()
                .unwrap_or_else(|| "The local engine needs a one-time 574 MB download.".into()),
            "Download",
            true,
            0.0,
        )
    }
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

    fn pending(
        &self,
        account: &'static str,
        text: &str,
    ) -> Result<Option<SecretWrite>, &'static str> {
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
        if expected.as_deref().unwrap_or("") == value {
            return Ok(None);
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
fn write_secret(write: &SecretWrite) -> Result<(), &'static str> {
    static WRITES: Mutex<()> = Mutex::new(());
    let _write = WRITES.lock().unwrap_or_else(|e| e.into_inner());
    let current = keystore::read_key(write.account)
        .map_err(|_| "Could not read the system keyring. Key was not saved.")?;
    check_secret_change(write.expected.as_deref(), current.as_deref(), &write.value)?;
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

fn check_secret_change(
    expected: Option<&str>,
    current: Option<&str>,
    wanted: &str,
) -> Result<(), &'static str> {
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
        let note = style::dim("");
        let widget = style::vbox(4);
        widget.append(&entry);
        widget.append(&note);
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
        self.state
            .borrow()
            .baseline
            .as_ref()
            .is_some_and(Option::is_some)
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

    pub fn load(self: &Rc<Self>, done: impl FnOnce(bool) + 'static) {
        if self.busy.get() {
            done(false);
            return;
        }
        let revision = self.state.borrow_mut().reset();
        self.set_text("");
        self.entry.set_sensitive(false);
        self.note.set_label("Reading system keyring...");
        let (account, weak) = (self.account, Rc::downgrade(self));
        background(
            move || {
                keystore::read_key(account)
                    .map_err(|_| "Could not read the system keyring. Reopen this window to retry.")
            },
            move |result| {
                let Some(field) = weak.upgrade() else {
                    return;
                };
                if field.revision() != revision {
                    done(false);
                    return;
                }
                match result.and_then(|r| r) {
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
                }
            },
        );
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
                .map(|w| {
                    let result = write_secret(&w);
                    (w.value, result)
                })
                .collect::<Vec<_>>()
        },
        move |result| {
            let results = result.unwrap_or_else(|message| {
                pending
                    .iter()
                    .map(|_| (String::new(), Err(message)))
                    .collect()
            });
            for ((field, revision), (value, result)) in pending.into_iter().zip(results) {
                field.busy.set(false);
                if field.revision() != revision {
                    valid = false;
                    continue;
                }
                field.entry.set_sensitive(true);
                match result {
                    Ok(()) => {
                        let mut state = field.state.borrow_mut();
                        state.baseline = Some(if value.is_empty() {
                            None
                        } else {
                            Some(value.clone())
                        });
                        state.dirty = false;
                        drop(state);
                        field.set_text(&value);
                        field.note.set_label("");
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

/// A new request or field edit invalidates all older HTTP completions.
#[derive(Default)]
pub(super) struct Requests(u64);
impl Requests {
    pub fn begin(&mut self) -> u64 {
        self.0 += 1;
        self.0
    }
    pub fn accepts(&self, request: u64, revision: u64, current: u64) -> bool {
        self.0 == request && revision == current
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unreadable_and_untouched_keys_never_produce_a_write() {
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
    }

    #[test]
    fn stale_forms_cannot_replace_or_delete_external_keys() {
        for wanted in ["", "trial"] {
            assert!(check_secret_change(None, Some("paid"), wanted).is_err());
            assert!(check_secret_change(Some("old"), Some("paid"), wanted).is_err());
        }
        assert!(check_secret_change(Some("old"), Some("old"), "new").is_ok());
        assert!(check_secret_change(None, Some("new"), "new").is_ok());
    }

    #[test]
    fn requests_reject_old_checks_trials_and_edited_fields() {
        let mut requests = Requests::default();
        let trial = requests.begin();
        assert!(requests.accepts(trial, 1, 1));
        assert!(!requests.accepts(trial, 1, 2));
        let check = requests.begin();
        assert!(!requests.accepts(trial, 1, 1));
        assert!(requests.accepts(check, 3, 3));
    }

    #[test]
    fn languages_round_trip() {
        assert_eq!(language_items()[0], "Auto-detect (auto)");
        for (code, _) in languages::ALL {
            assert_eq!(language_at(language_index(code)), *code);
        }
        assert_eq!(language_at(u32::MAX), "auto");
        assert_eq!(language_index("unknown"), 0);
    }

    #[test]
    fn microphones_preserve_disconnected_selection() {
        let names = mic_choices(vec!["USB".into(), String::new()], "Headset");
        assert_eq!(names, ["", "USB", "Headset"]);
        assert_eq!(mic_index(&names, "Headset"), 2);
        assert_eq!(mic_index(&names, "unknown"), 0);
        assert_eq!(mic_label(""), "System default");
    }

    #[test]
    fn model_card_handles_unavailable_progress_and_errors() {
        let idle = model::Status::default();
        assert!(!model_view(false, false, &idle).enabled);
        assert_eq!(model_view(true, true, &idle).fraction, 1.0);
        let downloading = model::Status {
            active: true,
            percent: 240,
            ..Default::default()
        };
        let view = model_view(true, false, &downloading);
        assert_eq!(
            (view.button, view.enabled, view.fraction),
            ("Cancel", true, 1.0)
        );
        let failed = model::Status {
            error: Some("No connection.".into()),
            ..Default::default()
        };
        assert_eq!(model_view(true, false, &failed).text, "No connection.");
    }
}
