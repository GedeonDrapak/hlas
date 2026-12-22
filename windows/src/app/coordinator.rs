//! The dictation brain, ported from the macOS DictationCoordinator.
//!
//! One thread owns the microphone and the state machine. Key events, file
//! imports and worker results arrive on one channel. Transcription runs on a
//! worker thread per session; a newer session or Esc makes older results
//! irrelevant (session id + cancel flag), so nothing stale is ever pasted.

use super::engine;
use super::events::{Command, HotkeyEvent, Pill};
use super::mic::Mic;
use super::state;
use crate::core::audio;
use crate::core::config::{Config, Engine, OutputMode};
use crate::core::errors::{user_message, LocalError, SmartTextError};
use crate::core::press::{PressAction, PressTracker};
use crate::core::text;
use crate::platform::hotkey;
use crate::platform::inject::{self, Target};
use crate::platform::overlay;
use crate::platform::ui;
use crossbeam_channel::{Receiver, Sender};
use once_cell::sync::OnceCell;
use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub enum Event {
    Hotkey(HotkeyEvent),
    /// Start or stop dictation from a desktop shortcut or the tray, where no
    /// key-up exists (`hlas --toggle` on Linux).
    #[cfg_attr(windows, allow(dead_code))]
    Toggle,
    /// Cancel recording or processing (`hlas --cancel` on Linux).
    #[cfg_attr(windows, allow(dead_code))]
    Cancel,
    RecoverLocal,
    DiscardRecording,
    ImportFile(PathBuf),
    /// A finished meeting recording. Waits until the current dictation ends.
    Meeting {
        path: PathBuf,
        cfg: Config,
    },
    /// Reformat an earlier result with Smart text (History, tray).
    MakeSmart {
        raw: String,
        history_id: Option<u64>,
    },
    Done {
        session: u64,
        outcome: Outcome,
    },
}

pub enum Outcome {
    Hidden,
    Delivered,
    Review {
        text: String,
        original: String,
        message: String,
    },
    Recoverable(String, Arc<Vec<f32>>, String),
    Error(String),
    Cancelled,
}

static TX: OnceCell<Sender<Event>> = OnceCell::new();

pub fn send(event: Event) {
    if let Some(tx) = TX.get() {
        let _ = tx.send(event);
    }
}

/// Starts the coordinator thread and the hotkey hook feeding it.
pub fn start(hotkey_vk: u32) {
    let (tx, rx) = crossbeam_channel::unbounded::<Event>();
    let _ = TX.set(tx.clone());
    let (key_tx, key_rx) = crossbeam_channel::unbounded::<HotkeyEvent>();
    hotkey::start(hotkey_vk, key_tx);
    std::thread::Builder::new()
        .name("hlas-keys".into())
        .spawn(move || {
            for e in key_rx.iter() {
                let _ = tx.send(Event::Hotkey(e));
            }
        })
        .expect("key forwarder");
    std::thread::Builder::new()
        .name("hlas-coordinator".into())
        .spawn(move || Coordinator::new().run(rx))
        .expect("coordinator thread");
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Recording,
    Processing,
}

/// Mirrors `Coordinator::phase` for readers on other threads.
static PHASE: AtomicU8 = AtomicU8::new(Phase::Idle as u8);

/// The dictation phase, read-only. The Linux tray derives Start/Stop and its
/// icon from it, so a side notification never looks like the end of a
/// dictation.
#[cfg_attr(windows, allow(dead_code))]
pub fn phase() -> Phase {
    match PHASE.load(Ordering::SeqCst) {
        x if x == Phase::Recording as u8 => Phase::Recording,
        x if x == Phase::Processing as u8 => Phase::Processing,
        _ => Phase::Idle,
    }
}

/// Every phase change goes through here, before the overlay hears of it.
/// Takes the field, not `self`, so callers may hold a borrow of the session.
fn set_phase(slot: &mut Phase, phase: Phase) {
    *slot = phase;
    PHASE.store(phase as u8, Ordering::SeqCst);
}

static RECOVERABLE: AtomicBool = AtomicBool::new(false);
pub fn can_recover() -> bool {
    phase() == Phase::Idle && RECOVERABLE.load(Ordering::Acquire)
}

