//! One Hlas per user session. A second launch (Start menu, installer finish
//! page, autostart) must not install a second keyboard hook - every
//! dictation would paste twice. It asks the running copy to open Settings
//! and exits.

use super::wide;
use once_cell::sync::Lazy;
use windows::core::PCWSTR;
use windows::Win32::Foundation::{
    GetLastError, ERROR_ALREADY_EXISTS, HANDLE, HWND, LPARAM, WPARAM,
};
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::WindowsAndMessaging::{PostMessageW, RegisterWindowMessageW};

/// Broadcast message the running instance answers by opening Settings.
pub static SHOW_MESSAGE: Lazy<u32> = Lazy::new(|| {
    let name = wide("HlasForWindows.ShowSettings");
    unsafe { RegisterWindowMessageW(PCWSTR(name.as_ptr())) }
});

/// Broadcast after a `hlas://activate` link stored a Hlas Cloud licence:
/// the running instance switches to Hlas Cloud and opens Settings.
pub static ACTIVATED_MESSAGE: Lazy<u32> = Lazy::new(|| {
    let name = wide("HlasForWindows.CloudActivated");
    unsafe { RegisterWindowMessageW(PCWSTR(name.as_ptr())) }
});

/// Broadcast by the installer before an upgrade: quit as soon as no
/// dictation is running, so a silent update never cuts a recording.
pub static QUIT_MESSAGE: Lazy<u32> = Lazy::new(|| {
    let name = wide("HlasForWindows.QuitWhenIdle");
    unsafe { RegisterWindowMessageW(PCWSTR(name.as_ptr())) }
});

/// When the installer asked Hlas to quit (seconds since the Unix epoch). The
/// request expires with the installer's wait, so a cancelled setup never
/// makes Hlas quit after a later dictation.
pub static QUIT_REQUESTED_AT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

pub fn now_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

pub fn quit_requested() -> bool {
    let at = QUIT_REQUESTED_AT.load(std::sync::atomic::Ordering::SeqCst);
    at != 0 && now_secs().saturating_sub(at) <= 130
}

/// Holds the mutex for the life of the process.
pub struct Guard(#[allow(dead_code)] HANDLE);

pub fn acquire() -> Option<Guard> {
    let name = wide("Local\\HlasForWindows.SingleInstance");
    unsafe {
        let handle = CreateMutexW(None, true, PCWSTR(name.as_ptr())).ok()?;
        if GetLastError() == ERROR_ALREADY_EXISTS {
            return None;
        }
        Some(Guard(handle))
    }
}

pub fn signal_existing() {
    let msg = *SHOW_MESSAGE;
    unsafe {
        let _ = PostMessageW(HWND(0xffff as _), msg, WPARAM(0), LPARAM(0));
    }
}

pub fn signal_activated() {
    let msg = *ACTIVATED_MESSAGE;
    unsafe {
        let _ = PostMessageW(HWND(0xffff as _), msg, WPARAM(0), LPARAM(0));
    }
}
