//! Turning raw device audio into what Whisper expects: 16 kHz mono f32 with a
//! short silent lead-in and a minimum length.

use anyhow::Result;
use rubato::{FftFixedIn, Resampler};

pub const SAMPLE_RATE: usize = 16_000;
/// Microphone recordings are bounded to 10 minutes, as on macOS.
pub const MAX_SAMPLES: usize = SAMPLE_RATE * 10 * 60;

/// Shorter than 0.3 s is an accidental tap or warm-up noise.
const MIN_SAMPLES: usize = 4_800;
/// 0.25 s of silence before speech stops Whisper clipping the first word
/// ("Ahoj" decoding as "Hoj").
const LEAD_IN: usize = 4_000;
/// whisper.cpp refuses input under one second; pad to 1.2 s.
const MIN_TOTAL: usize = 19_200;
/// Nothing louder than this means the microphone heard silence.
const PEAK_GATE: f32 = 0.01;
/// Silence kept after the last sound: enough for a trailing word to decay.
const TAIL_KEEP: usize = 9_600;

/// Prepares a 16 kHz mono recording for Whisper, or returns `None` when it is
/// too short or silent to be worth transcribing. Mirrors
/// `AudioPreparation.padded` in the macOS app.
pub fn padded(samples: &[f32]) -> Option<Vec<f32>> {
    if samples.len() <= MIN_SAMPLES {
        return None;
    }
    let last = samples.iter().rposition(|s| s.abs() > PEAK_GATE)?;
    // A long silent tail (hands-free mode, a pause before release) is where
    // Whisper invents "Titulky vytvořil..." and it costs cloud time.
    let end = samples.len().min(last + 1 + TAIL_KEEP);
    let mut out = Vec::with_capacity((end + LEAD_IN).max(MIN_TOTAL));
    out.resize(LEAD_IN, 0.0);
    out.extend_from_slice(&samples[..end]);
    if out.len() < MIN_TOTAL {
        out.resize(MIN_TOTAL, 0.0);
    }
    Some(out)
}

/// Imported audio may include minutes of room silence and isolated clicks.
/// Keep 600 ms on either side of speech and shorten only gaps over three
/// seconds. Keep enough pause for preferred-language re-detection.
pub fn file_input(mut samples: Vec<f32>) -> Option<Vec<f32>> {
    const FRAME: usize = SAMPLE_RATE / 50;
    let mut written = 0;
    let mut start = None;
    let mut end = 0;
    for offset in (0..samples.len()).step_by(FRAME) {
        let stop = (offset + FRAME).min(samples.len());
        let frame = &samples[offset..stop];
        if frame.iter().filter(|v| v.abs() > PEAK_GATE).take(8).count() < 8 {
            continue;
        }
        if let Some(from) = start {
            if offset - end >= 3 * SAMPLE_RATE {
                // Compact behind the read cursor. Future frames are untouched.
                samples.copy_within(from..end + TAIL_KEEP, written);
                written += end + TAIL_KEEP - from;
                start = None;
            }
        }
        start.get_or_insert(offset.saturating_sub(TAIL_KEEP));
        end = stop;
    }
    let from = start?;
    let stop = samples.len().min(end + TAIL_KEEP);
    samples.copy_within(from..stop, written);
    written += stop - from;
    samples.truncate(written);
    samples.reserve_exact(LEAD_IN);
    samples.resize((written + LEAD_IN).max(MIN_TOTAL), 0.0);
    samples.copy_within(0..written, LEAD_IN);
    samples[..LEAD_IN].fill(0.0);
    Some(samples)
}

/// An empty tail transcript is suspicious only after more than 0.3 s above
/// the existing silence gate. Count active samples so a click followed by a
/// long pause does not qualify as sustained speech.
pub fn has_sustained_signal(samples: &[f32]) -> bool {
    samples
        .iter()
        .filter(|s| s.abs() > PEAK_GATE)
        .take(MIN_SAMPLES + 1)
        .count()
        > MIN_SAMPLES
}

/// Require speech and a quiet boundary. A noisy room degrades to a single pass.
pub fn phrase_ready(input: &[f32], second: usize) -> bool {
    if second < 2 || input.len() < second * 4 {
        return false;
    }
    let cut = input.len() - second / 2;
    input[cut..].iter().all(|v| v.abs() <= PEAK_GATE)
        && input[..cut].iter().any(|v| v.abs() > PEAK_GATE)
}

/// Match the Swift client's language re-detection at a sustained pause.
pub fn speech_ranges(samples: &[f32]) -> Vec<std::ops::Range<usize>> {
    let (mut start, mut voice) = (0, 0);
    let mut ranges = Vec::new();
    if samples.len() >= 5 * SAMPLE_RATE {
        for (i, frame) in samples.chunks(320).enumerate() {
            if !frame.iter().any(|s| s.abs() > PEAK_GATE) {
                continue;
            }
            let offset = i * 320;
            if voice - start >= 40000 && offset - voice >= 10400 && samples.len() - offset >= 19200
            {
                let split = voice + (offset - voice) / 2;
                ranges.push(start..split);
                start = split;
            }
            voice = offset + frame.len();
        }
    }
    ranges.push(start..samples.len());
    ranges
}