struct Phrase {
    samples: Vec<f32>,
    result: Option<String>,
}
#[derive(Default)]
struct Phrases {
    prefix: String,
    /// Audio length behind `prefix`, so history shows the whole dictation.
    prefix_secs: f64,
    in_flight: Option<std::thread::JoinHandle<Phrase>>,
    failed: Option<Vec<f32>>,
}
impl Phrases {
    fn collect(&mut self) {
        if let Some(worker) = self.in_flight.take() {
            match worker.join() {
                Ok(Phrase {
                    result: Some(text),
                    samples,
                }) => {
                    self.prefix_secs += samples.len() as f64 / audio::SAMPLE_RATE as f64;
                    self.prefix.push_str(&text);
                    self.prefix.push(' ');
                }
                Ok(phrase) => self.failed = Some(phrase.samples),
                Err(_) => self.failed = Some(Vec::new()),
            }
        }
    }
    fn begin(&mut self, mic: &Mic, cfg: &Config, cancel: &Arc<AtomicBool>) {
        if self.in_flight.as_ref().is_some_and(|t| t.is_finished()) {
            self.collect();
        }
        if self.in_flight.is_some() || self.failed.is_some() || mic.level() > 0.06 {
            return;
        }
        let Some((raw, channels, rate)) = mic.take_phrase() else {
            return;
        };
        let cfg = cfg.clone();
        let cancel = cancel.clone();
        self.in_flight = Some(std::thread::spawn(move || {
            let samples = audio::to_whisper(&raw, channels, rate).unwrap_or_default();
            drop(raw);
            let result = audio::padded(&samples)
                .filter(|_| !cancel.load(Ordering::SeqCst))
                .and_then(|a| engine::transcribe(&cfg, &a, &cancel).ok())
                .map(|s| text::filter_hallucination(s.trim()))
                .filter(|s| !s.is_empty());
            Phrase { samples, result }
        }));
    }
}

struct Session {
    id: u64,
    recovering: bool,
    /// The microphone failed mid-recording; say so after delivering the text.
    mic_lost: bool,
    /// Transcribes a meeting. Its recording stays whatever happens here.
    meeting: bool,
    cfg: Config,
    mode: OutputMode,
    target: Option<Target>,
    cancel: Arc<AtomicBool>,
}

const MEETING_SAVED: &str =
    "The recording is saved. Transcribe it later with Transcribe audio file in the Hlas menu.";

#[derive(Clone)]
struct Recovery {
    at: Instant,
    samples: Arc<Vec<f32>>,
    prefix: String,
    config: Config,
}

impl Recovery {
    fn expired(&self) -> bool {
        self.at.elapsed() >= Duration::from_secs(300)
    }
}

struct Coordinator {
    phase: Phase,
    next_id: u64,
    session: Option<Session>,
    press: PressTracker,
    mic: Mic,
    prefetched: bool,
    phrases: Phrases,
    recovery: Option<Recovery>,
    meetings: VecDeque<(PathBuf, Config)>,
}

impl Coordinator {
    fn new() -> Coordinator {
        Coordinator {
            phase: Phase::Idle,
            next_id: 1,
            session: None,
            press: PressTracker::default(),
            mic: Mic::new(),
            prefetched: false,
            phrases: Phrases::default(),
            recovery: None,
            meetings: VecDeque::new(),
        }
    }

    fn run(mut self, rx: Receiver<Event>) {
        loop {
            // The level meter and phrase cuts need 20 ticks a second. An idle
            // Hlas only waits for the next key.
            let wait = if self.phase == Phase::Idle { 1000 } else { 50 };
            match rx.recv_timeout(Duration::from_millis(wait)) {
                Ok(event) => self.handle(event),
                Err(crossbeam_channel::RecvTimeoutError::Timeout) => {}
                Err(crossbeam_channel::RecvTimeoutError::Disconnected) => return,
            }
            self.tick();
        }
    }

