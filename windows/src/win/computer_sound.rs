//! What the computer plays, through WASAPI loopback on the default output.

use crate::app::capture::{self, Message, Source};
use crate::core::recording::Track;
use anyhow::{Context, Result};
use cpal::traits::{DeviceTrait, HostTrait};
use crossbeam_channel::Sender;

pub fn open(tx: Sender<Message>) -> Result<Source> {
    let device = cpal::default_host()
        .default_output_device()
        .context("no output device")?;
    // cpal records an output device in loopback mode.
    let config = device.default_output_config()?;
    capture::open(&device, config, Track::Computer, tx)
}

pub fn current_name() -> Option<String> {
    cpal::default_host().default_output_device()?.name().ok()
}
