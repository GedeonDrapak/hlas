//! What the computer plays: the monitor of the default output, through the
//! PulseAudio protocol, which PipeWire speaks too. ALSA has no monitors.
//!
//! `libpulse-simple` is loaded only when a meeting needs it, so Hlas still
//! starts, and records the microphone, where it is not installed.

use crate::app::capture::{Block, Message, Source};
use crate::core::audio::SAMPLE_RATE;
use crate::core::recording::Track;
use anyhow::{bail, Context, Result};
use crossbeam_channel::Sender;
use std::ffi::{c_char, c_int, c_void, CStr};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;

/// 100 ms.
const BLOCK: usize = SAMPLE_RATE / 10;
const RECORD: c_int = 2;
const FLOAT32LE: c_int = 5;

#[repr(C)]
struct SampleSpec {
    format: c_int,
    rate: u32,
    channels: u8,
}

#[repr(C)]
struct BufferAttr {
    maxlength: u32,
    tlength: u32,
    prebuf: u32,
    minreq: u32,
    fragsize: u32,
}

type New = unsafe extern "C" fn(
    *const c_char,
    *const c_char,
    c_int,
    *const c_char,
    *const c_char,
    *const SampleSpec,
    *const c_void,
    *const BufferAttr,
    *mut c_int,
) -> *mut c_void;
type Read = unsafe extern "C" fn(*mut c_void, *mut c_void, usize, *mut c_int) -> c_int;
type Free = unsafe extern "C" fn(*mut c_void);

#[derive(Clone, Copy)]
struct Library {
    new: New,
    read: Read,
    free: Free,
}

impl Library {
    /// Stays loaded for the life of the process.
    fn load() -> Result<Library> {
        unsafe fn symbol<T: Copy>(library: *mut c_void, name: &CStr) -> Result<T> {
            let address = libc::dlsym(library, name.as_ptr());
            if address.is_null() {
                bail!("{name:?} is missing in libpulse-simple");
            }
            // SAFETY: T is the C signature of this function in simple.h.
            Ok(std::mem::transmute_copy(&address))
        }
        // SAFETY: a system library by its versioned name.
        unsafe {
            let library = libc::dlopen(c"libpulse-simple.so.0".as_ptr(), libc::RTLD_NOW);
            if library.is_null() {
                bail!("libpulse-simple.so.0 is not installed");
            }
            Ok(Library {
                new: symbol(library, c"pa_simple_new")?,
                read: symbol(library, c"pa_simple_read")?,
                free: symbol(library, c"pa_simple_free")?,
            })
        }
    }
}

/// A connection moves to its reader thread and is used only there.
struct Connection {
    library: Library,
    handle: *mut c_void,
}
unsafe impl Send for Connection {}

impl Connection {
    fn open() -> Result<Connection> {
        let library = Library::load()?;
        let spec = SampleSpec {
            format: FLOAT32LE,
            rate: SAMPLE_RATE as u32,
            channels: 1,
        };
        // Without a fragment size the server may collect two seconds first.
        let attr = BufferAttr {
            maxlength: u32::MAX,
            tlength: u32::MAX,
            prebuf: u32::MAX,
            minreq: u32::MAX,
            fragsize: (BLOCK * 4) as u32,
        };
        let mut error = 0;
        // SAFETY: every pointer outlives the call; null means the default.
        let handle = unsafe {
            (library.new)(
                std::ptr::null(),
                c"Hlas".as_ptr(),
                RECORD,
                c"@DEFAULT_MONITOR@".as_ptr(),
                c"Meeting".as_ptr(),
                &spec,
                std::ptr::null(),
                &attr,
                &mut error,
            )
        };
        if handle.is_null() {
            bail!("the sound server refused the connection (error {error})");
        }
        Ok(Connection { library, handle })
    }

    fn read(&mut self, buffer: &mut [f32]) -> bool {
        let mut error = 0;
        // SAFETY: the buffer is valid for the length passed in bytes.
        let result = unsafe {
            (self.library.read)(
                self.handle,
                buffer.as_mut_ptr().cast(),
                std::mem::size_of_val(buffer),
                &mut error,
            )
        };
        if result < 0 {
            log::error!("computer sound stopped (PulseAudio error {error})");
        }
        result >= 0
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        // SAFETY: opened by pa_simple_new and freed once.
        unsafe { (self.library.free)(self.handle) }
    }
}

/// Ends the reader thread when the source is dropped.
struct Reader(Arc<AtomicBool>);
impl Drop for Reader {
    fn drop(&mut self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

pub fn open(tx: Sender<Message>) -> Result<Source> {
    let name = current_name().unwrap_or_default();
    let mut connection = Connection::open()?;
    let broken = Arc::new(AtomicBool::new(false));
    let stop = Arc::new(AtomicBool::new(false));
    let (failed, stopped) = (broken.clone(), stop.clone());
    std::thread::Builder::new()
        .name("hlas-computer-sound".into())
        .spawn(move || {
            let mut buffer = vec![0f32; BLOCK];
            while !stopped.load(Ordering::SeqCst) {
                if !connection.read(&mut buffer) {
                    failed.store(true, Ordering::SeqCst);
                    return;
                }
                let block = Block {
                    track: Track::Computer,
                    mono: buffer.clone(),
                    rate: SAMPLE_RATE,
                    at: Instant::now(),
                };
                if stopped.load(Ordering::SeqCst) || tx.send(Message::Block(block)).is_err() {
                    return;
                }
            }
        })
        .context("cannot start the computer sound thread")?;
    log::info!("meeting computer sound open");
    Ok(Source::new(name, broken, Box::new(Reader(stop))))
}

/// The default output, to follow it when headphones are plugged in. None
/// without `pactl`; the recording then stays on the output it started with.
pub fn current_name() -> Option<String> {
    let output = Command::new("pactl")
        .arg("get-default-sink")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()
        .filter(|o| o.status.success())?;
    let name = String::from_utf8(output.stdout).ok()?.trim().to_string();
    (!name.is_empty()).then_some(name)
}
