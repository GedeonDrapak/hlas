//! Everything that touches Windows: hotkey hook, clipboard, overlay pill,
//! tray and native windows. The dictation logic itself is in `crate::app`;
//! `platform.rs` lists what it uses from here.

pub mod app;
pub mod autostart;
pub mod clipboard;
pub mod computer_sound;
pub mod dialog;
pub mod hotkey;
pub mod inject;
pub mod overlay;
pub mod platform;
pub mod power;
pub mod privacy;
pub mod shell;
pub mod single_instance;
pub mod tray;
pub mod ui;

/// Wide, NUL-terminated string for Win32 calls.
pub fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}
