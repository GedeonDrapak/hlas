//! Status in place of the Windows pill: tray icon state and notifications (block 2C).
//!
//! The tray icon is the primary indicator, because GNOME shows no notification
//! banners in Do Not Disturb or fullscreen. Notifications are a complement:
//! one handle per dictation, shown, updated in place (same id) and closed.
//! Without a tray host (GNOME without AppIndicator) a notice also marks the
//! start of a recording, since nothing else would.
//!
//! Callers only push states into a channel; one `hlas-overlay` thread talks to
//! D-Bus. That keeps the coordinator free of D-Bus latency, and the blocking
//! D-Bus helpers (they run their own Tokio runtimes) never run inside someone
//! else's runtime.

use super::tray::{self, TrayStatus};
use crossbeam_channel::{Receiver, RecvTimeoutError, Sender};
use notify_rust::{Hint, Notification, NotificationHandle, Urgency};
use once_cell::sync::OnceCell;
use std::time::{Duration, Instant};

pub use crate::app::events::Pill;

/// Matches `packaging/linux/hlas.desktop`, so GNOME groups the notifications
/// under the app once it is installed.
pub(super) const DESKTOP_ENTRY: &str = "hlas";
pub(super) const NOTIFICATION_ICON: &str = "audio-input-microphone";

static TX: OnceCell<Sender<(Pill, Option<Duration>)>> = OnceCell::new();

/// Called once at startup, before the coordinator. Until then every call is a
/// no-op, so the CLI mode never touches D-Bus.
pub fn start() {
    let (tx, rx) = crossbeam_channel::unbounded();
    if TX.set(tx).is_err() {
        return;
    }
    std::thread::Builder::new()
        .name("hlas-overlay".into())
        .spawn(move || Overlay::default().run(rx))
        .expect("overlay thread");
}

pub fn show(pill: Pill) {
    send(pill, None);
}

/// Shows `pill`, then hides it after `duration` unless another state came in.
/// GNOME ignores the notification timeout, so the overlay thread closes it.
pub fn show_for(pill: Pill, duration: Duration) {
    send(pill, Some(duration));
}

pub fn hide() {
    send(Pill::Hidden, None);
}

/// The Windows pill draws a level meter; a notification cannot, and this is
/// called every 50 ms while recording.
pub fn set_level(_level: f32) {}

fn send(pill: Pill, duration: Option<Duration>) {
    if let Some(tx) = TX.get() {
        let _ = tx.send((pill, duration));
    }
}

/// What a pill means for the notification.
#[derive(Debug, Clone, PartialEq)]
pub(super) enum Notice {
    /// Close the dictation's notification, if one is open.
    Close,
    /// Show it or update it in place.
    Show {
        summary: String,
        body: String,
        critical: bool,
    },
}

/// The tray wording a dictation pill carries. Messages, Hidden and Cancelled
/// say nothing about the dictation: whether it still runs is the
/// coordinator's phase (`tray::status_for`).
pub(super) fn activity(pill: &Pill) -> Option<TrayStatus> {
    match pill {
        Pill::Recording { smart } => Some(TrayStatus::Recording { smart: *smart }),
        Pill::Transcribing => Some(TrayStatus::Busy("Transcribing".into())),
        Pill::Formatting => Some(TrayStatus::Busy("Making smart text".into())),
        Pill::Downloading(p) => Some(TrayStatus::Busy(format!("Downloading model {p}%"))),
        Pill::Hidden | Pill::Cancelled | Pill::Message { .. } => None,
    }
}

