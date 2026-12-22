//! A small FLAC encoder for meeting recordings: 16 kHz, mono, 16-bit.
//!
//! FLAC, because an hour of WAV takes 115 MB and Hlas Cloud accepts 95 MB, and
//! because each frame stands on its own: a recording cut off by a crash still
//! plays up to its last whole frame. Bits far below the loudest sound of a
//! frame are dropped, so two hours fit into one upload.

use std::io::{Seek, SeekFrom, Write};

pub const RATE: u32 = 16_000;
/// Samples in a frame, 256 ms. Every frame but the last has this many.
const BLOCK: usize = 4096;
/// Partitions with a Rice parameter of their own, as a power of two.
const PARTITION_ORDER: usize = 3;
/// Bits kept below the peak of a frame. The rounding noise stays about 60 dB
/// under the loudest sound and quiet frames keep every bit.
const KEEP_BITS: u32 = 10;

pub struct Writer<W: Write + Seek> {
    out: W,
    block: Vec<i16>,
    frame: u32,
    samples: u64,
}

impl<W: Write + Seek> Writer<W> {
    pub fn new(mut out: W) -> std::io::Result<Self> {
        out.write_all(&header(0))?;
        Ok(Writer {
            out,
            block: Vec::with_capacity(BLOCK),
            frame: 0,
            samples: 0,
        })
    }

    pub fn write(&mut self, samples: &[f32]) -> std::io::Result<()> {
        for s in samples {
            // The scale decoders divide by.
            let v = (s * 32768.0).round();
            self.block.push(v.clamp(-32768.0, 32767.0) as i16);
            if self.block.len() == BLOCK {
                self.flush_block()?;
            }
        }
        Ok(())
    }

    fn flush_block(&mut self) -> std::io::Result<()> {
        if self.block.is_empty() {
            return Ok(());
        }
        self.out.write_all(&frame(&self.block, self.frame))?;
        self.frame += 1;
        self.samples += self.block.len() as u64;
        self.block.clear();
        Ok(())
    }

    /// Writes the tail and the final length. Without it the file has no
    /// length in its header but still decodes.
    pub fn finish(mut self) -> std::io::Result<W> {
        self.flush_block()?;
        self.out.seek(SeekFrom::Start(0))?;
        self.out.write_all(&header(self.samples))?;
        self.out.seek(SeekFrom::End(0))?;
        self.out.flush()?;
        Ok(self.out)
    }

    pub fn get_mut(&mut self) -> &mut W {
        &mut self.out
    }
}

fn header(samples: u64) -> Vec<u8> {
    let mut b = Bits::default();
    for byte in b"fLaC" {
        b.put(u32::from(*byte), 8);
    }
    b.put(0x80, 8); // last metadata block, STREAMINFO
    b.put(34, 24);
    b.put(BLOCK as u32, 16);
    b.put(BLOCK as u32, 16);
    b.put(0, 24); // frame sizes unknown
    b.put(0, 24);
    b.put(RATE, 20);
    b.put(0, 3); // one channel
    b.put(15, 5); // 16 bits
    b.put((samples >> 32) as u32 & 0xf, 4);
    b.put(samples as u32, 32);
    for _ in 0..16 {
        b.put(0, 8); // no MD5
    }
    b.bytes
}

fn frame(pcm: &[i16], number: u32) -> Vec<u8> {
    let full = pcm.len() == BLOCK;
    let mut b = Bits {
        bytes: Vec::with_capacity(pcm.len() * 2 + 32),
        ..Bits::default()
    };
    b.put(0xfff8, 16); // sync, fixed block size
    b.put(if full { 0b1100 } else { 0b0111 }, 4);
    b.put(0b0101, 4); // 16 kHz
    b.put(0b0000_1000, 8); // mono, 16 bits
    utf8(&mut b, number);
    if !full {
        b.put(pcm.len() as u32 - 1, 16);
    }
    let crc = crc8(&b.bytes);
    b.put(u32::from(crc), 8);
    subframe(&mut b, pcm);
    b.align();
    let crc = crc16(&b.bytes);
    b.put(u32::from(crc), 16);
    b.bytes
}

