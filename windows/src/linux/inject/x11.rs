use super::{key_sequence, Blocked, Cancellation};
use crossbeam_channel::{bounded, Receiver, Sender};
use std::sync::{Arc, OnceLock};
use std::time::Instant;
use x11rb::connection::Connection;
use x11rb::protocol::{xproto, xtest};

const CONTROL_L: u32 = 0xffe3;
const V: u32 = 0x76;

enum Decision {
    Sending,
    Cancelled,
}

struct Job {
    expected: Option<u32>,
    deadline: Instant,
    cancelled: Arc<Cancellation>,
    decision: Arc<OnceLock<Decision>>,
    reply: Sender<Result<(), Blocked>>,
}

static WORKER: OnceLock<Result<Sender<Job>, ()>> = OnceLock::new();

fn keycode(min: u8, per_keycode: u8, mapping: &[u32], keysym: u32) -> Option<u8> {
    if per_keycode == 0 {
        return None;
    }
    mapping
        .chunks(usize::from(per_keycode))
        .position(|symbols| symbols.contains(&keysym))
        .and_then(|offset| u8::try_from(usize::from(min) + offset).ok())
}

pub(super) fn paste(
    deadline: Instant,
    cancelled: Arc<Cancellation>,
    expected: Option<u32>,
) -> Result<(), Blocked> {
    cancelled.check()?;
    let (tx, rx) = bounded(1);
    let worker = WORKER
        .get_or_init(|| {
            let (tx, rx) = bounded::<Job>(1);
            std::thread::Builder::new()
                .name("hlas-x11-paste".into())
                .spawn(move || {
                    for job in rx {
                        let result = send(&job);
                        let _ = job.reply.send(result);
                    }
                })
                .map_err(|_| ())?;
            Ok(tx)
        })
        .as_ref()
        .map_err(|_| Blocked::X11Unavailable)?;
    let decision = Arc::new(OnceLock::new());
    let job = Job {
        expected,
        deadline,
        cancelled: cancelled.clone(),
        decision: decision.clone(),
        reply: tx,
    };
    crossbeam_channel::select_biased! {
        recv(cancelled.signal) -> _ => return Err(Blocked::Cancelled),
        send(worker, job) -> result => {
            result.map_err(|_| Blocked::X11Unavailable)?;
        },
        default(deadline.saturating_duration_since(Instant::now())) => return Err(Blocked::TimedOut),
    }
    wait_for_paste(&rx, deadline, &cancelled, &decision)
}

fn wait_for_paste(
    reply: &Receiver<Result<(), Blocked>>,
    deadline: Instant,
    cancelled: &Cancellation,
    decision: &OnceLock<Decision>,
) -> Result<(), Blocked> {
    let never = crossbeam_channel::never();
    let mut cancel = &cancelled.signal;
    loop {
        crossbeam_channel::select_biased! {
            recv(reply) -> result => return result.unwrap_or(Err(Blocked::X11Unavailable)),
            recv(cancel) -> _ => {
                if decision.set(Decision::Cancelled).is_ok() {
                    return Err(Blocked::Cancelled);
                }
                // Sending won. Only the worker knows how far the chord got.
                cancel = &never;
            },
            default(deadline.saturating_duration_since(Instant::now())) => return Err(Blocked::TimedOut),
        }
    }
}

/// The window that has the user's focus: `_NET_ACTIVE_WINDOW` from the window
/// manager, else the X input focus. `None` when it cannot be told.
pub(super) fn active_window() -> Option<u32> {
    let (connection, screen) = x11rb::connect(None).ok()?;
    let root = connection.setup().roots[screen].root;
    let atom = xproto::intern_atom(&connection, true, b"_NET_ACTIVE_WINDOW")
        .ok()?
        .reply()
        .ok()?
        .atom;
    if atom != x11rb::NONE {
        let active = xproto::get_property(
            &connection,
            false,
            root,
            atom,
            xproto::AtomEnum::WINDOW,
            0,
            1,
        )
        .ok()?
        .reply()
        .ok()
        .and_then(|r| r.value32().and_then(|mut v| v.next()));
        if let Some(window) = active.filter(|w| *w != x11rb::NONE) {
            return Some(window);
        }
    }
    let focus = xproto::get_input_focus(&connection)
        .ok()?
        .reply()
        .ok()?
        .focus;
    // 0 is None and 1 is PointerRoot: neither names a window.
    (focus > 1).then_some(focus)
}

fn prepare() -> anyhow::Result<(x11rb::rust_connection::RustConnection, u32, u8, u8)> {
    let (connection, screen) = x11rb::connect(None)?;
    xtest::get_version(&connection, 2, 2)?.reply()?;
    let setup = connection.setup();
    let mapping = xproto::get_keyboard_mapping(
        &connection,
        setup.min_keycode,
        setup.max_keycode - setup.min_keycode + 1,
    )?
    .reply()?;
    let find = |symbol| {
        keycode(
            setup.min_keycode,
            mapping.keysyms_per_keycode,
            &mapping.keysyms,
            symbol,
        )
        .ok_or_else(|| anyhow::anyhow!("Required paste key is absent from the X11 keymap"))
    };
    let (ctrl, v) = (find(CONTROL_L)?, find(V)?);
    let root = setup.roots[screen].root;
    Ok((connection, root, ctrl, v))
}

