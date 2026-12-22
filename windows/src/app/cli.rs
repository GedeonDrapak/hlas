//! Command-line mode, used by CI and for scripting:
//!
//!   hlas.exe --transcribe <audio> [--out <file>] [--engine local|hlascloud|groq|openai|gemini|elevenlabs]
//!            [--language cs|auto] [--smart | --meeting-notes]
//!   hlas.exe --download-model
//!   hlas.exe --version
//!
//! The release binary is a GUI-subsystem app, so the Windows layer attaches
//! to the parent console before `run`. `--out` writes the result as UTF-8,
//! which is what CI reads.

use super::engine;
use crate::core::config::{Config, Engine};
use crate::core::errors::user_message;
use crate::core::text;
use std::io::Write;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

pub fn wants_cli(args: &[String]) -> bool {
    args.iter().any(|a| {
        matches!(
            a.as_str(),
            "--transcribe" | "--watch" | "--download-model" | "--version" | "--help"
        )
    })
}

fn value(args: &[String], flag: &str) -> Option<String> {
    args.iter()
        .position(|a| a == flag)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

pub fn run(args: &[String]) -> i32 {
    let large = match value(args, "--model").as_deref() {
        Some("large-v3") => true,
        Some("turbo") => false,
        None => Config::load().large_model,
        _ => {
            eprintln!("Use --model turbo or large-v3");
            return 2;
        }
    };
    engine::model::select(large);
    if args.iter().any(|a| a == "--version") {
        println!(
            "Hlas for {} {}",
            crate::platform::NAME,
            env!("CARGO_PKG_VERSION")
        );
        return 0;
    }
    if args.iter().any(|a| a == "--help") {
        let executable = if cfg!(windows) { "hlas.exe" } else { "hlas" };
        println!("{executable} --transcribe <audio> [--out <file>] [--engine local|hlascloud|groq|openai|gemini|elevenlabs] [--language <code>|auto] [--smart | --meeting-notes]");
        println!("{executable} --watch <folder> [--model turbo|large-v3]    offline only, writes .txt next to stable audio files");
        println!("{executable} --download-model [--model turbo|large-v3]");
        #[cfg(target_os = "linux")]
        println!("{executable} --version\n{executable} --help");
        #[cfg(target_os = "linux")]
        println!(
            "{executable}             start the desktop app, or show the running one\n\
             {executable} --toggle    start or stop dictation, starting the app if needed\n\
             {executable} --cancel    cancel recording or processing\n\
             {executable} --recover   recover the last failed recording locally within 5 min\n\
             {executable} --meeting   record a meeting, or stop and transcribe it\n\
             {executable} --set-key groq|openai|gemini|elevenlabs|hlascloud    read a key from stdin into the keyring\n\
             {executable} --clear-key groq|openai|gemini|elevenlabs|hlascloud  remove a key from the keyring"
        );
        return 0;
    }
    if args.iter().any(|a| a == "--download-model") {
        return match engine::model::ensure(
            |p| eprintln!("model download {p}%"),
            &AtomicBool::new(false),
        ) {
            Ok(()) => {
                println!("model ready");
                0
            }
            Err(e) => {
                eprintln!("model download failed: {e}");
                1
            }
        };
    }

    let mut cfg = Config::load().for_dictation();
    if let Some(e) = value(args, "--engine") {
        if cfg.offline_only && e != "local" {
            eprintln!("Offline only is on in Settings. Turn it off to use {e}.");
            return 2;
        }
        cfg.engine = match e.as_str() {
            "groq" => Engine::Groq,
            "openai" => Engine::OpenAI,
            "hlascloud" => Engine::HlasCloud,
            "gemini" => Engine::Gemini,
            "elevenlabs" => Engine::ElevenLabs,
            _ => Engine::Local,
        };
    }
    if let Some(l) = value(args, "--language") {
        cfg.favorite_languages.clear();
        cfg.language = l;
    }
    let smart = args.iter().any(|a| a == "--smart");
    if smart && cfg.offline_only {
        eprintln!("Offline only is on in Settings. Smart text needs an online provider.");
        return 2;
    }

    let notes = args.iter().any(|a| a == "--meeting-notes");
    if notes && (smart || !args.iter().any(|a| a == "--transcribe")) {
        eprintln!("Use --meeting-notes with --transcribe and without --smart");
        return 2;
    }
    if args.iter().any(|a| a == "--watch") {
        let Some(dir) = value(args, "--watch") else {
            eprintln!("--watch needs a folder");
            return 2;
        };
        if smart
            || args
                .iter()
                .any(|a| matches!(a.as_str(), "--engine" | "--out" | "--transcribe"))
        {
            eprintln!("--watch uses only local Whisper and writes a .txt beside each recording");
            return 2;
        }
        if !engine::model::present() {
            eprintln!("Download Whisper first with --download-model");
            return 1;
        }
        cfg.engine = Engine::Local;
        let cancel = Arc::new(AtomicBool::new(false));
        let mut inbox = crate::core::inbox::Inbox::default();
        eprintln!("Watching {dir} locally. Existing and new recordings get a .txt file here. Synced folders may share that text.");
        loop {
            if let Err(e) = inbox.scan(std::path::Path::new(&dir), |path| {
                let file = engine::transcribe_file(
                    &cfg,
                    path,
                    crate::core::decode::Strictness::Complete,
                    &cancel,
                )?;
                // A folder transcript is complete or it is not written.
                if let Some(e) = file.stopped {
                    return Err(e);
                }
                let cleaned = text::prepare_transcript(&file.text)
                    .ok_or_else(|| anyhow::anyhow!("No clear speech detected"))?;
                Ok(text::apply_replacements(&cfg.replacements, &cleaned))
            }) {
                eprintln!("Cannot watch folder: {e}");
                return 1;
            }
            std::thread::sleep(std::time::Duration::from_secs(8));
        }
    }
    let Some(input) = value(args, "--transcribe") else {
        eprintln!("--transcribe needs a file");
        return 2;
    };

    let result = (|| -> anyhow::Result<String> {
        let cancel = Arc::new(AtomicBool::new(false));
        if cfg.engine == Engine::Local {
            eprintln!("whisper.cpp: {}", engine::local::system_info().trim());
            eprintln!(
                "cpu supported: {}, threads: {}, greedy: {}",
                engine::local::cpu_supported(),
                engine::local::thread_count(),
                std::env::var_os("HLAS_GREEDY").is_some()
            );
        }
        let began = std::time::Instant::now();
        let file = engine::transcribe_file(
            &cfg,
            std::path::Path::new(&input),
            crate::core::decode::Strictness::Lenient,
            &cancel,
        )?;
        let (raw, duration) = (file.text, file.seconds);
        if let Some(e) = file.stopped {
            eprintln!("warning: stopped after {duration:.0} s, the text below is incomplete: {e}");
        }
        anyhow::ensure!(!raw.is_empty(), "audio is too short or silent");
        eprintln!(
            "transcribed {:.1} s of audio in {} ms with {}",
            duration,
            began.elapsed().as_millis(),
            cfg.engine.id()
        );
        if cfg.engine == Engine::Local {
            engine::local::print_timings();
        }
        let filtered = text::prepare_transcript(&raw).unwrap_or_else(|| {
            eprintln!("warning: transcript looks like background audio");
            raw
        });
        let mut out = text::apply_replacements(&cfg.replacements, &filtered);
        if notes {
            return Ok(crate::core::meeting::markdown(&out));
        }
        if smart && duration > 600.0 {
            eprintln!("Smart text skipped to preserve the full transcript.");
        } else if smart {
            let (provider, key) = engine::smart_provider(&cfg)
                .ok_or(crate::core::errors::SmartTextError::MissingKey)?;
            out = engine::smart::process(provider, &key, &out)?;
        }
        Ok(out)
    })();

    match result {
        Ok(out) => {
            if let Some(path) = value(args, "--out") {
                let dest = std::path::Path::new(&path);
                if dest
                    .canonicalize()
                    .is_ok_and(|p| Some(p) == std::path::Path::new(&input).canonicalize().ok())
                {
                    eprintln!("Choose a different file for --out");
                    return 2;
                }
                let tmp = dest.with_extension(format!("tmp.{}", std::process::id()));
                if let Err(e) =
                    crate::core::config::write_private_atomic(&tmp, dest, out.as_bytes())
                {
                    eprintln!("could not write {path}: {e}");
                    return 1;
                }
            } else {
                let mut stdout = std::io::stdout();
                let _ = writeln!(stdout, "{out}");
            }
            0
        }
        Err(e) => {
            eprintln!("{}: {e}", user_message(&e));
            1
        }
    }
}