/// Averages interleaved channels into one.
pub fn downmix(interleaved: &[f32], channels: usize) -> Vec<f32> {
    if channels <= 1 {
        return interleaved.to_vec();
    }
    interleaved
        .chunks_exact(channels)
        .map(|frame| frame.iter().sum::<f32>() / channels as f32)
        .collect()
}

/// Converts mono audio between sample rates.
///
/// Feeds the resampler in fixed chunks, flushes it with silence and drops its
/// output delay, so the result covers exactly the input - no leading silence,
/// no missing tail. (Hlas for Windows 0.1.0 fed the whole recording as one
/// chunk and lost the second half of every dictation on 48 kHz microphones.)
pub fn resample(input: &[f32], from: usize, to: usize) -> Result<Vec<f32>> {
    if input.is_empty() || from == to {
        return Ok(input.to_vec());
    }
    const CHUNK: usize = 1024;
    let mut resampler = FftFixedIn::<f32>::new(from, to, CHUNK, 2, 1)?;
    let delay = resampler.output_delay();
    let expected = (input.len() as u128 * to as u128 / from as u128) as usize;
    let mut out = Vec::with_capacity(expected + delay + CHUNK);

    let mut pos = 0;
    while input.len() - pos >= resampler.input_frames_next() {
        let n = resampler.input_frames_next();
        let block = resampler.process(&[&input[pos..pos + n]], None)?;
        out.extend_from_slice(&block[0]);
        pos += n;
    }
    if pos < input.len() {
        let block = resampler.process_partial(Some(&[&input[pos..]]), None)?;
        out.extend_from_slice(&block[0]);
    }
    while out.len() < delay + expected {
        let block = resampler.process_partial::<&[f32]>(None, None)?;
        if block[0].is_empty() {
            break;
        }
        out.extend_from_slice(&block[0]);
    }
    let start = delay.min(out.len());
    let mut result = out.split_off(start);
    result.truncate(expected);
    Ok(result)
}

/// Device audio (any rate, any channel count) to Whisper's 16 kHz mono.
pub fn to_whisper(interleaved: &[f32], channels: usize, rate: usize) -> Result<Vec<f32>> {
    let mono = downmix(interleaved, channels.max(1));
    resample(&mono, rate, SAMPLE_RATE)
}

