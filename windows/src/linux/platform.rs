//! Desktop seam for the Linux build.

pub use super::{hotkey, inject, overlay, ui};

/// Used by --version and the update check's Hlas-Linux/<version> User-Agent.
pub const NAME: &str = "Linux";
pub const INSTALL_ID_PREFIX: &str = "linux";

pub fn mic_allowed() -> bool {
    true
}

/// Informational only: displaying a message never confirms an action.
pub fn message(text: &str, _confirm: bool) -> bool {
    eprintln!("{text}");
    super::gui::message("Hlas", text);
    false
}

pub use super::shell::open;
