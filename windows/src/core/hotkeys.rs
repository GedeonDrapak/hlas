//! Push-to-talk keys offered in Settings. All of them are harmless when they
//! also reach the focused app, so Hlas never has to swallow them.
//!
//! `Key` is the platform-neutral name of a key. config.json keeps storing the
//! Windows virtual-key code (`hotkey_vk`), so existing installs read the same
//! file; other platforms map it through `Key` to their own codes.

/// A supported push-to-talk key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    RightCtrl,
    RightAlt,
    RightShift,
    ScrollLock,
    Pause,
    F13,
    F14,
    F15,
    F16,
}

impl Key {
    pub const DEFAULT: Key = Key::RightCtrl;

    /// Display name in Settings, the tray and onboarding.
    pub const fn name(self) -> &'static str {
        match self {
            Key::RightCtrl => "Right Ctrl",
            Key::RightAlt => "Right Alt (AltGr)",
            Key::RightShift => "Right Shift",
            Key::ScrollLock => "Scroll Lock",
            Key::Pause => "Pause / Break",
            Key::F13 => "F13",
            Key::F14 => "F14",
            Key::F15 => "F15",
            Key::F16 => "F16",
        }
    }

    /// Windows virtual-key code, also the value stored as `hotkey_vk`.
    pub const fn to_vk(self) -> u32 {
        match self {
            Key::RightCtrl => 0xA3,
            Key::RightAlt => 0xA5,
            Key::RightShift => 0xA1,
            Key::ScrollLock => 0x91,
            Key::Pause => 0x13,
            Key::F13 => 0x7C,
            Key::F14 => 0x7D,
            Key::F15 => 0x7E,
            Key::F16 => 0x7F,
        }
    }

    pub fn from_vk(vk: u32) -> Option<Key> {
        KEYS.iter().copied().find(|k| k.to_vk() == vk)
    }

    /// Linux evdev code (`KEY_*` in linux/input-event-codes.h).
    #[cfg_attr(windows, allow(dead_code))] // for the Linux layer
    pub const fn to_evdev(self) -> u16 {
        match self {
            Key::RightCtrl => 97,  // KEY_RIGHTCTRL
            Key::RightAlt => 100,  // KEY_RIGHTALT
            Key::RightShift => 54, // KEY_RIGHTSHIFT
            Key::ScrollLock => 70, // KEY_SCROLLLOCK
            Key::Pause => 119,     // KEY_PAUSE
            Key::F13 => 183,       // KEY_F13
            Key::F14 => 184,       // KEY_F14
            Key::F15 => 185,       // KEY_F15
            Key::F16 => 186,       // KEY_F16
        }
    }

    #[cfg_attr(windows, allow(dead_code))] // for the Linux layer
    pub fn from_evdev(code: u16) -> Option<Key> {
        KEYS.iter().copied().find(|k| k.to_evdev() == code)
    }
}

/// Every supported key, in the order Settings lists them.
pub const KEYS: &[Key] = &[
    Key::RightCtrl,
    Key::RightAlt,
    Key::RightShift,
    Key::ScrollLock,
    Key::Pause,
    Key::F13,
    Key::F14,
    Key::F15,
    Key::F16,
];

pub const DEFAULT_VK: u32 = Key::DEFAULT.to_vk();

/// Display name for a stored `hotkey_vk`, also for codes Settings does not offer.
pub fn name(vk: u32) -> String {
    Key::from_vk(vk)
        .map(|k| k.name().to_string())
        .unwrap_or_else(|| format!("Key 0x{vk:02X}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_key_is_listed_first() {
        assert_eq!(KEYS[0], Key::DEFAULT);
        assert_eq!(KEYS[0].to_vk(), DEFAULT_VK);
        assert_eq!(DEFAULT_VK, 0xA3);
        assert_eq!(name(0xA3), "Right Ctrl");
        assert_eq!(name(0x41), "Key 0x41");
    }

    #[test]
    fn vk_codes_round_trip() {
        for &k in KEYS {
            assert_eq!(Key::from_vk(k.to_vk()), Some(k));
        }
        assert_eq!(Key::from_vk(0x41), None);
        assert_eq!(Key::from_vk(0), None);
    }

    #[test]
    fn vk_codes_and_names_are_unchanged() {
        // The pairs config.json and Settings used before `Key` existed.
        let before: &[(u32, &str)] = &[
            (0xA3, "Right Ctrl"),
            (0xA5, "Right Alt (AltGr)"),
            (0xA1, "Right Shift"),
            (0x91, "Scroll Lock"),
            (0x13, "Pause / Break"),
            (0x7C, "F13"),
            (0x7D, "F14"),
            (0x7E, "F15"),
            (0x7F, "F16"),
        ];
        let now: Vec<(u32, &str)> = KEYS.iter().map(|k| (k.to_vk(), k.name())).collect();
        assert_eq!(now, before);
    }

    #[test]
    fn evdev_codes_round_trip() {
        for &k in KEYS {
            assert_eq!(Key::from_evdev(k.to_evdev()), Some(k));
        }
        assert_eq!(Key::RightCtrl.to_evdev(), 97);
        assert_eq!(Key::RightAlt.to_evdev(), 100);
        assert_eq!(Key::F16.to_evdev(), 186);
        assert_eq!(Key::from_evdev(30), None); // KEY_A
    }

    #[test]
    fn stored_vk_maps_to_evdev() {
        assert_eq!(Key::from_vk(DEFAULT_VK).map(Key::to_evdev), Some(97));
        assert_eq!(Key::from_vk(0x13).map(Key::to_evdev), Some(119));
    }
}