/// `no_tray` is `tray::no_tray_host()`: without a host there is no icon to
/// say "recording" and no menu to cancel from.
pub(super) fn notice(pill: &Pill, no_tray: bool) -> Notice {
    let cancel_hint = if no_tray {
        "Cancel with Esc (X11) or hlas --cancel."
    } else {
        "Cancel with Esc (X11), from the Hlas tray menu or with hlas --cancel."
    };
    let show = |summary: &str, body: &str, critical: bool| Notice::Show {
        summary: summary.into(),
        body: body.into(),
        critical,
    };
    match pill {
        // Transient, and GNOME drops the banner after about 4 s, so this
        // marks the start only. Transcribing then replaces it in place.
        Pill::Recording { .. } if no_tray => show(
            "Listening",
            "Stop with the hold key (X11) or run hlas --toggle again. Cancel with Esc (X11) or hlas --cancel.",
            false,
        ),
        // A new dictation starts with a fresh notification; the tray icon
        // already says "recording".
        Pill::Recording { .. } | Pill::Hidden | Pill::Cancelled => Notice::Close,
        Pill::Transcribing => show("Transcribing", cancel_hint, false),
        Pill::Formatting => show("Making smart text", cancel_hint, false),
        Pill::Downloading(p) => show(&format!("Downloading model {p}%"), cancel_hint, false),
        Pill::Message { text, error } => show("Hlas", &linux_wording(text), *error),
    }
}

/// Shared messages point at the Settings window, which Linux does not have
/// yet. Each known sentence gets its Linux way: the tray menu or
/// `hlas --set-key`. Anything else passes unchanged.
const LINUX_WORDING: &[(&str, &str)] = &[
    (
        "Your Hlas Cloud licence key was not recognised. Check it in Settings.",
        "Your Hlas Cloud licence key was not recognised. Store it again with hlas --set-key hlascloud.",
    ),
    (
        "Get Hlas Cloud in Settings or choose another engine.",
        "Get Hlas Cloud on hlas.dev or choose another engine in the tray menu.",
    ),
    (
        "Groq API key was rejected. Check it in Settings.",
        "Groq API key was rejected. Store it again with hlas --set-key groq.",
    ),
    (
        "OpenAI API key was rejected. Check it in Settings.",
        "OpenAI API key was rejected. Store it again with hlas --set-key openai.",
    ),
    (
        "Gemini API key was rejected. Check it in Settings.",
        "Gemini API key was rejected. Store it again with hlas --set-key gemini.",
    ),
    (
        "Choose Local in Settings or reconnect.",
        "Choose Engine, then On this PC (local) in the tray menu, or reconnect.",
    ),
    (
        "Add your Hlas Cloud licence key in Settings.",
        "Add your Hlas Cloud licence key with hlas --set-key hlascloud.",
    ),
    (
        "Add your Groq API key in Settings.",
        "Add your Groq API key with hlas --set-key groq.",
    ),
    (
        "Add your OpenAI API key in Settings.",
        "Add your OpenAI API key with hlas --set-key openai.",
    ),
    (
        "Add your Gemini API key in Settings.",
        "Add your Gemini API key with hlas --set-key gemini.",
    ),
    (
        "Smart text needs an OpenAI or Groq key in Settings.",
        "Smart text needs an OpenAI or Groq key: hlas --set-key openai (or groq).",
    ),
    (
        "Open Settings to download it.",
        "Choose Download local model in the tray menu.",
    ),
    (
        "Download it again in Settings.",
        "Delete it from the models folder (Open data folder in the tray menu) and download it again.",
    ),
    (
        "Connect one or pick it in Settings.",
        "Connect one or choose it in the system sound settings.",
    ),
    ("Choose Groq in Settings:", "Choose Groq in the tray menu:"),
];

pub(super) fn linux_wording(text: &str) -> String {
    LINUX_WORDING
        .iter()
        .fold(text.to_string(), |text, (from, to)| text.replace(from, to))
}

/// Every update re-shows the banner (GNOME treats it as new), so the
/// notification follows a download in 10 % steps. The tray shows every percent.
fn download_step(pill: &Pill) -> Option<u8> {
    match pill {
        Pill::Downloading(p) => Some(p / 10),
        _ => None,
    }
}

/// The notification server may interpret body markup (GNOME does).
pub(super) fn escape_markup(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(c),
        }
    }
    out
}

