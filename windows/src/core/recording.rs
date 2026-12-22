//! Puts the microphone and the computer sound of a meeting on one timeline.
//!
//! Positions are 16 kHz samples of recorded time, pauses excluded. The two
//! devices have their own clocks, and Windows delivers nothing at all while
//! the computer is silent, so a block goes where its arrival time says.

use super::audio::SAMPLE_RATE;
use anyhow::Result;
use rubato::{FftFixedIn, Resampler as _};

/// Jitter of a delivery. Closer than this, a block continues the last one.
const JITTER: i64 = SAMPLE_RATE as i64 / 4;
/// How far a device clock may run ahead before a block is dropped.
const AHEAD: i64 = SAMPLE_RATE as i64;
/// Mixed sound is written this long after it was heard, so late blocks fit.
pub const DELAY: i64 = SAMPLE_RATE as i64 * 3 / 2;
/// Keeps the sum of two tracks below clipping, as on macOS.
const MIX_GAIN: f32 = 0.72;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Track {
    Microphone = 0,
    Computer = 1,
}

pub struct Mixer {
    gain: f32,
    /// Position of `pending[0]`: everything before it is written.
    base: i64,
    pending: Vec<f32>,
    cursor: [Option<i64>; 2],
    pub received: [bool; 2],
}

impl Mixer {
    pub fn new(tracks: usize) -> Mixer {
        Mixer {
            gain: if tracks > 1 { MIX_GAIN } else { 1.0 },
            base: 0,
            pending: Vec::new(),
            cursor: [None; 2],
            received: [false; 2],
        }
    }

    /// Adds a block that ended at position `end`.
    pub fn add(&mut self, track: Track, samples: &[f32], end: i64) {
        if samples.is_empty() {
            return;
        }
        let track = track as usize;
        self.received[track] = true;
        let mut at = (end - samples.len() as i64).max(0);
        if let Some(cursor) = self.cursor[track] {
            if at < cursor - AHEAD {
                return;
            }
            if at < cursor + JITTER {
                at = cursor;
            }
        }
        self.cursor[track] = Some(at + samples.len() as i64);
        let skip = (self.base - at).max(0) as usize;
        let Some(samples) = samples.get(skip..) else {
            return;
        };
        let from = (at + skip as i64 - self.base) as usize;
        if self.pending.len() < from + samples.len() {
            self.pending.resize(from + samples.len(), 0.0);
        }
        for (out, s) in self.pending[from..].iter_mut().zip(samples) {
            *out += s * self.gain;
        }
    }

    /// Everything up to `position`, silence included.
    pub fn take(&mut self, position: i64) -> Vec<f32> {
        let len = (position - self.base).max(0) as usize;
        if self.pending.len() < len {
            self.pending.resize(len, 0.0);
        }
        let rest = self.pending.split_off(len);
        self.base += len as i64;
        let mut out = std::mem::replace(&mut self.pending, rest);
        for v in &mut out {
            *v = v.clamp(-1.0, 1.0);
        }
        out
    }

    /// The end of the recording: up to `position` and every late sample.
    pub fn finish(&mut self, position: i64) -> Vec<f32> {
        self.take(position.max(self.base + self.pending.len() as i64))
    }
}

/// Continuous conversion of one device to 16 kHz. `audio::resample` pads each
/// call with silence, which would click at every block boundary.
pub struct Resampler {
    inner: Option<FftFixedIn<f32>>,
    input: Vec<f32>,
    /// Output samples that come before the first input sample.
    delay: usize,
}

impl Resampler {
    pub fn new(rate: usize) -> Result<Resampler> {
        let inner = (rate != SAMPLE_RATE)
            .then(|| FftFixedIn::<f32>::new(rate, SAMPLE_RATE, 1024, 2, 1))
            .transpose()?;
        Ok(Resampler {
            delay: inner.as_ref().map_or(0, |r| r.output_delay()),
            inner,
            input: Vec::new(),
        })
    }