fn subframe(b: &mut Bits, pcm: &[i16]) {
    if pcm.iter().all(|v| *v == pcm[0]) {
        b.put(0, 8); // constant
        b.put(pcm[0] as u16 as u32, 16);
        return;
    }
    let peak = pcm.iter().map(|v| v.unsigned_abs()).max().unwrap_or(0);
    let shift = (16 - peak.leading_zeros()).saturating_sub(KEEP_BITS);
    let bps = 16 - shift;
    let top = (1i32 << (bps - 1)) - 1;
    let pcm: Vec<i32> = pcm
        .iter()
        .map(|v| ((i32::from(*v) + ((1 << shift) >> 1)) >> shift).min(top))
        .collect();
    let subframe_header = |b: &mut Bits, kind: u32| {
        b.put(kind << 1 | u32::from(shift > 0), 8);
        if shift > 0 {
            b.put(1, shift); // unary count of the dropped bits
        }
    };
    let partition_order = if pcm.len() == BLOCK {
        PARTITION_ORDER
    } else {
        0
    };
    let partition = pcm.len() >> partition_order;
    // Differences of differences: the order with the smallest sum wins.
    let mut residual = pcm.clone();
    let mut best = (u64::MAX, 0, Vec::new());
    for order in 0..=4.min(pcm.len() - 1) {
        if order > 0 {
            for i in (order..residual.len()).rev() {
                residual[i] -= residual[i - 1];
            }
        }
        let sum = residual[order..]
            .iter()
            .map(|v| u64::from(v.unsigned_abs()))
            .sum();
        if sum < best.0 {
            best = (sum, order, residual[order..].to_vec());
        }
    }
    let (_, order, residual) = best;

    let mut parts = Vec::with_capacity(1 << partition_order);
    let mut cost = 6 + u64::from(bps) * order as u64;
    let mut rest: Vec<u32> = residual
        .iter()
        .map(|v| ((v << 1) ^ (v >> 31)) as u32)
        .collect();
    for i in 0..1usize << partition_order {
        let len = partition - if i == 0 { order } else { 0 };
        let tail = rest.split_off(len);
        let (k, bits) = (0..15u32)
            .map(|k| {
                let bits: u64 = rest.iter().map(|u| u64::from((u >> k) + 1 + k)).sum();
                (k, bits)
            })
            .min_by_key(|(_, bits)| *bits)
            .unwrap_or((0, 0));
        cost += 4 + bits;
        parts.push((k, std::mem::replace(&mut rest, tail)));
    }
    if cost >= u64::from(bps) * pcm.len() as u64 {
        subframe_header(b, 1); // verbatim
        for v in pcm {
            b.put(v as u32, bps);
        }
        return;
    }
    subframe_header(b, 0b1000 | order as u32); // fixed predictor
    for v in &pcm[..order] {
        b.put(*v as u32, bps);
    }
    b.put(0, 2); // 4-bit Rice parameters
    b.put(partition_order as u32, 4);
    for (k, values) in parts {
        b.put(k, 4);
        for u in values {
            b.zeros(u >> k);
            b.put((1 << k) | (u & ((1 << k) - 1)), k + 1);
        }
    }
}

/// The frame number, coded like UTF-8.
fn utf8(b: &mut Bits, n: u32) {
    if n < 0x80 {
        b.put(n, 8);
        return;
    }
    let bits = 32 - n.leading_zeros();
    // Two bytes carry 11 bits, every further one five more.
    let extra = (bits.max(8) - 2) / 5;
    let lead = 0xff & !((1u32 << (7 - extra)) - 1);
    b.put(lead & 0xff | n >> (6 * extra), 8);
    for i in (0..extra).rev() {
        b.put(0x80 | (n >> (6 * i)) & 0x3f, 8);
    }
}

fn crc8(bytes: &[u8]) -> u8 {
    bytes.iter().fold(0u8, |crc, byte| {
        (0..8).fold(crc ^ byte, |c, _| {
            (c << 1) ^ if c & 0x80 != 0 { 0x07 } else { 0 }
        })
    })
}

fn crc16(bytes: &[u8]) -> u16 {
    bytes.iter().fold(0u16, |crc, byte| {
        (0..8).fold(crc ^ (u16::from(*byte) << 8), |c, _| {
            (c << 1) ^ if c & 0x8000 != 0 { 0x8005 } else { 0 }
        })
    })
}

#[derive(Default)]
struct Bits {
    bytes: Vec<u8>,
    pending: u64,
    count: u32,
}

impl Bits {
    /// Appends the low `bits` bits of `value`, at most 32.
    fn put(&mut self, value: u32, bits: u32) {
        let value = u64::from(value) & ((1u64 << bits) - 1);
        self.pending = (self.pending << bits) | value;
        self.count += bits;
        while self.count >= 8 {
            self.count -= 8;
            self.bytes.push((self.pending >> self.count) as u8);
        }
        self.pending &= (1 << self.count) - 1;
    }

    fn zeros(&mut self, mut n: u32) {
        while n > 0 {
            let step = n.min(32);
            self.put(0, step);
            n -= step;
        }
    }

