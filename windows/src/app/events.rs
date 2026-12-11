//! Types the coordinator sends to the desktop layer.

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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HotkeyEvent {
    Down,
    Up,
    Chord,
    Escape,
}

pub enum Command {
    OpenSettings,
    OpenHistory,
    /// Welcome tour at a step (0 to 3).
    OpenOnboarding(usize),
    ShowResult {
        text: String,
        original: String,
        message: String,
    },
    /// File picker for "Transcribe audio file".
    PickAudioFile,
}
