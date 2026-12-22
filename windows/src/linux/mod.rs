//! Linux layer. Desktop mode uses hold-to-dictate on X11 or `hlas --toggle`,
//! a tray icon and notifications; the CLI mode transcribes files.
//!
//! Who calls what across modules (keep these signatures stable):
//! - `app` (startup) calls `single_instance`, `overlay::start`, `tray::run`;
//! - `ui` opens GTK windows, with clipboard/notification fallbacks;
//! - `tray` and `single_instance` send `coordinator::Event::Toggle`/`Cancel`.

mod app;
pub mod autostart;
pub mod clipboard;
pub mod computer_sound;
pub mod gnome_shortcut;
pub mod gui;
pub mod hotkey;
pub mod inject;
pub mod overlay;
pub mod platform;
pub mod shell;
pub mod single_instance;
pub mod tray;
pub mod ui;

pub fn main() -> i32 {
    app::main()
}