#[derive(Default)]
struct Overlay {
    current: Option<Pill>,
    handle: Option<NotificationHandle>,
}

impl Overlay {
    fn run(mut self, rx: Receiver<(Pill, Option<Duration>)>) {
        let mut hide_at: Option<Instant> = None;
        loop {
            let next = match hide_at {
                Some(at) => rx.recv_timeout(at.saturating_duration_since(Instant::now())),
                None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            match next {
                Ok((pill, duration)) => {
                    hide_at = duration.map(|d| Instant::now() + d);
                    self.apply(pill);
                }
                Err(RecvTimeoutError::Timeout) => {
                    hide_at = None;
                    self.apply(Pill::Hidden);
                }
                Err(RecvTimeoutError::Disconnected) => {
                    self.close();
                    return;
                }
            }
        }
    }

    fn apply(&mut self, pill: Pill) {
        if self.current.as_ref() == Some(&pill) {
            return;
        }
        let same_step = download_step(&pill).is_some()
            && self.current.as_ref().and_then(download_step) == download_step(&pill);
        if let Some(activity) = activity(&pill) {
            tray::set_activity(activity);
        }
        // The coordinator sets its phase before it sends the pill.
        tray::refresh();
        let notice = notice(&pill, tray::no_tray_host());
        self.current = Some(pill);
        match notice {
            Notice::Close => self.close(),
            Notice::Show { .. } if same_step && self.handle.is_some() => {}
            Notice::Show {
                summary,
                body,
                critical,
            } => self.notify(&summary, &body, critical),
        }
    }

    fn notify(&mut self, summary: &str, body: &str, critical: bool) {
        let mut n = Notification::new();
        n.appname("Hlas")
            .summary(summary)
            .body(&escape_markup(body))
            .icon(NOTIFICATION_ICON)
            .urgency(if critical {
                Urgency::Critical
            } else {
                Urgency::Normal
            })
            .hint(Hint::Transient(true))
            .hint(Hint::DesktopEntry(DESKTOP_ENTRY.into()));
        let replaced = self.handle.take().map(|old| old.id());
        let shown = match replaced {
            Some(id) => n.clone().id(id).show().or_else(|e| {
                // GNOME 46 drops a transient notification once its banner
                // hides (about 4 s) and then rejects the old id with
                // InvalidArgs "Invalid notification ID". Show a new one.
                log::debug!("replacing notification {id} failed, showing a new one: {e}");
                n.show()
            }),
            None => n.show(),
        };
        match shown {
            Ok(handle) => self.handle = Some(handle),
            Err(e) => log::warn!("notification failed: {e}"),
        }
    }

    fn close(&mut self) {
        if let Some(handle) = self.handle.take() {
            handle.close();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_messages_lose_the_settings_window() {
        use crate::core::errors::{LocalError, NetError, SmartTextError};
        let messages = [
            NetError::Http {
                status: 401,
                provider: "Hlas Cloud",
            }
            .to_string(),
            NetError::Http {
                status: 402,
                provider: "Hlas Cloud",
            }
            .to_string(),
            NetError::Http {
                status: 401,
                provider: "Groq",
            }
            .to_string(),
            NetError::Http {
                status: 403,
                provider: "OpenAI",
            }
            .to_string(),
            NetError::Http {
                status: 401,
                provider: "Gemini",
            }
            .to_string(),
            NetError::Offline.to_string(),
            NetError::MissingKey {
                provider: "Hlas Cloud",
            }
            .to_string(),
            NetError::MissingKey { provider: "Groq" }.to_string(),
            NetError::MissingKey { provider: "OpenAI" }.to_string(),
            NetError::MissingKey { provider: "Gemini" }.to_string(),
            SmartTextError::MissingKey.to_string(),
            LocalError::ModelMissing.to_string(),
            LocalError::ModelLoad.to_string(),
            LocalError::NoMicrophone.to_string(),
            LocalError::CpuUnsupported.to_string(),
        ];
        for message in messages {
            let linux = linux_wording(&message);
            assert!(!linux.contains("Settings"), "{message} -> {linux}");
            assert!(
                !linux.contains(['\u{2013}', '\u{2014}']),
                "long dash in {linux}"
            );
        }
        assert_eq!(
            linux_wording("Hlas Cloud is active."),
            "Hlas Cloud is active."
        );
    }

    #[test]
    fn dictation_pills_carry_tray_wording() {
        assert_eq!(
            activity(&Pill::Recording { smart: true }),
            Some(TrayStatus::Recording { smart: true })
        );
        assert_eq!(
            activity(&Pill::Transcribing),
            Some(TrayStatus::Busy("Transcribing".into()))
        );
        assert_eq!(
            activity(&Pill::Downloading(42)),
            Some(TrayStatus::Busy("Downloading model 42%".into()))
        );
    }

    #[test]
    fn side_pills_leave_the_dictation_state_alone() {
        assert_eq!(activity(&Pill::Hidden), None);
        assert_eq!(activity(&Pill::Cancelled), None);
        let msg = Pill::Message {
            text: "x".into(),
            error: true,
        };
        assert_eq!(activity(&msg), None);
    }

    #[test]
    fn pill_maps_to_notice() {
        assert_eq!(
            notice(&Pill::Recording { smart: false }, false),
            Notice::Close
        );
        assert_eq!(notice(&Pill::Hidden, false), Notice::Close);
        assert_eq!(notice(&Pill::Cancelled, false), Notice::Close);
        assert!(matches!(
            notice(&Pill::Formatting, false),
            Notice::Show {
                critical: false,
                ..
            }
        ));
        let error = Pill::Message {
            text: "Microphone failed".into(),
            error: true,
        };
        assert_eq!(
            notice(&error, false),
            Notice::Show {
                summary: "Hlas".into(),
                body: "Microphone failed".into(),
                critical: true,
            }
        );
        let info = Pill::Message {
            text: "ok".into(),
            error: false,
        };
        assert!(matches!(
            notice(&info, false),
            Notice::Show {
                critical: false,
                ..
            }
        ));
    }

    #[test]
    fn without_a_tray_host_recording_gets_a_notice_and_no_menu_hint() {
        let Notice::Show { summary, body, .. } = notice(&Pill::Recording { smart: true }, true)
        else {
            panic!("a recording without a tray host must be announced");
        };
        assert_eq!(summary, "Listening");
        assert!(body.contains("hlas --toggle") && body.contains("hlas --cancel"));
        assert!(body.contains("Stop with the hold key (X11)") && body.contains("Esc (X11)"));
        for pill in [Pill::Transcribing, Pill::Formatting, Pill::Downloading(5)] {
            let Notice::Show { body, .. } = notice(&pill, true) else {
                panic!("{pill:?} shows a notice");
            };
            assert!(!body.contains("tray"), "{body}");
            assert!(body.contains("Esc (X11)") && body.contains("hlas --cancel"));
            let Notice::Show { body, .. } = notice(&pill, false) else {
                panic!("{pill:?} shows a notice");
            };
            assert!(body.contains("tray menu"), "{body}");
            assert!(body.contains("Esc (X11)") && body.contains("hlas --cancel"));
        }
        assert_eq!(notice(&Pill::Hidden, true), Notice::Close);
        assert_eq!(notice(&Pill::Cancelled, true), Notice::Close);
    }

    #[test]
    fn download_updates_in_steps() {
        assert_eq!(download_step(&Pill::Downloading(3)), Some(0));
        assert_eq!(download_step(&Pill::Downloading(9)), Some(0));
        assert_eq!(download_step(&Pill::Downloading(10)), Some(1));
        assert_eq!(download_step(&Pill::Downloading(100)), Some(10));
        assert_eq!(download_step(&Pill::Transcribing), None);
    }

    #[test]
    fn markup_is_escaped() {
        assert_eq!(escape_markup("a <b> & c"), "a &lt;b&gt; &amp; c");
    }
}