    pub fn push(&mut self, mono: Vec<f32>) -> Result<Vec<f32>> {
        let Some(inner) = &mut self.inner else {
            return Ok(mono);
        };
        self.input.extend(mono);
        let mut out = Vec::new();
        let mut used = 0;
        while self.input.len() - used >= inner.input_frames_next() {
            let n = inner.input_frames_next();
            out.extend_from_slice(&inner.process(&[&self.input[used..used + n]], None)?[0]);
            used += n;
        }
        self.input.drain(..used);
        let skip = self.delay.min(out.len());
        self.delay -= skip;
        out.drain(..skip);
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const S: i64 = SAMPLE_RATE as i64;

    #[test]
    fn computer_sound_lands_where_it_was_heard() {
        // The microphone runs the whole time. The computer is silent and sends
        // nothing until second 3, then plays for one second.
        let mut m = Mixer::new(2);
        let mut out = Vec::new();
        for i in 1..=60 {
            let end = i * S / 10;
            m.add(Track::Microphone, &[0.1; 1600], end);
            if (31..=40).contains(&i) {
                m.add(Track::Computer, &[0.5; 1600], end);
            }
            out.extend(m.take(end - DELAY));
        }
        out.extend(m.finish(6 * S));
        assert_eq!(out.len(), 6 * S as usize);
        let loud = |s: &f32| *s > 0.2;
        assert_eq!(out.iter().position(loud), Some(3 * S as usize));
        assert_eq!(out.iter().rposition(loud), Some(4 * S as usize - 1));
        assert!((out[0] - 0.072).abs() < 1e-6);
        assert_eq!(m.received, [true, true]);
    }

    #[test]
    fn delivery_jitter_leaves_no_holes() {
        let mut m = Mixer::new(1);
        for i in 1..=50i64 {
            let jitter = if i % 3 == 0 { 2000 } else { -300 };
            m.add(Track::Microphone, &[0.3; 1600], i * 1600 + jitter);
        }
        let out = m.finish(50 * 1600);
        let first = out.iter().position(|v| *v > 0.0).unwrap();
        assert!(out[first..first + 80_000].iter().all(|v| *v == 0.3));
    }

    #[test]
    fn a_lost_microphone_leaves_silence_not_a_shift() {
        let mut m = Mixer::new(1);
        m.add(Track::Microphone, &[0.3; 16_000], S);
        m.add(Track::Microphone, &[0.3; 16_000], 11 * S);
        let out = m.finish(12 * S);
        assert_eq!(out.len(), 12 * S as usize);
        assert!(out[S as usize..10 * S as usize].iter().all(|v| *v == 0.0));
        assert_eq!(out[10 * S as usize], 0.3);
    }

    #[test]
    fn a_fast_clock_cannot_run_away() {
        // 10 % too many samples for a minute.
        let mut m = Mixer::new(1);
        let mut len = 0;
        for i in 1..=600 {
            m.add(Track::Microphone, &[0.3; 1760], i * 1600);
            len += m.take(i * 1600 - DELAY).len();
        }
        len += m.finish(60 * S).len();
        assert!((len as i64 - 60 * S).abs() <= AHEAD + 1760, "{len}");
    }

    #[test]
    fn late_and_loud_samples_are_cut_not_misplaced() {
        let mut m = Mixer::new(2);
        m.take(S);
        m.add(Track::Computer, &[0.4; 1600], S + 800);
        m.add(Track::Microphone, &[1.0; 16_000], 2 * S);
        m.add(Track::Computer, &[1.0; 16_000], 2 * S);
        let out = m.finish(2 * S);
        assert!(out.iter().all(|v| *v <= 1.0));
        assert!((out[0] - (0.4 + 1.0) * MIX_GAIN).abs() < 1e-6 || out[0] == 1.0);
    }

    #[test]
    fn resampling_in_pieces_equals_one_pass() {
        let tone = |t: f64| (t * 440.0 * std::f64::consts::TAU).sin() as f32 * 0.5;
        let input: Vec<f32> = (0..96_000).map(|i| tone(i as f64 / 48_000.0)).collect();
        let mut r = Resampler::new(48_000).unwrap();
        let mut out = Vec::new();
        for part in input.chunks(481) {
            out.extend(r.push(part.to_vec()).unwrap());
        }
        assert!(out.len() > 31_000 && out.len() <= 32_000, "{}", out.len());
        for (i, v) in out.iter().enumerate().skip(400) {
            let want = tone(i as f64 / 16_000.0);
            // The filter delay is a third of a sample off a whole number.
            assert!((v - want).abs() < 0.05, "sample {i}: {v} != {want}");
        }
        assert_eq!(
            Resampler::new(16_000).unwrap().push(vec![0.5]).unwrap(),
            [0.5]
        );
    }
}