/// Loudness of a block for the level meter, 0.0 to 1.0.
pub fn level(block: &[f32]) -> f32 {
    if block.is_empty() {
        return 0.0;
    }
    let rms = (block.iter().map(|s| s * s).sum::<f32>() / block.len() as f32).sqrt();
    // Speech RMS sits around 0.02 to 0.2; stretch it so the meter moves.
    (rms * 6.0).min(1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_pads_a_short_tail_but_drops_long_silence_and_clicks() {
        let mut block = vec![0.0; 100 * SAMPLE_RATE];
        assert!(file_input(block.clone()).is_none());
        block[..SAMPLE_RATE].fill(0.2);
        block[99 * SAMPLE_RATE] = 0.8;
        let short = file_input(block.clone()).unwrap();
        assert_eq!(short.len(), LEAD_IN + SAMPLE_RATE + TAIL_KEEP);
        block[99 * SAMPLE_RATE..][..1600].fill(0.15);
        let both = file_input(block.clone()).unwrap();
        assert!(both.len() < 4 * SAMPLE_RATE);
        assert_eq!(
            both.iter().filter(|v| **v > 0.01).count(),
            SAMPLE_RATE + 1600
        );
        assert_eq!(file_input(vec![0.2; 300]).unwrap().len(), MIN_TOTAL);
    }

    #[test]
    fn reuses_import_buffer_without_changing_samples() {
        let mut block = Vec::with_capacity(SAMPLE_RATE * 120 + LEAD_IN);
        block.resize(SAMPLE_RATE * 120, 0.25);
        let address = block.as_ptr();
        let pcm = file_input(block).unwrap();
        assert_eq!(address, pcm.as_ptr());
        assert_eq!(pcm.len(), SAMPLE_RATE * 120 + LEAD_IN);
        assert!(pcm[..LEAD_IN].iter().all(|s| *s == 0.0));
        assert!(pcm[LEAD_IN..].iter().all(|s| *s == 0.25));
    }

    #[test]
    fn compact_import_preserves_quiet_margins_and_final_speech() {
        let mut block = vec![0.0; SAMPLE_RATE * 60];
        for i in [3, 12, 19, 50] {
            block[i * SAMPLE_RATE..(i + 1) * SAMPLE_RATE].fill(0.1);
        }
        let mut expected = vec![0.0; LEAD_IN];
        for i in [3, 12, 19, 50] {
            expected.extend_from_slice(
                &block[i * SAMPLE_RATE - TAIL_KEEP..(i + 1) * SAMPLE_RATE + TAIL_KEEP],
            );
        }
        assert_eq!(file_input(block).unwrap(), expected);
    }

    #[test]
    fn redetect_only_after_pause() {
        let mut audio = vec![0.1; 112000];
        assert_eq!(speech_ranges(&audio).len(), 1);
        audio[48000..64000].fill(0.0);
        assert_eq!(speech_ranges(&audio), [0..56000, 56000..112000]);
    }

    #[test]
    fn sustained_signal_requires_more_than_a_click_or_subthreshold_noise() {
        assert!(!has_sustained_signal(&[]));
        assert!(!has_sustained_signal(&vec![0.01; 16000]));
        assert!(!has_sustained_signal(&vec![0.1; 4800]));
        assert!(has_sustained_signal(&vec![-0.02; 4801]));
        let mut click = vec![0.0; 32000];
        click[16000] = 1.0;
        assert!(!has_sustained_signal(&click));
    }

    #[test]
    fn only_cut_at_a_pause() {
        let mut data = vec![0.1; 400];
        assert!(!phrase_ready(&data, 100));
        data[350..].fill(0.0);
        assert!(phrase_ready(&data, 100));
        assert!(!phrase_ready(&data[..399], 100));
        assert!(!phrase_ready(&[0.0; 400], 100));
    }

    /// A tone whose amplitude encodes the second it belongs to.
    fn staircase(rate: usize, seconds: usize) -> Vec<f32> {
        (0..rate * seconds)
            .map(|i| {
                let t = i as f32 / rate as f32;
                (t.floor() + 1.0) * 0.08 * (2.0 * std::f32::consts::PI * 440.0 * t).sin()
            })
            .collect()
    }

    fn peak(s: &[f32]) -> f32 {
        s.iter().fold(0.0, |m, v| m.max(v.abs()))
    }

    #[test]
    fn resample_keeps_every_second_of_a_48k_recording() {
        let input = staircase(48_000, 10);
        let out = resample(&input, 48_000, 16_000).unwrap();
        assert_eq!(out.len(), 160_000);
        for sec in 0..10 {
            // Skip the edges of each second where the amplitude steps.
            let s = &out[sec * 16_000 + 2_000..(sec + 1) * 16_000 - 2_000];
            let expected = (sec as f32 + 1.0) * 0.08;
            let got = peak(s);
            assert!(
                (got - expected).abs() < 0.02,
                "second {sec}: peak {got}, expected {expected}"
            );
        }
    }

    #[test]
    fn resample_handles_44_1k_and_odd_lengths() {
        let input = staircase(44_100, 3);
        let input = &input[..input.len() - 777];
        let out = resample(input, 44_100, 16_000).unwrap();
        let expected = input.len() * 16_000 / 44_100;
        assert_eq!(out.len(), expected);
        assert!(peak(&out[out.len() - 4_000..]) > 0.2, "tail must survive");
    }

    #[test]
    fn resample_short_and_empty_inputs() {
        assert!(resample(&[], 48_000, 16_000).unwrap().is_empty());
        let short = vec![0.5f32; 300];
        assert_eq!(resample(&short, 48_000, 16_000).unwrap().len(), 100);
        let same = vec![0.1f32; 50];
        assert_eq!(resample(&same, 16_000, 16_000).unwrap(), same);
    }

    #[test]
    fn downmix_averages_channels() {
        assert_eq!(downmix(&[1.0, 0.0, 0.5, 0.5], 2), vec![0.5, 0.5]);
        assert_eq!(downmix(&[0.3, 0.1], 1), vec![0.3, 0.1]);
    }

    #[test]
    fn padding_matches_the_mac_rules() {
        assert!(padded(&vec![0.5; 4_800]).is_none(), "0.3 s is too short");
        assert!(padded(&vec![0.005; 20_000]).is_none(), "silence is skipped");
        let short = padded(&vec![0.5; 5_000]).unwrap();
        assert_eq!(short.len(), 19_200);
        assert!(short[..4_000].iter().all(|s| *s == 0.0));
        assert_eq!(short[4_000], 0.5);
        let long = padded(&vec![0.5; 40_000]).unwrap();
        assert_eq!(long.len(), 44_000);
        // 1 s of speech, then 40 s of silence: the tail is cut to 0.6 s.
        let mut tail = vec![0.2; 16_000];
        tail.extend(vec![0.0; 640_000]);
        assert_eq!(padded(&tail).unwrap().len(), 4_000 + 16_000 + 9_600);
    }

    #[test]
    fn level_is_bounded() {
        assert_eq!(level(&[]), 0.0);
        assert!(level(&[0.0; 10]) == 0.0);
        assert!(level(&[1.0; 10]) <= 1.0);
        assert!(level(&[0.05; 10]) > 0.2);
    }
}
