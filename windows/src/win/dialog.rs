//! A plain topmost message box, used by the update check.

use super::wide;
use windows::core::PCWSTR;
use windows::Win32::UI::WindowsAndMessaging::{
    MessageBoxW, IDYES, MB_ICONINFORMATION, MB_OK, MB_SETFOREGROUND, MB_TOPMOST, MB_YESNO,
};

/// Shows `text` with OK, or with Yes/No when `ask` is set. True on Yes.
pub fn message(text: &str, ask: bool) -> bool {
    let body = wide(text);
    let title = wide("Hlas");
    let style = MB_TOPMOST
        | MB_SETFOREGROUND
        | if ask {
            MB_YESNO | MB_ICONINFORMATION
        } else {
            MB_OK | MB_ICONINFORMATION
        };
    unsafe { MessageBoxW(None, PCWSTR(body.as_ptr()), PCWSTR(title.as_ptr()), style) == IDYES }
}