    fn clear_recovery(&mut self) {
        self.recovery = None;
        RECOVERABLE.store(false, Ordering::Release);
        state::bump();
    }
    fn tick(&mut self) {
        if self.recovery.as_ref().is_some_and(Recovery::expired) {
            self.clear_recovery();
        }
        if self.phase == Phase::Idle {
            if let Some((path, mut cfg)) = self.meetings.pop_front() {
                // Offline only may have been turned on since the question.
                cfg.offline_only |= state::config().offline_only;
                self.transcribe_file(path, cfg.for_dictation(), true);
            }
        }
        if self.phase == Phase::Recording {
            let level = self.mic.level();
            overlay::set_level(level);
            if self.mic.at_limit() {
                log::info!("recording reached the time limit or lost the input device");
                let lost = self.mic.input_lost();
                if let Some(s) = &mut self.session {
                    s.mic_lost = lost;
                }
                self.stop();
                return;
            }
            if let Some(s) = &self.session {
                if s.cfg.live_phrases && matches!(s.cfg.engine, Engine::Gemini | Engine::HlasCloud)
                {
                    self.phrases.begin(&self.mic, &s.cfg, &s.cancel);
                }
                if !self.prefetched
                    && level > 0.12
                    && s.cfg.engine == Engine::Local
                    && engine::model::present()
                {
                    self.prefetched = true;
                    engine::local::prepare(s.cfg.model_keep_alive_secs);
                }
            }
        }
    }

    fn handle(&mut self, event: Event) {
        match event {
            Event::Hotkey(HotkeyEvent::Down) => {
                if self.phase == Phase::Processing {
                    return;
                }
                match self
                    .press
                    .press(self.phase == Phase::Recording, Instant::now())
                {
                    PressAction::Start => self.start(),
                    PressAction::Stop => self.stop(),
                    PressAction::Ignore => {}
                }
            }
            Event::Hotkey(HotkeyEvent::Up) => {
                if self.phase == Phase::Recording
                    && self.press.release(Instant::now()) == PressAction::Stop
                {
                    self.stop();
                }
            }
            Event::Hotkey(HotkeyEvent::Chord) => {
                // Right Ctrl was a shortcut modifier, not push-to-talk.
                if self.phase == Phase::Recording && self.press.press_pending() {
                    self.cancel(false);
                }
            }
            Event::Hotkey(HotkeyEvent::Escape) => {
                if self.phase != Phase::Idle {
                    self.cancel(true);
                }
            }
            Event::Toggle => match self.phase {
                Phase::Idle => self.start(),
                Phase::Recording => self.stop(),
                Phase::Processing => {}
            },
            Event::Cancel => {
                if self.phase != Phase::Idle {
                    self.cancel(true);
                }
            }
            Event::DiscardRecording => self.clear_recovery(),
            Event::RecoverLocal => {
                if self.phase != Phase::Idle {
                    return;
                }
                // Retain the original in RAM until the result is accepted. A cancelled
                // worker only holds another Arc, never a second copy of the recording.
                let Some(saved) = self.recovery.as_ref().filter(|r| !r.expired()).cloned() else {
                    overlay::show_for(
                        Pill::Message {
                            text: "Nothing to recover.".into(),
                            error: false,
                        },
                        Duration::from_secs(3),
                    );
                    return;
                };
                let id = self.new_session(None, OutputMode::Transcript);
                let cfg = recovery_config(saved.config, &state::config());
                let session = self.session.as_mut().expect("recovery session");
                session.recovering = true;
                session.cfg = cfg.clone();
                let cancel = session.cancel.clone();
                set_phase(&mut self.phase, Phase::Processing);
                hotkey::set_active(true);
                overlay::show(Pill::Transcribing);
                std::thread::spawn(move || {
                    let outcome = process(
                        saved.samples,
                        &cfg,
                        OutputMode::Transcript,
                        None,
                        &cancel,
                        ProcessSource::Recovery,
                        saved.prefix,
                        // Not kept for a retry; history shows the recovered tail.
                        0.0,
                    );
                    send(Event::Done {
                        session: id,
                        outcome,
                    });
                });
            }
            Event::ImportFile(path) => {
                if self.phase == Phase::Idle {
                    self.transcribe_file(path, state::config().for_dictation(), false);
                }
            }
            Event::Meeting { path, cfg } => self.meetings.push_back((path, cfg)),
            Event::MakeSmart { raw, history_id } => self.make_smart(raw, history_id),
            Event::Done { session, outcome } => {
                if self.session.as_ref().map(|s| s.id) != Some(session) {
                    return; // a newer session or a cancel superseded this one
                }
                self.finish(outcome);
            }
        }
    }

