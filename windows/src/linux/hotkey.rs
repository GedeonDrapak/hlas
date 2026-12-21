//! Push-to-talk through XInput 2 on X11 or GlobalShortcuts on Wayland.
//! The desktop shortcut running `hlas --toggle` remains available everywhere.
//! Hlas never swallows keys. The Wayland compositor owns portal shortcuts.
//! On X11 raw events observe input without grabbing it, so
//! shortcuts still reach the focused app. Escape cancels active dictation but
//! also reaches that app. XTEST sources (including Hlas's paste) are ignored.
//! XI 2.0 intentionally suppresses raw events during another client's grab
//! (screen lock, game, VM), preventing hold-to-dictate and paste over a lock;
//! requesting XI 2.1+ would change this.

use super::inject::{session_type, SessionType};
use crate::core::hotkeys::Key;
use crossbeam_channel::Sender;
use once_cell::sync::Lazy;
use std::sync::Mutex;
use x11rb::connection::Connection;
use x11rb::protocol::{xinput, Event};

mod portal;

pub use crate::app::events::HotkeyEvent;
pub use portal::trigger as portal_trigger;

const XKB_EVDEV_OFFSET: u32 = 8;
const ESCAPE_KEYCODE: u32 = 1 + XKB_EVDEV_OFFSET;

static STATE: Lazy<Mutex<KeyState>> = Lazy::new(|| Mutex::new(KeyState::default()));

