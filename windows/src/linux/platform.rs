//! Desktop seam for the Linux build.

pub use super::{computer_sound, hotkey, inject, overlay, ui};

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
        super::gui::confirm(text, "Open")
    } else {
        super::gui::message("Hlas", text);
        false
    }
}

/// Asks in a window whose button says `action`.
pub fn confirm(text: &str, action: &'static str) -> bool {
    super::gui::confirm(text, action)
}

/// Keeps the computer awake while it lives.
pub struct Awake(Option<std::process::Child>);

/// `cat` waits on our pipe, so the lock ends with Hlas even after a crash.
pub fn stay_awake() -> Awake {
    use std::process::{Command, Stdio};
    let child = Command::new("systemd-inhibit")
        .args([
            "--what=idle:sleep",
            "--who=Hlas",
            "--why=Recording a meeting",
            "--mode=block",
            "cat",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
    if let Err(e) = &child {
        log::warn!("the computer may sleep during the meeting: {e}");
    }
    Awake(child.ok())
}

impl Drop for Awake {
    fn drop(&mut self) {
        if let Some(mut child) = self.0.take() {
            // wait() closes the pipe first and cat ends.
            let _ = child.wait();
        }
    }
}

const DOWNLOAD_PAGE: &str = "https://hlas.dev/#download";

fn download_page(target: &str) -> String {
    reqwest::Url::parse(target)
        .ok()
        .filter(|url| url.scheme() == "https" && url.host_str() == Some("hlas.dev"))
        .map(|url| url.to_string())
        .unwrap_or_else(|| DOWNLOAD_PAGE.to_string())
}

/// The shared updater uses this seam only for its download page.
pub fn open(target: &str) {
    super::shell::open(&download_page(target));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn download_page_requires_https_and_exact_host() {
        for target in ["https://hlas.dev/#download", "https://hlas.dev/download/"] {
            assert_eq!(download_page(target), target);
        }
        for target in [
            "http://hlas.dev/",
            "https://other.example/",
            "https://hlas.dev.other.example/",
            "https://hlas.dev@other.example/",
            "file:///etc/passwd",
            "/etc/passwd",
            "--help",
            "",
        ] {
            assert_eq!(download_page(target), DOWNLOAD_PAGE, "{target}");
        }
    }
}