    fn new_session(&mut self, target: Option<Target>, mode: OutputMode) -> u64 {
        if let Some(old) = self.session.take() {
            old.cancel.store(true, Ordering::SeqCst);
            #[cfg(target_os = "linux")]
            if let Some(target) = &old.target {
                target.cancel();
            }
        }
        let id = self.next_id;
        self.next_id += 1;
        self.session = Some(Session {
            id,
            recovering: false,
            mic_lost: false,
            meeting: false,
            cfg: state::config().for_dictation(),
            mode,
            target,
            cancel: Arc::new(AtomicBool::new(false)),
        });
        id
    }

    fn start(&mut self) {
        let cfg = state::config().for_dictation();
        // Shift held at the start forces a plain transcript, like Option on macOS.
        let mode = if inject::shift_held() {
            OutputMode::Transcript
        } else {
            cfg.output_mode
        };
        let target = Target::capture();
        self.new_session(target, mode);
        self.prefetched = false;
        match self.mic.begin(&cfg.input_device) {
            Ok(device) => {
                log::info!(
                    "recording started (engine={}, mode={:?}, device_custom={})",
                    cfg.engine.id(),
                    mode,
                    !cfg.input_device.is_empty() && device == cfg.input_device
                );
                set_phase(&mut self.phase, Phase::Recording);
                hotkey::set_active(true);
                overlay::show(Pill::Recording {
                    smart: mode == OutputMode::Smart,
                });
            }
            Err(e) => {
                log::error!("microphone start failed: {e}");
                self.press.reset();
                self.session = None;
                set_phase(&mut self.phase, Phase::Idle);
                overlay::show_for(
                    Pill::Message {
                        text: user_message(&e),
                        error: true,
                    },
                    Duration::from_secs(5),
                );
            }
        }
    }

    fn stop(&mut self) {
        if self.phase != Phase::Recording {
            return;
        }
        self.press.reset();
        let samples = match self.mic.end() {
            Ok(s) => s,
            Err(e) => {
                log::error!("recording stop failed: {e}");
                self.finish(Outcome::Error(user_message(&e)));
                return;
            }
        };
        let Some(s) = &self.session else { return };
        if let Some(target) = &s.target {
            target.mark_stopped();
        }
        set_phase(&mut self.phase, Phase::Processing);
        overlay::show(Pill::Transcribing);
        // Copy on Windows; on Linux it owns the paste session being prepared.
        #[allow(clippy::clone_on_copy)]
        let target = s.target.clone();
        let mut phrases = std::mem::take(&mut self.phrases);
        let id = s.id;
        let cfg = s.cfg.clone();
        let mode = s.mode;
        let cancel = s.cancel.clone();
        std::thread::spawn(move || {
            phrases.collect();
            if cancel.load(Ordering::SeqCst) {
                return;
            }
            let input = if let Some(mut pending) = phrases.failed {
                pending.extend(samples);
                pending
            } else {
                samples
            };
            let outcome = process(
                Arc::new(input),
                &cfg,
                mode,
                target.as_ref(),
                &cancel,
                ProcessSource::Dictation,
                phrases.prefix,
                phrases.prefix_secs,
            );
            send(Event::Done {
                session: id,
                outcome,
            });
        });
    }

    fn cancel(&mut self, visible: bool) {
        self.phrases = Phrases::default();
        let mut meeting = false;
        if let Some(s) = self.session.take() {
            meeting = s.meeting;
            s.cancel.store(true, Ordering::SeqCst);
            #[cfg(target_os = "linux")]
            if let Some(target) = &s.target {
                target.cancel();
            }
        }
        if self.phase == Phase::Recording {
            self.mic.cancel();
        }
        self.press.reset();
        set_phase(&mut self.phase, Phase::Idle);
        if self.recovery.is_some() {
            state::bump();
        }
        hotkey::set_active(false);
        log::info!("dictation cancelled (visible={visible})");
        if meeting {
            show_message(format!("Transcription stopped. {MEETING_SAVED}"), false);
        } else if visible {
            overlay::show_for(Pill::Cancelled, Duration::from_millis(800));
        } else {
            overlay::hide();
        }
    }

