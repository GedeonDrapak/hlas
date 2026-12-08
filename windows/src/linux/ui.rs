//! No windows in headless mode. The CLI writes transcripts directly.

pub enum Command {
    ShowResult {
        text: String,
        original: String,
        message: String,
    },
}

pub fn send(_command: Command) {}
