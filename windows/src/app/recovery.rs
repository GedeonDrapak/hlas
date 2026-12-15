//! A recovery may spend minutes in a GPU dispatch or language detection, where
//! whisper.cpp does not poll its abort callback. Isolate only this rare retry.
//! Audio, vocabulary and text stay in anonymous pipes, never argv or a file.
use super::engine;
use crate::core::{audio::MAX_SAMPLES, config::Config, errors::LocalError};
use anyhow::{ensure, Result};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

pub fn transcribe(cfg: &Config, samples: &[f32], cancel: &AtomicBool) -> Result<String> {
    // Don't retain a second copy of the model on the same GPU.
    engine::local::unload_now();
    if cancel.load(Ordering::SeqCst) {
        return Err(LocalError::Cancelled.into());
    }
    let mut child = Command::new(std::env::current_exe()?)
        .arg("--local-recovery-stdin")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let mut input = child.stdin.take().expect("piped input");
    let mut output = child.stdout.take().expect("piped output");
    log::info!("local recovery worker started");
    let result = std::thread::scope(|scope| -> Result<String> {
        let io = scope.spawn(move || -> Result<String> {
            serde_json::to_writer(
                &mut input,
                &(
                    cfg.preferred(),
                    &cfg.vocabulary,
                    // The model of the failed session, while it is still on disk.
                    if engine::model::present_size(cfg.large_model) {
                        cfg.large_model
                    } else {
                        engine::model::large_selected()
                    },
                ),
            )?;
            input.write_all(b"\n")?;
            for block in samples.chunks(4096) {
                let mut bytes = [0u8; 16384];
                for (n, v) in block.iter().enumerate() {
                    bytes[n * 4..n * 4 + 4].copy_from_slice(&v.to_le_bytes());
                }
                input.write_all(&bytes[..block.len() * 4])?;
            }
            drop(input);
            let mut text = String::new();
            output.read_to_string(&mut text)?;
            Ok(text)
        });
        loop {
            if cancel.load(Ordering::SeqCst) {
                let _ = child.kill();
                let _ = child.wait();
                return Err(LocalError::Cancelled.into());
            }
            match child.try_wait() {
                Ok(Some(status)) => {
                    ensure!(
                        status.success(),
                        "Local recovery failed. Check your Whisper model."
                    );
                    return io
                        .join()
                        .map_err(|_| anyhow::anyhow!("Recovery pipe failed"))?;
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(30)),
                Err(e) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err(e.into());
                }
            }
        }
    });
    log::info!("local recovery worker stopped");
    result
}

pub fn worker() -> Result<()> {
    let mut input = BufReader::new(std::io::stdin().lock());
    let mut header = String::new();
    input.by_ref().take(1 << 20).read_line(&mut header)?;
    ensure!(header.ends_with('\n'));
    let (codes, vocabulary, large): (Vec<String>, Vec<String>, bool) =
        serde_json::from_str(&header)?;
    let mut cfg = Config {
        vocabulary,
        model_keep_alive_secs: 0,
        ..Config::default()
    };
    cfg.set_preferred(codes, "auto".into());
    cfg.engine = crate::core::config::Engine::Local;
    engine::model::select(large);
    let mut samples = Vec::new();
    let mut buf = [0u8; 16384];
    loop {
        let mut len = 0;
        while len < buf.len() {
            let n = input.read(&mut buf[len..])?;
            if n == 0 {
                break;
            }
            len += n;
        }
        let (words, tail) = buf[..len].as_chunks::<4>();
        ensure!(tail.is_empty() && samples.len() + words.len() <= MAX_SAMPLES + 16000);
        samples.extend(words.iter().map(|b| f32::from_le_bytes(*b)));
        if len < buf.len() {
            break;
        }
    }
    ensure!(!samples.is_empty() && samples.iter().all(|v| v.is_finite()));
    let text = engine::transcribe(&cfg, &samples, &Arc::new(AtomicBool::new(false)))?;
    std::io::stdout().write_all(text.as_bytes())?;
    Ok(())
}