    fn transcribe_file(&mut self, path: PathBuf, cfg: Config, meeting: bool) {
        let id = self.new_session(None, cfg.output_mode);
        let s = self.session.as_mut().expect("session");
        s.meeting = meeting;
        s.cfg = cfg;
        set_phase(&mut self.phase, Phase::Processing);
        hotkey::set_active(true);
        overlay::show(Pill::Transcribing);
        let (cfg, mode, cancel) = (s.cfg.clone(), s.mode, s.cancel.clone());
        std::thread::spawn(move || {
            if cfg.engine == Engine::Local && !engine::model::present() {
                let progress = |p: u8| {
                    if !cancel.load(Ordering::SeqCst) {
                        overlay::show(Pill::Downloading(p));
                    }
                };
                if let Err(e) = engine::model::ensure(progress, &cancel) {
                    let outcome = if cancel.load(Ordering::SeqCst) {
                        Outcome::Cancelled
                    } else {
                        Outcome::Error(user_message(&e))
                    };
                    send(Event::Done {
                        session: id,
                        outcome,
                    });
                    return;
                }
                overlay::show(Pill::Transcribing);
            }
            let outcome = match engine::transcribe_file(
                &cfg,
                &path,
                crate::core::decode::Strictness::Lenient,
                &cancel,
            ) {
                Ok(engine::FileText {
                    text,
                    seconds,
                    stopped: Some(e),
                }) => {
                    let minutes = format!("{}:{:02}", seconds as u64 / 60, seconds as u64 % 60);
                    let reason = if cancel.load(Ordering::SeqCst) {
                        String::new()
                    } else {
                        format!(" {}", user_message(&e))
                    };
                    state::add_history(&cfg, &text, &text, OutputMode::Transcript, Some(seconds));
                    // Esc superseded this session, so its own result window
                    // is the only way left to show what was finished.
                    ui::send(Command::ShowResult {
                        original: text.clone(),
                        text,
                        message: format!(
                            "Stopped at {minutes}. This is the text up to there.{reason}"
                        ),
                    });
                    Outcome::Hidden
                }
                Ok(engine::FileText {
                    text: raw,
                    seconds: duration,
                    stopped: None,
                }) if raw.trim().is_empty() => {
                    log::info!("no speech in a file of {duration:.0} s");
                    Outcome::Error(LocalError::NoSpeech.to_string())
                }
                Ok(engine::FileText {
                    text: raw,
                    seconds: duration,
                    stopped: None,
                }) => deliver(
                    raw,
                    duration,
                    &cfg,
                    mode,
                    None,
                    &cancel,
                    ProcessSource::Import,
                ),
                Err(e) => Outcome::Error(user_message(&e)),
            };
            send(Event::Done {
                session: id,
                outcome,
            });
        });
    }

    fn make_smart(&mut self, raw: String, history_id: Option<u64>) {
        if self.phase != Phase::Idle {
            return;
        }
        let cfg = state::config();
        let id = self.new_session(None, OutputMode::Smart);
        let cancel = self.session.as_ref().expect("session").cancel.clone();
        set_phase(&mut self.phase, Phase::Processing);
        hotkey::set_active(true);
        overlay::show(Pill::Formatting);
        std::thread::spawn(move || {
            let outcome = match engine::smart_provider(&cfg) {
                None => Outcome::Review {
                    text: raw.clone(),
                    original: raw,
                    message: if cfg.offline_only {
                        "Offline only is on, so no text was sent.".into()
                    } else {
                        SmartTextError::MissingKey.to_string()
                    },
                },
                Some(_) if cancel.load(Ordering::SeqCst) => Outcome::Cancelled,
                Some((provider, key)) => match engine::smart::process(provider, &key, &raw) {
                    _ if cancel.load(Ordering::SeqCst) => Outcome::Cancelled,
                    Ok(smart) => {
                        let text = text::apply_replacements(&cfg.replacements, &smart);
                        state::set_last(&text, &raw);
                        match history_id {
                            Some(h) => state::update_history(h, &text, OutputMode::Smart),
                            None => {
                                state::add_history(&cfg, &text, &raw, OutputMode::Smart, None);
                            }
                        }
                        Outcome::Review {
                            text,
                            original: raw,
                            message: "Smart text is ready".into(),
                        }
                    }
                    Err(e) => Outcome::Review {
                        text: raw.clone(),
                        original: raw,
                        message: user_message(&e),
                    },
                },
            };
            send(Event::Done {
                session: id,
                outcome,
            });
        });
    }

