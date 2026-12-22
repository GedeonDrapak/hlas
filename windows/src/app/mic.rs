//! Microphone capture via cpal (WASAPI).
//!
//! Release the microphone as soon as recording ends.
//!
//! `HLAS_FAKE_AUDIO=<file>` replaces the microphone with an audio file, so the
//! whole pipeline can be tested on machines without one (CI).

use crate::core::audio::{self, MAX_SAMPLES};
use crate::core::errors::LocalError;
use anyhow::{anyhow, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, Sample, SizedSample, Stream, StreamConfig};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

struct Shared {
    capturing: AtomicBool,
    buffer: Mutex<Vec<f32>>,
    frames: AtomicUsize,
    has_signal: AtomicBool,
    limit_frames: AtomicUsize,
    level: AtomicU32,
    broken: AtomicBool,
}

struct Active {
    _stream: Stream,
    device_name: String,
    follows_default: bool,
    channels: usize,
    rate: usize,
}

pub struct Mic {
    shared: Arc<Shared>,
    active: Option<Active>,
    fake: Option<PathBuf>,
    fake_started: Option<Instant>,
}

impl Default for Mic {
    fn default() -> Self {
        Self::new()
    }
}

impl Mic {
    pub fn new() -> Mic {
        Mic {
            shared: Arc::new(Shared {
                capturing: AtomicBool::new(false),
                buffer: Mutex::new(Vec::new()),
                frames: AtomicUsize::new(0),
                has_signal: AtomicBool::new(false),
                limit_frames: AtomicUsize::new(usize::MAX),
                level: AtomicU32::new(0),
                broken: AtomicBool::new(false),
            }),
            active: None,
            fake: std::env::var_os("HLAS_FAKE_AUDIO").map(PathBuf::from),
            fake_started: None,
        }
    }

    /// Starts collecting samples. `device` is a device name, or empty for the
    /// Windows default microphone. Returns the device name in use.
    pub fn begin(&mut self, device: &str) -> Result<String> {
        if self.fake.is_some() {
            self.fake_started = Some(Instant::now());
            return Ok("Test audio file".into());
        }
        self.ensure_stream(device)?;
        let active = self.active.as_ref().expect("stream ready");
        {
            let mut buf = self.shared.buffer.lock().unwrap();
            buf.clear();
            buf.reserve(active.rate * active.channels * 15);
        }
        self.shared.has_signal.store(false, Ordering::Relaxed);
        self.shared.frames.store(0, Ordering::SeqCst);
        self.shared
            .limit_frames
            .store(active.rate * 600, Ordering::SeqCst);
        self.shared.capturing.store(true, Ordering::SeqCst);
        Ok(active.device_name.clone())
    }

    /// Stops collecting and returns the recording as 16 kHz mono.
    pub fn end(&mut self) -> Result<Vec<f32>> {
        if let Some(path) = &self.fake {
            self.fake_started = None;
            let samples = crate::core::decode::decode_file(path, &AtomicBool::new(false))?;
            return Ok(samples);
        }
        self.shared.capturing.store(false, Ordering::SeqCst);
        self.shared.level.store(0, Ordering::Relaxed);
        let (channels, rate) = match &self.active {
            Some(a) => (a.channels, a.rate),
            None => return Ok(Vec::new()),
        };
        self.active = None;
        let interleaved = std::mem::take(&mut *self.shared.buffer.lock().unwrap());
        let mut samples = audio::to_whisper(&interleaved, channels, rate)?;
        samples.truncate(MAX_SAMPLES);
        Ok(samples)
    }

    /// Drops the current recording.
    pub fn cancel(&mut self) {
        self.fake_started = None;
        self.shared.capturing.store(false, Ordering::SeqCst);
        self.shared.level.store(0, Ordering::Relaxed);
        self.active = None;
        *self.shared.buffer.lock().unwrap() = Vec::new();
    }

    /// Move a complete phrase off the real-time thread. The total frame counter
    /// stays monotonic so a continuous dictation is still bounded to ten minutes.
    pub fn take_phrase(&self) -> Option<(Vec<f32>, usize, usize)> {
        let active = self.active.as_ref()?;
        // Avoid rescanning minutes of silence every 50 ms.
        if !self.shared.has_signal.load(Ordering::Relaxed) {
            return None;
        }
        let mut buf = self.shared.buffer.try_lock().ok()?;
        let second = active.channels * active.rate;
        if !audio::phrase_ready(&buf, second) {
            return None;
        }
        self.shared.has_signal.store(false, Ordering::Relaxed);
        Some((std::mem::take(&mut *buf), active.channels, active.rate))
    }

    /// Current input level for the overlay meter, 0.0 to 1.0.
    pub fn level(&self) -> f32 {
        if let Some(started) = self.fake_started {
            // Gentle synthetic movement so the overlay is testable.
            return 0.3 + 0.2 * (started.elapsed().as_secs_f32() * 6.0).sin().abs();
        }
        f32::from_bits(self.shared.level.load(Ordering::Relaxed))
    }

    /// The input device failed during this recording (unplugged, sleep).
    pub fn input_lost(&self) -> bool {
        self.shared.broken.load(Ordering::SeqCst)
    }

    /// True on device loss or once the 10-minute limit is reached; the coordinator then stops.
    pub fn at_limit(&self) -> bool {
        let limit = self.shared.limit_frames.load(Ordering::SeqCst);
        self.shared.capturing.load(Ordering::SeqCst)
            && (self.shared.frames.load(Ordering::SeqCst) >= limit
                || self.shared.broken.load(Ordering::SeqCst))
    }

