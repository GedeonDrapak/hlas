//! Desktop seam for the Linux build.

pub use super::{hotkey, inject, overlay, ui};

/// Used by --version and the update check's Hlas-Linux/<version> User-Agent.
pub const NAME: &str = "Linux";
pub const INSTALL_ID_PREFIX: &str = "linux";

pub fn mic_allowed() -> bool {
    true
}

/// Confirmation waits on the worker thread while GTK handles the response.
pub fn message(text: &str, confirm: bool) -> bool {
    eprintln!("{text}");
    if confirm {
        super::gui::confirm(text)
    } else {
        super::gui::message("Hlas", text);
        false
    }
}

pub use super::shell::open;