    fn finish(&mut self, outcome: Outcome) {
        let session = self.session.take();
        set_phase(&mut self.phase, Phase::Idle);
        self.press.reset();
        hotkey::set_active(false);
        self.phrases = Phrases::default();
        let retry = session.as_ref().is_some_and(|s| s.recovering);
        if retry && matches!(outcome, Outcome::Review { .. } | Outcome::Delivered) {
            self.clear_recovery();
        }
        let meeting = session.as_ref().is_some_and(|s| s.meeting);
        match outcome {
            Outcome::Error(message) if meeting => {
                show_message(format!("{message} {MEETING_SAVED}"), true)
            }
            Outcome::Recoverable(reason, samples, prefix) => {
                let Some(session) = session else { return };
                if !retry {
                    self.recovery = Some(Recovery {
                        at: Instant::now(),
                        samples,
                        prefix,
                        config: session.cfg,
                    });
                    RECOVERABLE.store(true, Ordering::Release);
                }
                state::bump();
                overlay::show_for(
                    Pill::Message {
                        text: recovery_message(&reason),
                        error: true,
                    },
                    Duration::from_secs(7),
                );
            }
            Outcome::Hidden | Outcome::Delivered
                if session.as_ref().is_some_and(|s| s.mic_lost) =>
            {
                overlay::show_for(
                    Pill::Message {
                        text: "The microphone disconnected. Hlas stopped and kept what it heard."
                            .into(),
                        error: true,
                    },
                    Duration::from_secs(5),
                )
            }
            Outcome::Hidden | Outcome::Delivered | Outcome::Cancelled => overlay::hide(),
            Outcome::Error(message) => overlay::show_for(
                Pill::Message {
                    text: message,
                    error: true,
                },
                Duration::from_secs(5),
            ),
            Outcome::Review {
                text,
                original,
                message,
            } => {
                overlay::hide();
                ui::send(Command::ShowResult {
                    text,
                    original,
                    message,
                });
            }
        }
    }
}

