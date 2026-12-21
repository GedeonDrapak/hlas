//! Audio file import: decodes wav, mp3, m4a/aac, flac and ogg to Whisper's
//! 16 kHz mono. File imports are streamed. Only the microphone fixture helper has a cap.

use super::audio::{self, MAX_SAMPLES};
use super::errors::LocalError;
use anyhow::Result;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::{MediaSource, MediaSourceStream, ReadOnlySource};
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

pub fn decode_file(path: &Path, cancel: &AtomicBool) -> Result<Vec<f32>> {
    let mut samples = Vec::new();
    stream_file(path, cancel, Strictness::Complete, |block| {
        if samples.len() + block.len() > MAX_SAMPLES {
            return Err(LocalError::TooLong.into());
        }
        samples.extend(block);
        Ok(())
    })?;
    Ok(samples)
}

/// Backpressure is intentional. Finish each request before decoding the next.
/// Look for the quietest 200 ms in the final 8 s, leaving room for a short tail.
fn boundary(pcm: &[f32]) -> usize {
    let end = 120 * audio::SAMPLE_RATE;
    let start = end - 8 * audio::SAMPLE_RATE;
    let quiet = pcm[start..end]
        .chunks(3200)
        .enumerate()
        .min_by_key(|(_, frame)| frame.iter().filter(|v| v.abs() > 0.01).count())
        .map_or(0, |(i, _)| i);
    start + quiet * 3200 + 1600
}

/// A watched folder must never publish a transcript of a half-transferred
/// file. A file the user opens is decoded like a media player does: a corrupt
/// packet is skipped and a cut-off file still yields the audio it contains.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Strictness {
    Lenient,
    Complete,
}

/// Length from the file header, without decoding. Good enough for an estimate.
pub fn duration(path: &Path) -> Option<f64> {
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let file = std::fs::File::open(path).ok()?;
    let format = symphonia::default::get_probe()
        .format(
            &hint,
            MediaSourceStream::new(Box::new(file), Default::default()),
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .ok()?
        .format;
    let params = &format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)?
        .codec_params;
    let seconds = params.n_frames? as f64 / f64::from(params.sample_rate?);
    (seconds.is_finite() && seconds > 0.0).then_some(seconds)
}

pub fn stream_file(
    path: &Path,
    cancel: &AtomicBool,
    strictness: Strictness,
    mut consume: impl FnMut(Vec<f32>) -> Result<()>,
) -> Result<()> {
    let file = std::fs::File::open(path)?;
    let ext = path
        .extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_ascii_lowercase();
    let size = file.metadata()?.len();
    // With a seekable MP3 input Symphonia may estimate duration from bitrate.
    // Avoid rejecting valid VBR files. Xing and VBRI still supply exact lengths.
    let source: Box<dyn MediaSource> = if ext == "mp3" {
        Box::new(ReadOnlySource::new(file))
    } else {
        Box::new(file)
    };
    let stream = MediaSourceStream::new(source, Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            stream,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|_| LocalError::UnsupportedAudio)?;
    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
        .ok_or(LocalError::UnsupportedAudio)?;
    let track_id = track.id;
    let expected = track.codec_params.n_frames;
    let mut decoded_frames = 0u64;
    let mut packet_bytes = 0u64;
    let mut rate = 0;
    let mut pcm = Vec::new();
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|_| LocalError::UnsupportedAudio)?;

    let mut mono: Vec<f32> = Vec::new();
    let mut scratch: Option<SampleBuffer<f32>> = None;
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(LocalError::Cancelled.into());
        }
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(_) => return Err(LocalError::UnsupportedAudio.into()),
        };
        if packet.track_id() != track_id {
            continue;
        }
        packet_bytes += packet.buf().len() as u64;
        match decoder.decode(&packet) {
            Ok(decoded) => {
                let spec = *decoded.spec();
                if !(8000..=384000).contains(&spec.rate)
                    || (rate != 0 && rate != spec.rate as usize)
                {
                    return Err(LocalError::UnsupportedAudio.into());
                }
                rate = spec.rate as usize;
                let channels = spec.channels.count();
                if channels == 0 {
                    return Err(LocalError::UnsupportedAudio.into());
                }
                let needed = decoded
                    .capacity()
                    .checked_mul(channels)
                    .ok_or(LocalError::UnsupportedAudio)?;
                if scratch.as_ref().is_none_or(|buf| buf.capacity() < needed) {
                    scratch = Some(SampleBuffer::<f32>::new(decoded.capacity() as u64, spec));
                }
                let buf = scratch.as_mut().unwrap();
                buf.copy_interleaved_ref(decoded);
                decoded_frames += (buf.samples().len() / spec.channels.count()) as u64;
                if channels == 1 {
                    mono.extend_from_slice(buf.samples());
                } else {
                    mono.extend(
                        buf.samples()
                            .chunks_exact(channels)
                            .map(|frame| frame.iter().sum::<f32>() / channels as f32),
                    );
                }
                // Whole seconds avoid cumulative sample rounding across packets.
                while mono.len() >= rate * 4 {
                    pcm.extend(audio::resample(
                        &mono[..rate * 4],
                        rate,
                        audio::SAMPLE_RATE,
                    )?);
                    mono.drain(..rate * 4);
                    if pcm.len() >= 120 * audio::SAMPLE_RATE {
                        let rest = pcm.split_off(boundary(&pcm));
                        consume(std::mem::replace(&mut pcm, rest))?;
                    }
                }
            }
            Err(SymError::DecodeError(_)) if strictness == Strictness::Lenient => continue,
            // A skipped packet must never look like a finished folder transcript.
            Err(_) => return Err(LocalError::UnsupportedAudio.into()),
        }
    }
    if rate == 0 {
        return Err(LocalError::UnsupportedAudio.into());
    }
    if strictness == Strictness::Complete
        && matches!(ext.as_str(), "wav" | "flac" | "mp3")
        && expected.is_some_and(|frames| decoded_frames < frames)
    {
        return Err(LocalError::IncompleteAudio.into());
    }
    if strictness == Strictness::Complete && ext == "mp3" && expected.is_none() {
        check_mp3_tail(path, size, packet_bytes)?;
    }
    pcm.extend(audio::resample(&mono, rate, audio::SAMPLE_RATE)?);
    if cancel.load(Ordering::Relaxed) {
        return Err(LocalError::Cancelled.into());
    }
    if !pcm.is_empty() {
        consume(pcm)?;
    }
    Ok(())
}