fn send(job: &Job) -> Result<(), Blocked> {
    job.cancelled.check()?;
    if Instant::now() >= job.deadline {
        return Err(Blocked::TimedOut);
    }
    let prepared = prepare();
    job.cancelled.check()?;
    let (connection, root, ctrl, v) = prepared.map_err(|_| Blocked::X11Unavailable)?;
    let result = (|| {
        let mut sent = Vec::with_capacity(4);
        for (code, down) in key_sequence(ctrl, v) {
            if down {
                job.cancelled.check()?;
                // Never send a late paste after the coordinator has shown a fallback.
                if Instant::now() >= job.deadline {
                    return Err(Blocked::TimedOut);
                }
                if sent.is_empty() {
                    if !super::same_window(job.expected, active_window()) {
                        return Err(Blocked::WindowChanged);
                    }
                    job.cancelled.check()?;
                    if Instant::now() >= job.deadline {
                        return Err(Blocked::TimedOut);
                    }
                    job.decision
                        .set(Decision::Sending)
                        .map_err(|_| Blocked::Cancelled)?;
                }
            }
            let event = if down {
                xproto::KEY_PRESS_EVENT
            } else {
                xproto::KEY_RELEASE_EVENT
            };
            let cookie =
                xtest::fake_input(&connection, event, code, x11rb::CURRENT_TIME, root, 0, 0, 0)
                    .map_err(|_| Blocked::X11Unavailable)?;
            sent.push(cookie);
        }
        // Queue key-up before waiting for replies, so a stalled reply cannot
        // prevent the server from receiving the rest of the chord.
        connection.flush().map_err(|_| Blocked::X11Unavailable)?;
        for cookie in sent {
            cookie.check().map_err(|_| Blocked::X11Unavailable)?;
        }
        Ok(())
    })();
    if result.is_err() && matches!(job.decision.get(), Some(Decision::Sending)) {
        // A failed/partial sequence must not leave Control or V held down.
        for code in [v, ctrl] {
            let _ = xtest::fake_input(
                &connection,
                xproto::KEY_RELEASE_EVENT,
                code,
                x11rb::CURRENT_TIME,
                root,
                0,
                0,
                0,
            );
        }
        let _ = connection.flush();
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::Barrier, thread, time::Duration};

    #[test]
    fn cancel_during_preparation_returns_while_worker_still_holds_reply() {
        let cancelled = Cancellation::new();
        let decision = OnceLock::new();
        let (worker, reply) = bounded(1);
        cancelled.cancel();
        let start = Instant::now();
        let deadline = start + Duration::from_secs(5);
        assert_eq!(
            wait_for_paste(&reply, deadline, &cancelled, &decision),
            Err(Blocked::Cancelled)
        );
        assert!(start.elapsed() < Duration::from_secs(1));
        assert!(decision.set(Decision::Sending).is_err());
        drop(worker);
    }

    #[test]
    fn sending_with_no_reply_remains_bounded_by_deadline() {
        let cancelled = Cancellation::new();
        let decision = OnceLock::from(Decision::Sending);
        let (_worker, reply) = bounded(1);
        cancelled.cancel();
        assert_eq!(
            wait_for_paste(&reply, Instant::now(), &cancelled, &decision),
            Err(Blocked::TimedOut)
        );
    }

    #[test]
    fn cancel_after_sending_waits_for_success_or_failure() {
        for expected in [Ok(()), Err(Blocked::X11Unavailable)] {
            let cancelled = Cancellation::new();
            let decision = OnceLock::from(Decision::Sending);
            let (worker, reply) = bounded(1);
            cancelled.cancel();
            thread::scope(|s| {
                s.spawn(move || {
                    thread::sleep(Duration::from_millis(20));
                    worker.send(expected).unwrap();
                });
                let deadline = Instant::now() + Duration::from_secs(1);
                assert_eq!(
                    wait_for_paste(&reply, deadline, &cancelled, &decision),
                    expected
                );
            });
        }
    }

    #[test]
    fn racing_cancel_and_first_press_agree_on_who_won() {
        for _ in 0..100 {
            let cancelled = Cancellation::new();
            let decision = OnceLock::new();
            let start = Barrier::new(2);
            let (worker, reply) = bounded(1);
            thread::scope(|s| {
                let sender = s.spawn(|| {
                    start.wait();
                    let sending = decision.set(Decision::Sending).is_ok();
                    if sending {
                        worker.send(Ok(())).unwrap();
                    }
                    sending
                });
                start.wait();
                cancelled.cancel();
                let deadline = Instant::now() + Duration::from_secs(1);
                let result = wait_for_paste(&reply, deadline, &cancelled, &decision);
                assert_eq!(
                    result,
                    if sender.join().unwrap() {
                        Ok(())
                    } else {
                        Err(Blocked::Cancelled)
                    }
                );
            });
        }
    }

    #[test]
    fn cancelled_paste_never_connects_to_x11() {
        let cancelled = Arc::new(Cancellation::new());
        cancelled.cancel();
        assert_eq!(
            paste(Instant::now(), cancelled, None),
            Err(Blocked::Cancelled)
        );
    }

    #[test]
    fn keycodes_come_from_server_mapping_including_other_groups() {
        let mapping = [0, 0, CONTROL_L, 0, 0, V, 0, 0];
        assert_eq!(keycode(8, 2, &mapping, CONTROL_L), Some(9));
        assert_eq!(keycode(8, 2, &mapping, V), Some(10));
        assert_eq!(keycode(8, 2, &mapping, 99), None);
        assert_eq!(keycode(8, 0, &mapping, V), None);
    }
}
