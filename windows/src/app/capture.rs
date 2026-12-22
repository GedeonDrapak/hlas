//! Sound sources of a meeting. Each one delivers mono blocks with the time
//! they arrived; `meeting` puts them on one timeline and on disk.

use crate::core::recording::Track;
use anyhow::{anyhow, Result};
use cpal::traits::{DeviceTrait, StreamTrait};
use cpal::{FromSample, Sample, SizedSample, SupportedStreamConfig};
use crossbeam_channel::Sender;
use std::any::Any;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub struct Block {
    pub track: Track,
    pub mono: Vec<f32>,
    pub rate: usize,
    pub at: Instant,
}

/// Message to the recording thread.
pub enum Message {
    Block(Block),
    Pause,
    Stop,
    Quit,
}

/// An open device. Dropping it releases the device.
pub struct Source {
    pub name: String,
    pub broken: Arc<AtomicBool>,
    _keep: Box<dyn Any>,
}

impl Source {
    pub fn new(name: String, broken: Arc<AtomicBool>, keep: Box<dyn Any>) -> Source {
        Source {
            name,
            broken,
            _keep: keep,
        }
    }

    pub fn lost(&self) -> bool {
        self.broken.load(Ordering::SeqCst)
    }
}

/// Records `device`. On Windows an output device records what it plays.
pub fn open(
    device: &cpal::Device,
    supported: SupportedStreamConfig,
    track: Track,
    tx: Sender<Message>,
) -> Result<Source> {
    let name = device.name().unwrap_or_default();
    let broken = Arc::new(AtomicBool::new(false));
    let args = (device, &supported, track, tx, broken.clone());
    let stream = match supported.sample_format() {
        cpal::SampleFormat::F32 => build::<f32>(args),
        cpal::SampleFormat::I16 => build::<i16>(args),
        cpal::SampleFormat::U16 => build::<u16>(args),
        cpal::SampleFormat::I32 => build::<i32>(args),
        cpal::SampleFormat::U8 => build::<u8>(args),
        cpal::SampleFormat::I8 => build::<i8>(args),
        cpal::SampleFormat::F64 => build::<f64>(args),
        other => return Err(anyhow!("unsupported sample format {other:?}")),
    }?;
    stream.play()?;
    log::info!(
        "meeting {track:?} open: {} Hz, {} ch",
        supported.sample_rate().0,
        supported.channels()
    );
    Ok(Source::new(name, broken, Box::new(stream)))
}

type Args<'a> = (
    &'a cpal::Device,
    &'a SupportedStreamConfig,
    Track,
    Sender<Message>,
    Arc<AtomicBool>,
);

fn build<T>((device, supported, track, tx, broken): Args) -> Result<cpal::Stream>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let channels = usize::from(supported.channels()).max(1);
    let rate = supported.sample_rate().0 as usize;
    Ok(device.build_input_stream(
        &supported.config(),
        move |data: &[T], _: &cpal::InputCallbackInfo| {
            let mono = data
                .chunks_exact(channels)
                .map(|f| f.iter().map(|s| f32::from_sample(*s)).sum::<f32>() / channels as f32)
                .collect();
            let _ = tx.send(Message::Block(Block {
                track,
                mono,
                rate,
                at: Instant::now(),
            }));
        },
        move |e| {
            log::error!("meeting {track:?} stream error: {e}");
            broken.store(true, Ordering::SeqCst);
        },
        None,
    )?)
}

/// Stands in for the microphone in tests (`HLAS_FAKE_AUDIO`): plays the file
/// at normal speed, then stops the meeting.
pub fn open_file(path: PathBuf, tx: Sender<Message>) -> Result<Source> {
    let pcm = crate::core::decode::decode_file(&path, &AtomicBool::new(false))?;
    std::thread::spawn(move || {
        let began = Instant::now();
        for (i, part) in pcm.chunks(1600).enumerate() {
            let due = began + Duration::from_millis(100 * (i as u64 + 1));
            std::thread::sleep(due.saturating_duration_since(Instant::now()));
            let block = Block {
                track: Track::Microphone,
                mono: part.to_vec(),
                rate: crate::core::audio::SAMPLE_RATE,
                at: due,
            };
            if tx.send(Message::Block(block)).is_err() {
                return;
            }
        }
        let _ = tx.send(Message::Stop);
    });
    Ok(Source::new(
        "Test audio file".into(),
        Arc::default(),
        Box::new(()),
    ))
}