    fn align(&mut self) {
        if self.count > 0 {
            self.put(0, 8 - self.count);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::decode::{self, Strictness};
    use std::io::Cursor;
    use std::sync::atomic::AtomicBool;

    fn encode(samples: &[f32]) -> Vec<u8> {
        let mut w = Writer::new(Cursor::new(Vec::new())).unwrap();
        for part in samples.chunks(777) {
            w.write(part).unwrap();
        }
        w.finish().unwrap().into_inner()
    }

    fn decode(bytes: &[u8], name: &str, strictness: Strictness) -> anyhow::Result<Vec<f32>> {
        let path =
            std::env::temp_dir().join(format!("hlas-flac-{}-{name}.flac", std::process::id()));
        std::fs::write(&path, bytes).unwrap();
        let mut out = Vec::new();
        let result = decode::stream_file(&path, &AtomicBool::new(false), strictness, |b| {
            out.extend(b);
            Ok(())
        });
        std::fs::remove_file(path).unwrap();
        result.map(|()| out)
    }

    /// Tone, noise, silence and full-scale square wave, in 16-bit steps.
    fn sample(i: usize) -> f32 {
        let v = match (i / 9000) % 4 {
            0 => (i as f32 * 0.05).sin() * 9000.0,
            1 => ((i as u32).wrapping_mul(2_654_435_761) >> 17) as f32 - 16384.0,
            2 => 0.0,
            _ => [32767.0, -32768.0][(i / 3) % 2],
        };
        v.round() / 32768.0
    }

    /// Rounding stays 10 bits under the peak of each frame.
    fn assert_close(got: &[f32], want: &[f32]) {
        assert_eq!(got.len(), want.len());
        for (i, (g, w)) in got.chunks(BLOCK).zip(want.chunks(BLOCK)).enumerate() {
            let peak = w.iter().fold(0f32, |m, v| m.max(v.abs()));
            let limit = if peak < 0.03 { 0.0 } else { peak / 500.0 };
            let worst = g.iter().zip(w).fold(0f32, |m, (a, b)| m.max((a - b).abs()));
            assert!(worst <= limit, "frame {i}: off by {worst}, peak {peak}");
        }
    }

    #[test]
    fn every_sample_survives_and_the_length_is_in_the_header() {
        for len in [1, 2, 5, 4095, 4096, 4097, 100_000, 700_001] {
            let pcm: Vec<f32> = (0..len).map(sample).collect();
            let bytes = encode(&pcm);
            let back = decode(&bytes, "whole", Strictness::Complete).unwrap();
            assert_close(&back, &pcm);
        }
        let path = std::env::temp_dir().join(format!("hlas-flac-{}-len.flac", std::process::id()));
        std::fs::write(&path, encode(&vec![0.1; 40_000])).unwrap();
        assert_eq!(decode::duration(&path), Some(2.5));
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn a_recording_cut_anywhere_keeps_its_whole_frames() {
        let pcm: Vec<f32> = (0..60_000).map(sample).collect();
        let mut w = Writer::new(Cursor::new(Vec::new())).unwrap();
        w.write(&pcm).unwrap();
        // No finish: this is what a killed process leaves behind.
        let bytes = w.get_mut().get_ref().clone();
        for cut in [0, 1, 7, 900, 2000, 5000, 9000] {
            let back = decode(&bytes[..bytes.len() - cut], "cut", Strictness::Lenient)
                .unwrap_or_else(|e| panic!("cut {cut}: {e}"));
            // Only frames in the cut part are lost.
            assert!(back.len() >= 40_000, "cut {cut}: {}", back.len());
            assert_close(&back, &pcm[..back.len()]);
        }
    }

    #[test]
    fn frame_numbers_follow_utf8() {
        for n in [0u32, 0x7f, 0x80, 0x7ff, 0x800, 0xffff, 0x1_0000, 0x10_ffff] {
            let Some(c) = char::from_u32(n) else { continue };
            let mut b = Bits::default();
            utf8(&mut b, n);
            assert_eq!(b.bytes, c.to_string().as_bytes(), "{n:x}");
        }
    }

    #[test]
    fn an_hour_of_speech_takes_under_50_mb() {
        let path =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/czech-48k.wav");
        let pcm = decode::decode_file(&path, &AtomicBool::new(false)).unwrap();
        let ratio = encode(&pcm).len() as f64 / (pcm.len() * 2) as f64;
        eprintln!("FLAC / WAV = {ratio:.2}");
        assert!(ratio < 0.43, "{ratio}");
    }
}
