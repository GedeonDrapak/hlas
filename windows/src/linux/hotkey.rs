//! No global key hook on Linux: GNOME on Wayland gives apps no key-up.
//! Dictation is toggled by a desktop shortcut running `hlas --toggle`.

use crossbeam_channel::Sender;

pub use crate::app::events::HotkeyEvent;

pub fn start(_watch_vk: u32, _tx: Sender<HotkeyEvent>) {}

pub fn set_watch_vk(_vk: u32) {}

pub fn set_active(_active: bool) {}
