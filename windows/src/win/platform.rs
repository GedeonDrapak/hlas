//! What `crate::app` uses from Windows. This list is the whole seam: another
//! platform layer provides the same names and `crate::app` builds on it
//! unchanged.

pub use super::dialog::message;
pub use super::power::stay_awake;
pub use super::shell::open;
pub use super::{computer_sound, hotkey, inject, overlay, ui};

/// Shown in `--version` and sent in the update check's User-Agent.
pub const NAME: &str = "Windows";

/// Asks before `_action`. A message box has fixed Yes and No buttons.
pub fn confirm(text: &str, _action: &str) -> bool {
    message(text, true)
}

/// Prefix of the Hlas Cloud install id (`win-<hex>`).
pub const INSTALL_ID_PREFIX: &str = "win";

/// False when the Windows privacy switches block the microphone, so a
/// capture failure gets the actionable message.
pub fn mic_allowed() -> bool {
    super::privacy::mic_access().is_allowed()
}
