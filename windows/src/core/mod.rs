//! Platform-independent core of Hlas for Windows.
//!
//! Nothing in here touches Win32, audio devices or the network, so every
//! module is unit-tested on any OS with `cargo test`. The Windows layer in
//! `crate::win` wires these pieces to the real hardware.

pub mod audio;
pub mod cloud;
pub mod config;
pub mod decode;
pub mod errors;
pub mod flac;
pub mod gemini;
pub mod history;
pub mod hotkeys;
pub mod inbox;
pub mod keys;
pub mod languages;
pub mod meeting;
pub mod model;
pub mod press;
pub mod recording;
pub mod scribe;
pub mod shared;
pub mod text;
pub mod version;
pub mod wav;