/// Untagged MP3 streams have no declared duration. A partially received
/// last frame is not counted by the demuxer. Permit an ID3v2 prefix, ID3v1
/// suffix and zero padding, but do not publish on an incomplete MPEG frame.
fn check_mp3_tail(path: &Path, size: u64, packet_bytes: u64) -> Result<()> {
    use std::io::{Read, Seek, SeekFrom};
    let mut file = std::fs::File::open(path)?;
    let mut header = [0u8; 10];
    file.read_exact(&mut header)?;
    let start = if &header[..3] == b"ID3" {
        10 + header[6..]
            .iter()
            .fold(0u64, |n, b| (n << 7) + u64::from(b & 0x7f))
    } else {
        0
    };
    let end = start + packet_bytes;
    if end > size {
        return Err(LocalError::IncompleteAudio.into());
    }
    file.seek(SeekFrom::Start(end))?;
    let mut tail = [0u8; 4096];
    loop {
        let pos = file.stream_position()?;
        let n = file.read(&mut tail)?;
        if n == 0 {
            return Ok(());
        }
        if let Some(i) = tail[..n].iter().position(|&b| b != 0) {
            if size - pos - i as u64 == 128 && tail[i..n].starts_with(b"TAG") {
                return Ok(());
            }
            return Err(LocalError::IncompleteAudio.into());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Writes a 16-bit stereo WAV at `rate` with a tone in both channels.
    fn stereo_wav(path: &Path, rate: u32, seconds: f32) {
        let frames = (rate as f32 * seconds) as usize;
        let mut data = Vec::with_capacity(frames * 4);
        for i in 0..frames {
            let v = (0.4
                * (2.0 * std::f32::consts::PI * 300.0 * i as f32 / rate as f32).sin()
                * 32767.0) as i16;
            data.extend_from_slice(&v.to_le_bytes());
            data.extend_from_slice(&v.to_le_bytes());
        }
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&rate.to_le_bytes());
        wav.extend_from_slice(&(rate * 4).to_le_bytes());
        wav.extend_from_slice(&4u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
        wav.extend_from_slice(&data);
        std::fs::write(path, wav).unwrap();
    }

    #[test]
    fn complete_and_truncated_recordings() {
        let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let dir = std::env::temp_dir().join(format!("hlas-cut-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let cancel = AtomicBool::new(false);
        for name in ["tone.wav", "tone.flac", "tone.mp3", "plain.mp3"] {
            let path = dir.join(name);
            if name == "tone.wav" {
                stereo_wav(&path, 16000, 1.6);
            } else {
                std::fs::copy(fixtures.join(name), &path).unwrap();
            }
            let bytes = std::fs::read(&path).unwrap();
            let samples =
                decode_file(&path, &cancel).unwrap_or_else(|e| panic!("valid {name}: {e}"));
            assert!(samples.len() >= 24_000);
            for len in [bytes.len() - 13, bytes.len() * 3 / 4] {
                std::fs::write(&path, &bytes[..len]).unwrap();
                assert!(
                    decode_file(&path, &cancel).is_err(),
                    "accepted {name} cut at {len}"
                );
            }
            // Opening the same cut file by hand still yields its audio.
            std::fs::write(&path, &bytes[..bytes.len() * 3 / 4]).unwrap();
            let mut lenient = 0;
            stream_file(&path, &cancel, Strictness::Lenient, |pcm| {
                lenient += pcm.len();
                Ok(())
            })
            .unwrap_or_else(|e| panic!("lenient {name}: {e}"));
            assert!(lenient > 0, "lenient {name} decoded nothing");
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn length_from_the_header() {
        let path = std::env::temp_dir().join(format!("header-{}.wav", std::process::id()));
        stereo_wav(&path, 8000, 61.5);
        assert!((duration(&path).unwrap() - 61.5).abs() < 0.1);
        std::fs::write(&path, b"no audio here").unwrap();
        assert!(duration(&path).is_none());
        std::fs::remove_file(path).unwrap();
        // HLAS_LENGTH_FILES="a.m4a:b.mp3", each 61 s long.
        for file in std::env::var("HLAS_LENGTH_FILES")
            .iter()
            .flat_map(|v| v.split(':'))
        {
            println!("{file}: {:?}", duration(Path::new(file)));
        }
    }

    #[test]
    fn streams_over_ten_minutes_without_losing_the_tail() {
        let path = std::env::temp_dir().join(format!("long-{}.wav", std::process::id()));
        stereo_wav(&path, 8000, 615.5);
        let cancel = AtomicBool::new(false);
        let mut count = 0;
        stream_file(&path, &cancel, Strictness::Complete, |pcm| {
            assert!(pcm.len() <= 120 * 16_000);
            count += pcm.len();
            Ok(())
        })
        .unwrap();
        assert_eq!(count, 615 * 16_000 + 8000);
        let mut calls = 0;
        assert!(stream_file(&path, &cancel, Strictness::Complete, |_| {
            calls += 1;
            cancel.store(true, Ordering::SeqCst);
            Ok(())
        })
        .is_err());
        assert_eq!(calls, 1);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn android_recording_if_provided() {
        let Some(path) = std::env::var_os("HLAS_ANDROID_FILE") else {
            return;
        };
        let mut frames = 0;
        stream_file(
            Path::new(&path),
            &AtomicBool::new(false),
            Strictness::Complete,
            |pcm| {
                assert!(pcm.len() <= 120 * 16_000);
                frames += pcm.len();
                Ok(())
            },
        )
        .unwrap();
        println!("Android recording {:.3} s", frames as f64 / 16000.0);
        assert!(frames > 600 * 16_000);
    }

    #[test]
    fn decodes_stereo_44k_wav_to_16k_mono() {
        let dir = std::env::temp_dir().join(format!("hlas-decode-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("tone.wav");
        stereo_wav(&path, 44_100, 2.0);
        let samples = decode_file(&path, &AtomicBool::new(false)).unwrap();
        assert_eq!(samples.len(), 32_000);
        let peak = samples[30_000..].iter().fold(0f32, |m, v| m.max(v.abs()));
        assert!(peak > 0.3, "tail present, peak {peak}");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn rejects_garbage_and_honours_cancel() {
        let dir = std::env::temp_dir().join(format!("hlas-decode-bad-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let bad = dir.join("bad.mp3");
        std::fs::write(&bad, b"definitely not audio").unwrap();
        assert!(decode_file(&bad, &AtomicBool::new(false)).is_err());
        let good = dir.join("tone.wav");
        stereo_wav(&good, 16_000, 1.0);
        let err = decode_file(&good, &AtomicBool::new(true)).unwrap_err();
        assert_eq!(
            err.downcast_ref::<LocalError>(),
            Some(&LocalError::Cancelled)
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn decodes_the_czech_fixture() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/czech-48k.wav");
        let samples = decode_file(&path, &AtomicBool::new(false)).unwrap();
        let seconds = samples.len() as f32 / 16_000.0;
        assert!((seconds - 6.13).abs() < 0.05, "{seconds} s");
        // Speech is present near the end, not only at the start.
        let tail = &samples[samples.len() - 32_000..];
        assert!(tail.iter().any(|s| s.abs() > 0.05));
    }
}
