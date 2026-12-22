//! GTK is confined to `hlas-ui`; callers only pass owned commands.
//! No other code may acquire or run the default GLib context. `invoke` can
//! execute inline when a context is unowned, so this thread keeps ownership
//! from before GTK initialization until the main loop ends, including the
//! startup handshake. Other workers must use their own GLib contexts.
mod common;
mod history;
mod onboarding;
mod result;
mod settings;
mod style;
use crate::app::coordinator::Event;
use crate::app::events::Command;
use gtk::{glib, prelude::*};
use std::cell::RefCell;
use std::sync::{mpsc, OnceLock};
// None remembers a failed startup: a headless process must not retry or spam logs.
static CONTEXT: OnceLock<Option<glib::MainContext>> = OnceLock::new();
thread_local! {
    static AUDIO_PICKER: RefCell<Option<gtk::FileChooserNative>> = const { RefCell::new(None) };
}
/// Safe from any thread. The first call waits for GTK initialization so a
/// missing display can be reported to the caller before accepting its command.
pub fn send(command: Command) -> bool {
    invoke(move || dispatch(command))
}
fn invoke(action: impl FnOnce() + Send + 'static) -> bool {
    let Some(context) = CONTEXT.get_or_init(start) else {
        return false;
    };
    context.invoke(action);
    true
}
fn start() -> Option<glib::MainContext> {
    let (ready, receive) = mpsc::sync_channel(1);
    let spawned = std::thread::Builder::new()
        .name("hlas-ui".into())
        .spawn(move || {
            let context = glib::MainContext::default();
            let _owner = match context.acquire() {
                Ok(owner) => owner,
                Err(e) => {
                    log::warn!("GTK UI unavailable: {e}");
                    let _ = ready.send(None);
                    return;
                }
            };
            glib::set_prgname(Some("dev.hlas.Hlas"));
            if let Err(e) = gtk::init() {
                log::warn!("GTK UI unavailable: {e}");
                let _ = ready.send(None);
                return;
            }
            // gtk-rs requires initialization before this Window API.
            gtk::Window::set_default_icon_name("dev.hlas.Hlas");
            style::load();
            if ready.send(Some(context.clone())).is_ok() {
                glib::MainLoop::new(None, false).run();
            }
        });
    if let Err(e) = spawned {
        log::warn!("GTK UI thread failed: {e}");
        return None;
    }
    match receive.recv() {
        Ok(context) => context,
        Err(e) => {
            log::warn!("GTK UI startup failed: {e}");
            None
        }
    }
}
fn dispatch(command: Command) {
    match command {
        Command::OpenSettings => settings::present(),
        Command::OpenHistory => history::present(),
        Command::OpenOnboarding(step) => onboarding::present(step),
        Command::ShowResult {
            text,
            original,
            message,
        } => result::present(&text, &original, &message),
        Command::PickAudioFile => pick_audio_file(),
    }
}
fn pick_audio_file() {
    AUDIO_PICKER.with_borrow_mut(|slot| {
        let picker = slot.get_or_insert_with(|| {
            let picker = gtk::FileChooserNative::new(
                Some("Transcribe an audio file"),
                None::<&gtk::Window>,
                gtk::FileChooserAction::Open,
                Some("Transcribe"),
                Some("Cancel"),
            );
            picker.set_modal(true);
            let filter = gtk::FileFilter::new();
            filter.set_name(Some("Audio files"));
            for extension in ["wav", "mp3", "m4a", "aac", "mp4", "flac", "ogg"] {
                filter.add_pattern(&format!("*.{extension}"));
            }
            picker.add_filter(&filter);
            picker.connect_response(|picker, response| {
                if response == gtk::ResponseType::Accept {
                    if let Some(path) = picker.file().and_then(|file| file.path()) {
                        if let Err(message) = common::submit(Event::ImportFile(path)) {
                            self::message("Transcribe audio file", message);
                        }
                    }
                }
                picker.hide();
            });
            picker
        });
        picker.show();
    });
}
pub fn message(title: &str, body: &str) {
    let (dialog_title, dialog_body) = (title.to_owned(), body.to_owned());
    if !invoke(move || {
        let dialog = gtk::MessageDialog::builder()
            .title(&dialog_title)
            .text(&dialog_body)
            .message_type(gtk::MessageType::Info)
            .buttons(gtk::ButtonsType::Ok)
            .modal(true)
            .build();
        dialog.connect_response(|dialog, _| dialog.destroy());
        dialog.present();
    }) {
        use super::overlay::{escape_markup, DESKTOP_ENTRY, NOTIFICATION_ICON};
        if let Err(e) = notify_rust::Notification::new()
            .appname("Hlas")
            .summary(title)
            .body(&escape_markup(body))
            .icon(NOTIFICATION_ICON)
            .hint(notify_rust::Hint::DesktopEntry(DESKTOP_ENTRY.into()))
            .show()
        {
            log::warn!("message notification failed: {e}");
        }
    }
}

/// Called off GTK: wait for an explicit Open response without blocking its loop.
pub fn confirm(body: &str, action: &'static str) -> bool {
    let body = body.to_owned();
    let (answer, receive) = mpsc::sync_channel(1);
    if !invoke(move || {
        let dialog = gtk::MessageDialog::builder()
            .title("Hlas")
            .text(&body)
            .message_type(gtk::MessageType::Question)
            .modal(true)
            .build();
        dialog.add_button("Cancel", gtk::ResponseType::Cancel);
        dialog.add_button(action, gtk::ResponseType::Accept);
        dialog.set_default_response(gtk::ResponseType::Cancel);
        dialog.connect_response(move |dialog, response| {
            let _ = answer.send(response == gtk::ResponseType::Accept);
            dialog.destroy();
        });
        dialog.present();
    }) {
        return false;
    }
    receive.recv().unwrap_or(false)
}