    fn ensure_stream(&mut self, wanted: &str) -> Result<()> {
        let host = cpal::default_host();
        if let Some(active) = &self.active {
            let broken = self.shared.broken.load(Ordering::SeqCst);
            let same_choice = if wanted.is_empty() {
                active.follows_default
                    && host
                        .default_input_device()
                        .and_then(|d| d.name().ok())
                        .is_some_and(|n| n == active.device_name)
            } else {
                !active.follows_default && active.device_name == wanted
            };
            if !broken && same_choice {
                return Ok(());
            }
            log::info!("rebuilding microphone stream (broken={broken})");
            self.active = None;
        }
        self.shared.broken.store(false, Ordering::SeqCst);

        let (device, follows_default) = pick_device(&host, wanted)?;
        let name = device.name().unwrap_or_else(|_| "Microphone".into());
        let supported = device.default_input_config().map_err(|e| {
            log::error!("input config failed: {e}");
            blocked_or(LocalError::NoMicrophone)
        })?;
        let channels = supported.channels() as usize;
        let rate = supported.sample_rate().0 as usize;
        let config: StreamConfig = supported.config();
        let shared = self.shared.clone();

        let stream = match supported.sample_format() {
            cpal::SampleFormat::F32 => build::<f32>(&device, &config, shared, channels),
            cpal::SampleFormat::I16 => build::<i16>(&device, &config, shared, channels),
            cpal::SampleFormat::U16 => build::<u16>(&device, &config, shared, channels),
            cpal::SampleFormat::I32 => build::<i32>(&device, &config, shared, channels),
            cpal::SampleFormat::U8 => build::<u8>(&device, &config, shared, channels),
            cpal::SampleFormat::I8 => build::<i8>(&device, &config, shared, channels),
            cpal::SampleFormat::F64 => build::<f64>(&device, &config, shared, channels),
            other => return Err(anyhow!("unsupported sample format {other:?}")),
        }
        .map_err(|e| {
            log::error!("input stream failed: {e}");
            blocked_or(LocalError::NoMicrophone)
        })?;
        stream.play().map_err(|e| {
            log::error!("input stream start failed: {e}");
            blocked_or(LocalError::NoMicrophone)
        })?;
        log::info!("microphone open: {rate} Hz, {channels} ch, default={follows_default}");
        self.active = Some(Active {
            _stream: stream,
            device_name: name,
            follows_default,
            channels,
            rate,
        });
        Ok(())
    }
}

/// A failure caused by the privacy switch gets the actionable message.
fn blocked_or(fallback: LocalError) -> anyhow::Error {
    if crate::platform::mic_allowed() {
        fallback.into()
    } else {
        LocalError::MicrophoneBlocked.into()
    }
}

fn pick_device(host: &cpal::Host, wanted: &str) -> Result<(cpal::Device, bool)> {
    if !wanted.is_empty() {
        if let Ok(devices) = host.input_devices() {
            for d in devices {
                if d.name().is_ok_and(|n| n == wanted) {
                    return Ok((d, false));
                }
            }
        }
        log::warn!(
            "chosen microphone not found; using the {} default",
            crate::platform::NAME
        );
    }
    host.default_input_device()
        .map(|d| (d, true))
        .ok_or_else(|| blocked_or(LocalError::NoMicrophone))
}

/// The microphone of a meeting: the one chosen in Settings, like dictation.
pub fn open_for_meeting(
    wanted: &str,
    tx: crossbeam_channel::Sender<super::capture::Message>,
) -> Result<super::capture::Source> {
    let (device, _) = pick_device(&cpal::default_host(), wanted)?;
    device
        .default_input_config()
        .map_err(anyhow::Error::from)
        .and_then(|config| {
            super::capture::open(
                &device,
                config,
                crate::core::recording::Track::Microphone,
                tx,
            )
        })
        .map_err(|e| {
            log::error!("meeting microphone failed: {e:#}");
            blocked_or(LocalError::NoMicrophone)
        })
}

/// The device `open_for_meeting` would open now. None on Linux: there the
/// sound server moves the default stream, and listing ALSA devices opens each
/// of them, which would disturb a running recording.
pub fn current_name(wanted: &str) -> Option<String> {
    if cfg!(target_os = "linux") {
        return None;
    }
    let host = cpal::default_host();
    if !wanted.is_empty() && device_names().iter().any(|n| n == wanted) {
        return Some(wanted.to_string());
    }
    host.default_input_device()?.name().ok()
}

/// Names of all input devices, for Settings and onboarding.
pub fn device_names() -> Vec<String> {
    cpal::default_host()
        .input_devices()
        .map(|it| it.filter_map(|d| d.name().ok()).collect())
        .unwrap_or_default()
}

fn build<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    shared: Arc<Shared>,
    channels: usize,
) -> Result<Stream>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let err_shared = shared.clone();
    let stream = device.build_input_stream(
        config,
        move |data: &[T], _: &cpal::InputCallbackInfo| {
            if !shared.capturing.load(Ordering::Relaxed) {
                return;
            }
            let limit = shared.limit_frames.load(Ordering::Relaxed);
            let frames = shared.frames.load(Ordering::Relaxed);
            if frames >= limit {
                return;
            }
            let mut level = 0.0;
            if let Ok(mut buf) = shared.buffer.lock() {
                let start = buf.len();
                buf.extend(data.iter().map(|&s| f32::from_sample(s)));
                level = audio::level(&buf[start..]);
                if level > 0.02 {
                    shared.has_signal.store(true, Ordering::Relaxed);
                }
            }
            shared
                .frames
                .fetch_add(data.len() / channels.max(1), Ordering::Relaxed);
            shared.level.store(level.to_bits(), Ordering::Relaxed);
        },
        move |e| {
            log::error!("audio stream error: {e}");
            err_shared.broken.store(true, Ordering::SeqCst);
        },
        None,
    )?;
    Ok(stream)
}
