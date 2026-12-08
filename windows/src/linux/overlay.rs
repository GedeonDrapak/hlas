//! No status pill in headless mode.

use std::time::Duration;

#[derive(Debug, Clone, PartialEq)]
pub enum Pill {
    Hidden,
    Recording { smart: bool },
    Transcribing,
    Formatting,
    Downloading(u8),
    Cancelled,
    Message { text: String, error: bool },
}

pub fn show(_pill: Pill) {}

pub fn show_for(_pill: Pill, _duration: Duration) {}

pub fn hide() {}

pub fn set_level(_level: f32) {}