fn show_message(text: String, error: bool) {
    overlay::show_for(Pill::Message { text, error }, Duration::from_secs(8));
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ProcessSource {
    Dictation,
    Import,
    Recovery,
}

/// The pipeline after recording: pad, transcribe, filter, replace, Smart
/// text, history, then paste or show for review. Mirrors macOS step by step.
#[allow(clippy::too_many_arguments)]
fn process(
    samples: Arc<Vec<f32>>,
    cfg: &Config,
    mode: OutputMode,
    target: Option<&Target>,
    cancel: &Arc<AtomicBool>,
    source: ProcessSource,
    prefix: String,
    prefix_secs: f64,
) -> Outcome {
    let cancelled = || cancel.load(Ordering::SeqCst);
    let duration = samples.len() as f64 / audio::SAMPLE_RATE as f64;
    let prepared = prepare_tail(&samples, !prefix.is_empty());
    if prepared.is_none() && prefix.is_empty() {
        log::info!("recording too short or silent ({duration:.1} s)");
        return Outcome::Hidden;
    };

    if cfg.engine == Engine::Local && !engine::local::cpu_supported() {
        return Outcome::Recoverable(LocalError::CpuUnsupported.to_string(), samples, prefix);
    }
    // A recovery runs on the failed session's model when it is still on disk
    // (recovery.rs), so never download the currently selected one for it.
    let session_model =
        source == ProcessSource::Recovery && engine::model::present_size(cfg.large_model);
    if cfg.engine == Engine::Local && !session_model && !engine::model::present() {
        let progress = |p: u8| {
            if !cancel.load(Ordering::SeqCst) {
                overlay::show(Pill::Downloading(p));
            }
        };
        if let Err(e) = engine::model::ensure(progress, cancel) {
            if cancelled() {
                return Outcome::Cancelled;
            }
            return Outcome::Recoverable(e.to_string(), samples, prefix);
        }
        overlay::show(Pill::Transcribing);
    }

    let began = Instant::now();
    let tail = match prepared
        .map(|audio| match source {
            ProcessSource::Recovery => super::recovery::transcribe(cfg, &audio, cancel),
            _ => engine::transcribe(cfg, &audio, cancel),
        })
        .transpose()
    {
        Ok(t) => t.unwrap_or_default().trim().to_string(),
        Err(_) if cancelled() => return Outcome::Cancelled,
        Err(e) => {
            if e.downcast_ref::<LocalError>() == Some(&LocalError::Cancelled) {
                return Outcome::Cancelled;
            }
            log::error!("transcription failed: {e}");
            return Outcome::Recoverable(user_message(&e), samples, prefix);
        }
    };
    if cancelled() {
        return Outcome::Cancelled;
    }
    let raw = match merge_transcript(samples, prefix, tail, source) {
        Ok(raw) => raw,
        Err(outcome) => return outcome,
    };
    log::info!(
        "stt done: engine={} audio_s={duration:.1} elapsed_ms={} chars={}",
        cfg.engine.id(),
        began.elapsed().as_millis(),
        raw.chars().count()
    );
    deliver(
        raw,
        duration + prefix_secs,
        cfg,
        mode,
        target,
        cancel,
        source,
    )
}

fn deliver(
    raw: String,
    duration: f64,
    cfg: &Config,
    mode: OutputMode,
    target: Option<&Target>,
    cancel: &Arc<AtomicBool>,
    source: ProcessSource,
) -> Outcome {
    let cancelled = || cancel.load(Ordering::SeqCst);
    if cancelled() {
        return Outcome::Cancelled;
    }
    if raw.is_empty() {
        return Outcome::Hidden;
    }
    state::set_last(&raw, &raw);

    let Some(filtered) = text::prepare_transcript(&raw) else {
        state::add_history(cfg, &raw, &raw, OutputMode::Transcript, Some(duration));
        return Outcome::Review {
            text: raw.clone(),
            original: raw,
            message: "This may be background audio. Review before copying.".into(),
        };
    };

    let mut text_out = text::apply_replacements(&cfg.replacements, &filtered);
    let mut recovery: Option<String> = None;
    if mode == OutputMode::Smart && source == ProcessSource::Import && duration > 600.0 {
        recovery = Some(
            "Long recording ready. Smart text skipped to preserve the full transcript.".into(),
        );
    } else if mode == OutputMode::Smart {
        overlay::show(Pill::Formatting);
        match engine::smart_provider(cfg) {
            None => recovery = Some(SmartTextError::MissingKey.to_string()),
            Some(_) if cancelled() => return Outcome::Cancelled,
            Some((provider, key)) => match engine::smart::process(provider, &key, &text_out) {
                Ok(smart) => {
                    let edited = text::apply_replacements(&cfg.replacements, &smart);
                    if text::needs_review(&text_out, &edited) {
                        recovery = Some("Check numbers, links and meaning before copying. Compare with Original.".into());
                    }
                    text_out = edited;
                }
                Err(_) if cancelled() => return Outcome::Cancelled,
                Err(e) => recovery = Some(user_message(&e)),
            },
        }
    }
    if cancelled() {
        return Outcome::Cancelled;
    }

    state::set_last(&text_out, &raw);
    let saved_mode = if recovery.is_none() {
        mode
    } else {
        OutputMode::Transcript
    };
    state::add_history(cfg, &text_out, &raw, saved_mode, Some(duration));

    if let Some(message) = recovery {
        return Outcome::Review {
            text: text_out,
            original: raw,
            message,
        };
    }
    if source != ProcessSource::Dictation {
        return Outcome::Review {
            text: text_out,
            original: raw,
            message: "Transcription ready. Copy your text below.".into(),
        };
    }
    match inject::insert(&text_out, target) {
        #[cfg(target_os = "linux")]
        Err(inject::Blocked::Cancelled) => Outcome::Cancelled,
        Ok(()) => {
            log::info!("paste posted");
            Outcome::Delivered
        }
        Err(blocked) => {
            log::info!("delivery review: {blocked:?}");
            Outcome::Review {
                text: text_out,
                original: raw,
                message: blocked.message().into(),
            }
        }
    }
}

fn recovery_config(mut original: Config, current: &Config) -> Config {
    original.engine = Engine::Local;
    original.history_enabled &= current.history_enabled;
    original
}

fn recovery_message(reason: &str) -> String {
    if cfg!(target_os = "linux") {
        format!(
            "{reason} Recover locally from the tray menu or run hlas --recover within 5 minutes."
        )
    } else {
        format!("{reason} Recover locally from tray within 5 min.")
    }
}

fn prepare_tail(samples: &[f32], has_prefix: bool) -> Option<Vec<f32>> {
    // Keep even a very short last word after a phrase boundary (as on macOS).
    if has_prefix && samples.len() <= 4800 && samples.iter().any(|v| v.abs() > 0.01) {
        let mut tail = samples.to_vec();
        tail.resize(4801, 0.0);
        audio::padded(&tail)
    } else {
        audio::padded(samples)
    }
}

fn merge_transcript(
    samples: impl Into<Arc<Vec<f32>>>,
    prefix: String,
    tail: String,
    source: ProcessSource,
) -> Result<String, Outcome> {
    let samples = samples.into();
    if source != ProcessSource::Recovery
        && !prefix.is_empty()
        && tail.is_empty()
        && audio::has_sustained_signal(&samples)
    {
        return Err(Outcome::Recoverable(
            "No transcript returned for the final audio segment.".into(),
            samples,
            prefix,
        ));
    }
    Ok(format!("{prefix}{tail}").trim().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recovery_uses_original_preferences_and_requires_both_history_permissions() {
        for original_history in [false, true] {
            for current_history in [false, true] {
                let mut original = Config {
                    engine: Engine::Groq,
                    language: "cs".into(),
                    favorite_languages: vec!["cs".into()],
                    vocabulary: vec!["Hlas".into()],
                    replacements: text::parse_replacements("hlas => Hlas"),
                    history_enabled: original_history,
                    ..Config::default()
                };
                let current = Config {
                    engine: Engine::Gemini,
                    history_enabled: current_history,
                    ..Config::default()
                };
                let recovered = recovery_config(original.clone(), &current);
                original.engine = Engine::Local;
                original.history_enabled = original_history && current_history;
                assert_eq!(recovered, original);
            }
        }
    }

    #[test]
    fn short_final_word_is_forwarded_after_a_phrase_boundary() {
        let mut word = vec![0.0; 3200];
        word[1000..3000].fill(0.2);
        let prepared = prepare_tail(&word, true).expect("short final word");
        assert!(prepared.windows(word.len()).any(|window| window == word));
        assert!(prepare_tail(&word, false).is_none());
        assert!(prepare_tail(&[0.0; 3200], true).is_none());
    }

    #[test]
    fn an_empty_final_transcript_keeps_speech_and_prefix_for_recovery() {
        for samples in [vec![0.02; 5000], vec![-0.02; 16000]] {
            let result = merge_transcript(
                samples.clone(),
                "First phrase. ".into(),
                String::new(),
                ProcessSource::Dictation,
            );
            match result {
                Err(Outcome::Recoverable(_, audio, prefix)) => {
                    assert_eq!(*audio, samples);
                    assert_eq!(prefix, "First phrase. ");
                }
                _ => panic!("speech with an empty final transcript must be recoverable"),
            }
        }
    }

    #[test]
    fn clicks_and_short_noises_with_an_empty_tail_deliver_the_prefix() {
        let mut click_after_pause = vec![0.0; 32000];
        click_after_pause[24000] = 1.0;
        for samples in [vec![1.0], click_after_pause, vec![0.1; 4800]] {
            assert_eq!(
                merge_transcript(
                    samples,
                    "First. ".into(),
                    String::new(),
                    ProcessSource::Dictation,
                )
                .ok()
                .as_deref(),
                Some("First.")
            );
        }
    }

    #[test]
    fn recovery_with_an_empty_tail_delivers_the_prefix_even_with_speech() {
        assert_eq!(
            merge_transcript(
                vec![0.02; 16000],
                "First. ".into(),
                String::new(),
                ProcessSource::Recovery,
            )
            .ok()
            .as_deref(),
            Some("First.")
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn linux_recovery_hint_works_with_and_without_a_tray() {
        assert_eq!(
            recovery_message("Request failed."),
            "Request failed. Recover locally from the tray menu or run hlas --recover within 5 minutes."
        );
    }

    #[test]
    fn silent_tails_and_complete_transcripts_are_delivered() {
        for samples in [vec![], vec![0.0; 5000], vec![-0.01, 0.01]] {
            assert_eq!(
                merge_transcript(
                    samples,
                    "First. ".into(),
                    String::new(),
                    ProcessSource::Dictation,
                )
                .ok()
                .as_deref(),
                Some("First.")
            );
        }
        assert_eq!(
            merge_transcript(
                vec![0.1],
                "First. ".into(),
                "Last.".into(),
                ProcessSource::Dictation,
            )
            .ok()
            .as_deref(),
            Some("First. Last.")
        );
        assert_eq!(
            merge_transcript(
                vec![0.1],
                String::new(),
                String::new(),
                ProcessSource::Dictation,
            )
            .ok()
            .as_deref(),
            Some("")
        );
    }
}
