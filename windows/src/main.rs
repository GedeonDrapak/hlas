// Hlas - Windows push-to-talk dictation and experimental Linux CLI.
//
// Windows release builds hide the console. The `--transcribe` mode attaches
// to the parent console when it has one.
#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]
#![cfg_attr(not(windows), allow(dead_code))]

#[cfg(any(windows, target_os = "linux"))]
mod app;
mod core;
// Elsewhere (a Mac) `app` is not built, but the Gemini and ElevenLabs engines need only
// the core and reqwest (a dev-dependency), so their live tests run here too.
#[cfg(all(test, not(any(windows, target_os = "linux"))))]
#[path = "app/engine/elevenlabs.rs"]
mod elevenlabs_live;
#[cfg(all(test, not(any(windows, target_os = "linux"))))]
#[path = "app/engine/gemini.rs"]
mod gemini_live;
#[cfg(target_os = "linux")]
mod linux;
#[cfg(windows)]
mod win;

#[cfg(target_os = "linux")]
use linux::platform;
#[cfg(windows)]
use win::platform;

fn main() {
    #[cfg(any(windows, target_os = "linux"))]
    if std::env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("--local-recovery-stdin"))
    {
        std::process::exit(if app::recovery::worker().is_ok() {
            0
        } else {
            1
        });
    }
    #[cfg(windows)]
    {
        std::process::exit(win::app::main());
    }
    #[cfg(target_os = "linux")]
    {
        std::process::exit(linux::main());
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        eprintln!("Hlas for Windows only runs on Windows. `cargo test` checks the platform-independent core.");
        std::process::exit(1);
    }
}