pub fn start(watch_vk: u32, tx: Sender<HotkeyEvent>) {
    match backend(
        std::env::var("XDG_SESSION_TYPE").ok().as_deref(),
        std::env::var("WAYLAND_DISPLAY").ok().as_deref(),
        std::env::var("DISPLAY").ok().as_deref(),
    ) {
        Backend::X11 => start_x11(watch_vk, tx),
        Backend::Portal => portal::start(watch_vk, tx),
        Backend::Unsupported => (),
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Backend {
    X11,
    Portal,
    Unsupported,
}

/// X11 listens for the key chosen in Settings. Elsewhere the desktop decides.
pub fn has_key_picker() -> bool {
    backend(
        std::env::var("XDG_SESSION_TYPE").ok().as_deref(),
        std::env::var("WAYLAND_DISPLAY").ok().as_deref(),
        std::env::var("DISPLAY").ok().as_deref(),
    ) == Backend::X11
}

fn backend(kind: Option<&str>, wayland: Option<&str>, display: Option<&str>) -> Backend {
    match session_type(kind, wayland, display) {
        SessionType::X11 => Backend::X11,
        SessionType::Wayland => Backend::Portal,
        SessionType::Unsupported => Backend::Unsupported,
    }
}

fn start_x11(watch_vk: u32, tx: Sender<HotkeyEvent>) {
    set_watch_vk(watch_vk);
    if let Err(error) = std::thread::Builder::new()
        .name("hlas-hotkey".into())
        .spawn(move || {
            if let Err(error) = run(tx) {
                log::warn!("X11 hotkey stopped: {error:#}; use hlas --toggle");
            }
        })
    {
        log::warn!("X11 hotkey thread failed: {error}; use hlas --toggle");
    }
}

/// Changes the X11 watched key and resets its held state immediately.
pub fn set_watch_vk(vk: u32) {
    STATE.lock().unwrap().set_watch_vk(vk);
    // The desktop owns the portal binding. Config changes preserve its held
    // state and must not open another dialog or rebind the shortcut.
    portal::set_watch_vk(vk);
}

/// Escape cancels active dictation without swallowing the key.
pub fn set_active(active: bool) {
    STATE.lock().unwrap().active = active;
}

fn run(tx: Sender<HotkeyEvent>) -> anyhow::Result<()> {
    let (connection, screen) = x11rb::connect(None)?;
    // Intentionally request XI 2.0: the server withholds raw events during
    // another client's active grab (screen lock, game, VM), preventing
    // hold-to-dictate and paste over a lock. XI 2.1+ would change this.
    let version = xinput::xi_query_version(&connection, 2, 0)?.reply()?;
    anyhow::ensure!(version.major_version >= 2, "XInput 2.0 is unavailable");
    xinput::xi_select_events(
        &connection,
        connection.setup().roots[screen].root,
        &[
            xinput::EventMask {
                deviceid: xinput::Device::ALL_MASTER.into(),
                mask: vec![
                    xinput::XIEventMask::RAW_KEY_PRESS | xinput::XIEventMask::RAW_KEY_RELEASE,
                ],
            },
            xinput::EventMask {
                deviceid: xinput::Device::ALL.into(),
                mask: vec![xinput::XIEventMask::HIERARCHY],
            },
        ],
    )?
    .check()?;
    // Subscribe before querying so device changes during startup are not lost.
    let mut ignored_sources = xtest_sources(&connection)?;
    loop {
        let (key, pressed) = match connection.wait_for_event()? {
            Event::XinputRawKeyPress(key) => (key, true),
            Event::XinputRawKeyRelease(key) => (key, false),
            Event::XinputHierarchy(_) => {
                // New master devices can bring new XTEST slave keyboards.
                ignored_sources = xtest_sources(&connection)?;
                continue;
            }
            Event::Error(error) => anyhow::bail!("XInput error: {error:?}"),
            _ => continue,
        };
        let event =
            STATE
                .lock()
                .unwrap()
                .handle(key.detail, pressed, key.sourceid, &ignored_sources);
        if let Some(event) = event {
            if tx.send(event).is_err() {
                return Ok(());
            }
        }
    }
}

fn xtest_sources(connection: &impl Connection) -> anyhow::Result<Vec<u16>> {
    let devices = xinput::xi_query_device(connection, xinput::Device::ALL)?.reply()?;
    Ok(devices
        .infos
        .into_iter()
        .filter(|device| {
            matches!(
                device.type_,
                xinput::DeviceType::SLAVE_KEYBOARD
                    | xinput::DeviceType::SLAVE_POINTER
                    | xinput::DeviceType::FLOATING_SLAVE
            ) && device.name.windows(5).any(|part| part == b"XTEST")
        })
        .map(|device| device.deviceid)
        .collect())
}

fn keycode(vk: u32) -> Option<u32> {
    // Standard evdev/XKB X keycodes are Linux evdev codes plus 8.
    Key::from_vk(vk).map(|key| u32::from(key.to_evdev()) + XKB_EVDEV_OFFSET)
}

#[derive(Default)]
struct KeyState {
    watch: Option<u32>,
    is_down: bool,
    chord_sent: bool,
    active: bool,
}

impl KeyState {
    fn set_watch_vk(&mut self, vk: u32) {
        let watch = keycode(vk);
        if self.watch != watch {
            self.watch = watch;
            self.is_down = false;
            self.chord_sent = false;
        }
    }

    fn handle(
        &mut self,
        key: u32,
        pressed: bool,
        source: u16,
        ignored_sources: &[u16],
    ) -> Option<HotkeyEvent> {
        if ignored_sources.contains(&source) {
            return None;
        }
        if Some(key) == self.watch {
            // A press while down is a repeat. A release lost to another
            // client's grab leaves us down; the next release sends Up.
            if pressed && !self.is_down {
                self.is_down = true;
                self.chord_sent = false;
                return Some(HotkeyEvent::Down);
            }
            if !pressed && self.is_down {
                self.is_down = false;
                return Some(HotkeyEvent::Up);
            }
        } else if pressed {
            if key == ESCAPE_KEYCODE && self.active {
                return Some(HotkeyEvent::Escape);
            }
            if self.is_down && !self.chord_sent {
                self.chord_sent = true;
                return Some(HotkeyEvent::Chord);
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CTRL: u32 = 105;
    const ALT: u32 = 108;
    const OTHER: u32 = 38;
    const PHYSICAL: u16 = 10;
    const XTEST: u16 = 5;

    #[test]
    fn session_selects_exactly_one_backend() {
        assert_eq!(backend(Some("x11"), None, Some(":0")), Backend::X11);
        assert_eq!(
            backend(Some("x11"), Some("wayland-0"), Some(":0")),
            Backend::X11
        );
        assert_eq!(
            backend(Some("wayland"), Some("wayland-0"), Some(":0")),
            Backend::Portal
        );
        assert_eq!(backend(Some("wayland"), None, None), Backend::Portal);
        assert_eq!(
            backend(None, Some("wayland-0"), Some(":0")),
            Backend::Portal
        );
        assert_eq!(backend(None, None, Some(":0")), Backend::X11);
        assert_eq!(backend(None, None, None), Backend::Unsupported);
        assert_eq!(
            backend(Some("tty"), Some(""), Some("")),
            Backend::Unsupported
        );
    }

    fn state() -> KeyState {
        let mut state = KeyState::default();
        state.set_watch_vk(0xA3);
        state
    }

    fn event(state: &mut KeyState, key: u32, pressed: bool) -> Option<HotkeyEvent> {
        state.handle(key, pressed, PHYSICAL, &[XTEST])
    }

    #[test]
    fn down_and_up_are_edges() {
        let mut state = state();
        assert_eq!(event(&mut state, OTHER, true), None);
        assert_eq!(event(&mut state, CTRL, false), None);
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        assert_eq!(event(&mut state, CTRL, false), Some(HotkeyEvent::Up));
        assert_eq!(event(&mut state, CTRL, false), None);
    }

    #[test]
    fn autorepeat_is_ignored() {
        let mut state = state();
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        for _ in 0..3 {
            assert_eq!(event(&mut state, CTRL, true), None);
        }
        assert_eq!(event(&mut state, CTRL, false), Some(HotkeyEvent::Up));
    }

    #[test]
    fn chord_is_sent_once_per_hold() {
        let mut state = state();
        for _ in 0..2 {
            assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
            assert_eq!(event(&mut state, OTHER, true), Some(HotkeyEvent::Chord));
            assert_eq!(event(&mut state, CTRL, true), None);
            assert_eq!(event(&mut state, OTHER, false), None);
            assert_eq!(event(&mut state, OTHER, true), None);
            assert_eq!(event(&mut state, ALT, true), None);
            assert_eq!(event(&mut state, CTRL, false), Some(HotkeyEvent::Up));
        }
    }

    #[test]
    fn escape_only_cancels_active_dictation() {
        let mut state = state();
        assert_eq!(event(&mut state, ESCAPE_KEYCODE, true), None);
        state.active = true;
        assert_eq!(
            event(&mut state, ESCAPE_KEYCODE, true),
            Some(HotkeyEvent::Escape)
        );
        assert_eq!(event(&mut state, ESCAPE_KEYCODE, false), None);
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        assert_eq!(
            event(&mut state, ESCAPE_KEYCODE, true),
            Some(HotkeyEvent::Escape)
        );
        assert_eq!(event(&mut state, OTHER, true), Some(HotkeyEvent::Chord));
        state.active = false;
        assert_eq!(event(&mut state, ESCAPE_KEYCODE, true), None);
    }

    #[test]
    fn xtest_sources_cannot_change_state_or_cancel() {
        let mut state = state();
        state.active = true;
        for key in [CTRL, ESCAPE_KEYCODE] {
            assert_eq!(state.handle(key, true, XTEST, &[XTEST]), None);
        }
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        for (key, pressed) in [(CTRL, false), (OTHER, true), (ESCAPE_KEYCODE, true)] {
            assert_eq!(state.handle(key, pressed, XTEST, &[XTEST]), None);
        }
        assert_eq!(event(&mut state, OTHER, true), Some(HotkeyEvent::Chord));
        assert_eq!(event(&mut state, CTRL, false), Some(HotkeyEvent::Up));
    }

    #[test]
    fn changing_the_key_resets_held_and_chord_state() {
        let mut state = state();
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        assert_eq!(event(&mut state, OTHER, true), Some(HotkeyEvent::Chord));
        state.set_watch_vk(0xA3);
        assert_eq!(event(&mut state, CTRL, true), None);
        state.set_watch_vk(0xA5);
        assert_eq!(event(&mut state, CTRL, false), None);
        assert_eq!(event(&mut state, OTHER, true), None);
        assert_eq!(event(&mut state, ALT, true), Some(HotkeyEvent::Down));
        assert_eq!(event(&mut state, OTHER, true), Some(HotkeyEvent::Chord));
        assert_eq!(event(&mut state, ALT, false), Some(HotkeyEvent::Up));
    }

    #[test]
    fn unknown_vk_disables_watching() {
        let mut state = state();
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
        state.set_watch_vk(0x41);
        assert_eq!(event(&mut state, CTRL, false), None);
        assert_eq!(event(&mut state, CTRL, true), None);
        assert_eq!(event(&mut state, OTHER, true), None);
        state.set_watch_vk(0xA3);
        assert_eq!(event(&mut state, CTRL, true), Some(HotkeyEvent::Down));
    }

    #[test]
    fn all_supported_vks_map_to_x_keycodes() {
        let expected = [
            (0xA3, 105),
            (0xA5, 108),
            (0xA1, 62),
            (0x91, 78),
            (0x13, 127),
            (0x7C, 191),
            (0x7D, 192),
            (0x7E, 193),
            (0x7F, 194),
        ];
        assert_eq!(expected.len(), crate::core::hotkeys::KEYS.len());
        for (key, (vk, code)) in crate::core::hotkeys::KEYS.iter().zip(expected) {
            assert_eq!(key.to_vk(), vk);
            assert_eq!(keycode(vk), Some(code));
        }
        assert_eq!(keycode(0), None);
        assert_eq!(keycode(0x41), None);
    }
}
