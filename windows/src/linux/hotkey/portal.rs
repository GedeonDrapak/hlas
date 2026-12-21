//! Wayland push-to-talk. The compositor owns the binding and may consume its
//! key, so only otherwise unused keys are suggested, never modifiers or Esc.

use super::{HotkeyEvent, Key};
use ashpd::desktop::global_shortcuts::{Activated, Deactivated, GlobalShortcuts, NewShortcut};
use ashpd::desktop::Response;
use ashpd::zbus::{self, export::futures_core::Stream};
use ashpd::zvariant::{as_value, ObjectPath, OwnedObjectPath, Type, Value};
use crossbeam_channel::Sender;
use once_cell::sync::Lazy;
use serde::Deserialize;
use std::collections::HashMap;
use std::future::{poll_fn, Future};
use std::pin::pin;
use std::sync::Mutex;
use std::task::Poll;
use std::time::Duration;

const SHORTCUT_ID: &str = "push-to-talk";
const NORMAL_TIMEOUT: Duration = Duration::from_secs(5);
const CLOSE_TIMEOUT: Duration = Duration::from_millis(500);
const SETUP_ATTEMPTS: usize = 3;
const SETUP_RETRY_DELAY: Duration = Duration::from_secs(3);
static TRIGGER: Lazy<Mutex<Option<String>>> = Lazy::new(|| Mutex::new(None));
static HELD: Lazy<Mutex<Held>> = Lazy::new(|| Mutex::new(Held::default()));

pub fn trigger() -> Option<String> {
    TRIGGER.lock().unwrap().clone()
}

pub(super) fn set_watch_vk(vk: u32) {
    HELD.lock().unwrap().set_watch_vk(vk);
}

pub(super) fn start(watch_vk: u32, tx: Sender<HotkeyEvent>) {
    set_watch_vk(watch_vk);
    if let Err(error) = std::thread::Builder::new()
        .name("hlas-shortcuts".into())
        .spawn(move || {
            let result = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(runtime) => runtime.block_on(serve(watch_vk, &tx)),
                Err(_) => Err(Failure::Failed("runtime setup failed")),
            };
            // Also covers Closed, a vanished portal, a broken bus connection
            // and failures after binding. Never leave a held key behind.
            *TRIGGER.lock().unwrap() = None;
            if let Some(event) = HELD.lock().unwrap().release() {
                let _ = tx.send(event);
            }
            match result {
                Err(Failure::Unavailable) => {
                    log::info!("global shortcuts portal unavailable; use hlas --toggle");
                }
                Err(Failure::Denied) => {
                    log::info!(
                        "global shortcuts: binding refused or app ID rejected; use hlas --toggle"
                    );
                }
                Err(Failure::Failed(reason)) => {
                    log::warn!("global shortcuts: {reason}; use hlas --toggle");
                }
                Ok(()) => (),
            }
        })
    {
        log::warn!("global shortcuts: thread failed: {error}; use hlas --toggle");
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Failure {
    Unavailable,
    Denied,
    Failed(&'static str),
}

fn dbus_unavailable(error: &zbus::Error) -> bool {
    match error {
        zbus::Error::MethodError(name, ..) => matches!(
            name.as_str(),
            "org.freedesktop.DBus.Error.UnknownMethod"
                | "org.freedesktop.DBus.Error.UnknownInterface"
                | "org.freedesktop.DBus.Error.ServiceUnknown"
        ),
        zbus::Error::FDO(error) => matches!(
            error.as_ref(),
            zbus::fdo::Error::UnknownMethod(_)
                | zbus::fdo::Error::UnknownInterface(_)
                | zbus::fdo::Error::ServiceUnknown(_)
        ),
        _ => false,
    }
}

fn portal_error(error: ashpd::Error, stage: &'static str) -> Failure {
    match error {
        ashpd::Error::PortalNotFound(_) | ashpd::Error::RequiresVersion(_, _) => {
            Failure::Unavailable
        }
        ashpd::Error::Zbus(ref error)
        | ashpd::Error::Portal(ashpd::PortalError::ZBus(ref error))
            if dbus_unavailable(error) =>
        {
            Failure::Unavailable
        }
        ashpd::Error::Response(_)
        | ashpd::Error::InvalidAppID
        | ashpd::Error::Portal(ashpd::PortalError::Cancelled(_))
        | ashpd::Error::Portal(ashpd::PortalError::NotAllowed(_)) => Failure::Denied,
        _ => Failure::Failed(stage),
    }
}

async fn bounded<T>(
    stage: &'static str,
    work: impl Future<Output = ashpd::Result<T>>,
) -> Result<T, Failure> {
    tokio::time::timeout(NORMAL_TIMEOUT, work)
        .await
        .map_err(|_| Failure::Failed(stage))?
        .map_err(|error| portal_error(error, stage))
}

async fn retry_setup<T, F, Fut>(stage: &'static str, mut work: F) -> Result<T, Failure>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = ashpd::Result<T>>,
{
    for attempt in 1..=SETUP_ATTEMPTS {
        match bounded(stage, work()).await {
            Err(Failure::Failed(_)) if attempt < SETUP_ATTEMPTS => {
                log::debug!("global shortcuts: {stage}; retrying after startup delay ({attempt}/{SETUP_ATTEMPTS})");
                tokio::time::sleep(SETUP_RETRY_DELAY).await;
            }
            result => return result,
        }
    }
    unreachable!()
}

async fn serve(watch_vk: u32, tx: &Sender<HotkeyEvent>) -> Result<(), Failure> {
    let connection = retry_setup("connection setup failed or timed out", || async {
        zbus::Connection::session().await.map_err(Into::into)
    })
    .await?;
    let result = serve_connected(&connection, watch_vk, tx).await;
    // Disconnect our private bus client even if setup or binding failed. This
    // also closes its session without relying on a responsive Session.Close.
    let _ = tokio::time::timeout(CLOSE_TIMEOUT, connection.close()).await;
    result
}

async fn serve_connected(
    connection: &zbus::Connection,
    watch_vk: u32,
    tx: &Sender<HotkeyEvent>,
) -> Result<(), Failure> {
    let app_id: ashpd::AppID = "dev.hlas.Hlas".parse().map_err(|_| Failure::Denied)?;
    // This must precede every other portal operation on this connection.
    // Old portals lack Registry and can still infer the ID from our scope.
    if let Err(error) = retry_setup("app registration failed or timed out", || {
        ashpd::register_host_app_with_connection(connection.clone(), app_id.clone())
    })
    .await
    {
        match error {
            Failure::Unavailable => log::debug!(
                "global shortcuts: app registry unavailable; continuing with desktop app identification"
            ),
            _ => log::warn!(
                "global shortcuts: app registration failed; continuing with desktop app identification"
            ),
        }
    }
    let proxy = retry_setup("proxy or version setup failed or timed out", || async {
        let proxy = GlobalShortcuts::with_connection(connection.clone()).await?;
        // ashpd can substitute version 1 after a property error. Read it
        // explicitly so a slow portal's failure still gets retried.
        let version = proxy.get_property::<u32>("version").await?;
        if version < 1 {
            return Err(ashpd::Error::RequiresVersion(1, version));
        }
        Ok(proxy)
    })
    .await?;
    // Subscribe before creating/binding, so an early press or backend exit is
    // queued. One ordered stream is essential: independently polling ashpd's
    // receive_activated/receive_deactivated streams can reorder rapid edges.
    // Use ashpd's edge types and accept optional descriptions in ShortcutsChanged.
    let (signals, owners) = bounded("signal subscription failed or timed out", async {
        Ok((
            proxy.receive_all_signals().await?,
            proxy.receive_owner_changed().await?,
        ))
    })
    .await?;
    let session = bounded(
        "create session failed or timed out",
        proxy.create_session(Default::default()),
    )
    .await?;
    // Session's path getter is private in ashpd 0.13. Its public Serialize
    // implementation exposes exactly the D-Bus object path as a string.
    let path =
        serde_json::to_value(&session).map_err(|_| Failure::Failed("invalid session handle"))?;
    let path = path
        .as_str()
        .ok_or(Failure::Failed("invalid session handle"))?;
    let closed = bounded(
        "session subscription failed or timed out",
        session.receive_closed(),
    )
    .await?;
    let (mut closed, mut owners, mut disconnected) =
        (pin!(closed), pin!(owners), pin!(connection.closed()));
    let stop = poll_fn(|cx| {
        if disconnected.as_mut().poll(cx).is_ready() {
            return Poll::Ready(Failure::Failed("bus connection closed"));
        }
        if closed.as_mut().poll_next(cx).is_ready() {
            return Poll::Ready(Failure::Failed("session closed"));
        }
        if owners.as_mut().poll_next(cx).is_ready() {
            return Poll::Ready(Failure::Failed("portal service changed or disconnected"));
        }
        Poll::Pending
    });
    let work = async {
        let listed = bounded("list shortcuts failed or timed out", async {
            proxy
                .list_shortcuts(&session, Default::default())
                .await?
                .response()
        })
        .await;
        let existing = match listed {
            Ok(listed) => listed.shortcuts().iter().any(|s| s.id() == SHORTCUT_ID),
            Err(error) => {
                log::debug!("global shortcuts: {error:?}; continuing without restored shortcuts");
                false
            }
        };
        // Re-bind the stable ID even when restored. The desktop retains its
        // trigger; only a new binding gets our preferred key suggestion.
        let preferred = if existing {
            None
        } else {
            preferred_trigger(watch_vk)
        };
        let shortcuts =
            [NewShortcut::new(SHORTCUT_ID, "Hold to dictate").preferred_trigger(preferred)];
        // No timeout: GNOME's keyboard settings/consent can remain open while
        // the user chooses a key. Still race against Closed and disconnection.
        let bound = bind_shortcuts(&proxy, path, &shortcuts).await?;
        validate_binding(&bound)?;
        update_trigger(&bound);
        let mut signals = pin!(signals);
        loop {
            let message = poll_fn(|cx| signals.as_mut().poll_next(cx))
                .await
                .ok_or(Failure::Failed("portal signal stream ended"))?;
            let header = message.header();
            let event = match header.member().map(|name| name.as_str()) {
                Some("Activated") => {
                    let signal: Activated = message
                        .body()
                        .deserialize()
                        .map_err(|_| Failure::Failed("invalid activation signal"))?;
                    if !our_shortcut(signal.session_handle().as_str(), signal.shortcut_id(), path) {
                        continue;
                    }
                    HELD.lock().unwrap().activate()
                }
                Some("Deactivated") => {
                    let signal: Deactivated = message
                        .body()
                        .deserialize()
                        .map_err(|_| Failure::Failed("invalid deactivation signal"))?;
                    if !our_shortcut(signal.session_handle().as_str(), signal.shortcut_id(), path) {
                        continue;
                    }
                    HELD.lock().unwrap().release()
                }
                Some("ShortcutsChanged") => {
                    let (session, shortcuts): (OwnedObjectPath, Vec<Shortcut>) = message
                        .body()
                        .deserialize()
                        .map_err(|_| Failure::Failed("invalid shortcuts changed signal"))?;
                    if session.as_str() == path {
                        update_trigger(&shortcuts);
                    }
                    None
                }
                _ => None,
            };
            if let Some(event) = event {
                match event {
                    HotkeyEvent::Down => log::debug!("global shortcuts: activated"),
                    HotkeyEvent::Up => log::debug!("global shortcuts: deactivated"),
                    _ => unreachable!(),
                }
                if tx.send(event).is_err() {
                    return Ok(());
                }
            }
        }
    };
    let (mut work, mut stop) = (pin!(work), pin!(stop));
    poll_fn(|cx| {
        if let Poll::Ready(reason) = stop.as_mut().poll(cx) {
            return Poll::Ready(Err(reason));
        }
        work.as_mut().poll(cx)
    })
    .await
}

// ashpd 0.13 requires trigger_description, but desktops may omit it until a
// key is configured. Keep the same wire types with a default for that field.
#[derive(Debug, Deserialize, Type)]
#[zvariant(crate = "ashpd::zvariant")]
struct Shortcut(String, ShortcutInfo);

#[derive(Debug, Deserialize, Type)]
#[zvariant(signature = "dict", crate = "ashpd::zvariant")]
struct ShortcutInfo {
    #[serde(default, with = "as_value")]
    trigger_description: String,
}

#[derive(Debug, Deserialize, Type)]
#[zvariant(signature = "dict", crate = "ashpd::zvariant")]
struct BoundShortcuts {
    #[serde(default, with = "as_value")]
    shortcuts: Vec<Shortcut>,
}

async fn bind_shortcuts(
    proxy: &GlobalShortcuts,
    session: &str,
    shortcuts: &[NewShortcut],
) -> Result<Vec<Shortcut>, Failure> {
    let result: ashpd::Result<_> = async {
        // One bind per private connection, so this handle cannot collide with
        // another Hlas request or another client's request path.
        let handle = "hlas_push_to_talk";
        let sender = proxy
            .connection()
            .unique_name()
            .ok_or(ashpd::Error::NoResponse)?
            .trim_start_matches(':')
            .replace('.', "_");
        let request_path = format!("/org/freedesktop/portal/desktop/request/{sender}/{handle}");
        let request = zbus::Proxy::new(
            proxy.connection(),
            proxy.destination(),
            request_path.as_str(),
            "org.freedesktop.portal.Request",
        )
        .await?;
        // Subscribe first: the response can arrive before the method reply.
        let mut responses = pin!(request.receive_signal("Response").await?);
        let options = HashMap::from([("handle_token", Value::from(handle))]);
        let path: OwnedObjectPath = proxy
            .call(
                "BindShortcuts",
                &(ObjectPath::try_from(session)?, shortcuts, "", options),
            )
            .await
            .map_err(ashpd::PortalError::from)?;
        if path.as_str() != request_path {
            return Err(ashpd::Error::NoResponse);
        }
        let response = poll_fn(|cx| responses.as_mut().poll_next(cx))
            .await
            .ok_or(ashpd::Error::NoResponse)?;
        decode_binding(&response)
    }
    .await;
    result.map_err(|error| portal_error(error, "bind shortcuts failed"))
}

fn decode_binding(message: &zbus::Message) -> ashpd::Result<Vec<Shortcut>> {
    match message.body().deserialize::<Response<BoundShortcuts>>()? {
        Response::Ok(bound) => Ok(bound.shortcuts),
        Response::Err(error) => Err(error.into()),
    }
}

fn validate_binding(shortcuts: &[Shortcut]) -> Result<(), Failure> {
    if shortcuts.iter().any(|shortcut| shortcut.0 == SHORTCUT_ID) {
        Ok(())
    } else {
        Err(Failure::Denied)
    }
}

fn update_trigger(shortcuts: &[Shortcut]) {
    let trigger = shortcut_trigger(shortcuts);
    if let Some(trigger) = &trigger {
        log::info!("global shortcuts: bound push-to-talk to {trigger}");
    } else {
        log::info!("global shortcuts: bound push-to-talk (no trigger yet)");
    }
    *TRIGGER.lock().unwrap() = trigger;
}

fn shortcut_trigger(shortcuts: &[Shortcut]) -> Option<String> {
    shortcuts
        .iter()
        .find(|shortcut| shortcut.0 == SHORTCUT_ID)
        .map(|shortcut| shortcut.1.trigger_description.as_str())
        .filter(|trigger| !trigger.is_empty())
        .map(ToOwned::to_owned)
}

fn our_shortcut(session: &str, id: &str, ours: &str) -> bool {
    session == ours && id == SHORTCUT_ID
}

fn preferred_trigger(vk: u32) -> Option<&'static str> {
    match Key::from_vk(vk)? {
        Key::ScrollLock => Some("Scroll_Lock"),
        Key::Pause => Some("Pause"),
        Key::F13 => Some("F13"),
        Key::F14 => Some("F14"),
        Key::F15 => Some("F15"),
        Key::F16 => Some("F16"),
        Key::RightCtrl | Key::RightAlt | Key::RightShift => None,
    }
}

#[derive(Default)]
struct Held {
    is_down: bool,
}

impl Held {
    fn set_watch_vk(&mut self, _vk: u32) {
        // The desktop owns the binding. Config changes must preserve a hold
        // until its matching Deactivated, including a pending stop event.
    }

    fn activate(&mut self) -> Option<HotkeyEvent> {
        if self.is_down {
            return None;
        }
        self.is_down = true;
        Some(HotkeyEvent::Down)
    }

    fn release(&mut self) -> Option<HotkeyEvent> {
        if !self.is_down {
            return None;
        }
        self.is_down = false;
        Some(HotkeyEvent::Up)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn runtime() -> tokio::runtime::Runtime {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
    }

    #[test]
    fn setup_retries_transient_failures_and_stops_after_three_attempts() {
        runtime().block_on(async {
            let mut attempts = 0;
            let recovered = retry_setup("setup", || {
                attempts += 1;
                std::future::ready(if attempts < 3 {
                    Err(ashpd::Error::Portal(ashpd::PortalError::Failed(
                        String::new(),
                    )))
                } else {
                    Ok(())
                })
            })
            .await;
            assert_eq!(recovered, Ok(()));
            assert_eq!(attempts, 3);

            attempts = 0;
            let exhausted: Result<(), _> = retry_setup("setup", || {
                attempts += 1;
                std::future::ready(Err(ashpd::Error::NoResponse))
            })
            .await;
            assert_eq!(exhausted, Err(Failure::Failed("setup")));
            assert_eq!(attempts, 3);
        });
    }

    #[test]
    fn setup_does_not_retry_unavailable_or_denied_portals() {
        runtime().block_on(async {
            for unavailable in [true, false] {
                let mut attempts = 0;
                let result: Result<(), _> = retry_setup("setup", || {
                    attempts += 1;
                    std::future::ready(Err(if unavailable {
                        ashpd::Error::PortalNotFound(
                            "org.freedesktop.portal.GlobalShortcuts".try_into().unwrap(),
                        )
                    } else {
                        ashpd::Error::InvalidAppID
                    }))
                })
                .await;
                assert_eq!(
                    result,
                    Err(if unavailable {
                        Failure::Unavailable
                    } else {
                        Failure::Denied
                    })
                );
                assert_eq!(attempts, 1);
            }
        });
    }

    fn binding_response(id: &str, trigger: Option<&str>) -> zbus::Message {
        let mut info = HashMap::from([("description", Value::from("Hold to dictate"))]);
        if let Some(trigger) = trigger {
            info.insert("trigger_description", Value::from(trigger));
        }
        let results = HashMap::from([("shortcuts", Value::new(vec![(id, info)]))]);
        zbus::Message::signal("/request", "org.freedesktop.portal.Request", "Response")
            .unwrap()
            .build(&(0u32, results))
            .unwrap()
    }

    #[test]
    fn binding_accepts_empty_or_missing_trigger_but_requires_our_id() {
        for trigger in [Some("F13"), Some(""), None] {
            let bound = decode_binding(&binding_response(SHORTCUT_ID, trigger)).unwrap();
            assert_eq!(validate_binding(&bound), Ok(()));
            assert_eq!(
                shortcut_trigger(&bound),
                trigger.filter(|t| !t.is_empty()).map(str::to_owned)
            );
        }
        let other = decode_binding(&binding_response("other", Some("F13"))).unwrap();
        assert_eq!(validate_binding(&other), Err(Failure::Denied));
        assert_eq!(validate_binding(&[]), Err(Failure::Denied));
    }

    #[test]
    fn binding_response_preserves_denial() {
        for status in [1u32, 2] {
            let message =
                zbus::Message::signal("/request", "org.freedesktop.portal.Request", "Response")
                    .unwrap()
                    .build(&(status, HashMap::<&str, Value<'_>>::new()))
                    .unwrap();
            assert_eq!(
                portal_error(decode_binding(&message).unwrap_err(), "bind"),
                Failure::Denied
            );
        }
        for name in [
            "org.freedesktop.portal.Error.NotAllowed",
            "org.freedesktop.portal.Error.Cancelled",
        ] {
            let error = ashpd::PortalError::from(method_error(name));
            assert_eq!(portal_error(error.into(), "bind"), Failure::Denied);
        }
    }

    #[test]
    fn shortcuts_changed_accepts_a_missing_trigger_and_a_later_assignment() {
        for trigger in [None, Some("F16"), Some("")] {
            let mut info = HashMap::from([("description", Value::from("Hold to dictate"))]);
            if let Some(trigger) = trigger {
                info.insert("trigger_description", Value::from(trigger));
            }
            let message = zbus::Message::signal(
                "/org/freedesktop/portal/desktop",
                "org.freedesktop.portal.GlobalShortcuts",
                "ShortcutsChanged",
            )
            .unwrap()
            .build(&(
                ObjectPath::try_from("/ours").unwrap(),
                vec![(SHORTCUT_ID, info)],
            ))
            .unwrap();
            let (session, shortcuts): (OwnedObjectPath, Vec<Shortcut>) =
                message.body().deserialize().unwrap();
            assert_eq!(session.as_str(), "/ours");
            assert_eq!(
                shortcut_trigger(&shortcuts),
                trigger.filter(|t| !t.is_empty()).map(str::to_owned)
            );
        }
    }

    #[test]
    fn only_edges_are_forwarded() {
        let mut held = Held::default();
        assert_eq!(held.release(), None);
        for _ in 0..3 {
            assert_eq!(held.activate(), Some(HotkeyEvent::Down));
            assert_eq!(held.activate(), None);
            assert_eq!(held.activate(), None);
            assert_eq!(held.release(), Some(HotkeyEvent::Up));
            assert_eq!(held.release(), None);
        }
    }

    #[test]
    fn shutdown_releases_once_and_allows_a_new_press() {
        let mut held = Held::default();
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
        assert_eq!(held.release(), Some(HotkeyEvent::Up));
        assert_eq!(held.release(), None);
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
    }

    #[test]
    fn changing_or_reapplying_config_preserves_a_hold() {
        let mut held = Held::default();
        held.set_watch_vk(Key::RightCtrl.to_vk());
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
        held.set_watch_vk(Key::RightCtrl.to_vk());
        assert_eq!(held.activate(), None);
        held.set_watch_vk(Key::F13.to_vk());
        assert_eq!(held.activate(), None);
        assert_eq!(held.release(), Some(HotkeyEvent::Up));
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
        assert_eq!(held.release(), Some(HotkeyEvent::Up));
    }

    #[test]
    fn a_lost_release_recovers_on_the_next_release() {
        let mut held = Held::default();
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
        // Deactivated was lost. The next press is indistinguishable from a
        // repeat; its release still reaches PressTracker and stops the hold.
        assert_eq!(held.activate(), None);
        assert_eq!(held.release(), Some(HotkeyEvent::Up));
        assert_eq!(held.activate(), Some(HotkeyEvent::Down));
    }

    #[test]
    fn signals_must_match_both_session_and_shortcut() {
        assert!(our_shortcut("/ours", SHORTCUT_ID, "/ours"));
        assert!(!our_shortcut("/other", SHORTCUT_ID, "/ours"));
        assert!(!our_shortcut("/ours", "other", "/ours"));
    }

    #[test]
    fn trigger_description_tracks_rebinding_and_removal() {
        let shortcuts = |id: &str, trigger: &str| -> Vec<Shortcut> {
            let data = serde_json::json!([[id, {
                "description": ["s", "Hold to dictate"],
                "trigger_description": ["s", trigger]
            }]]);
            serde_json::from_str(&data.to_string()).unwrap()
        };
        assert_eq!(
            shortcut_trigger(&shortcuts(SHORTCUT_ID, "F13")),
            Some("F13".into())
        );
        assert_eq!(
            shortcut_trigger(&shortcuts(SHORTCUT_ID, "F16")),
            Some("F16".into())
        );
        assert_eq!(shortcut_trigger(&shortcuts("other", "F13")), None);
        assert_eq!(shortcut_trigger(&shortcuts(SHORTCUT_ID, "")), None);
        assert_eq!(shortcut_trigger(&[]), None);
    }

    #[test]
    fn preferred_triggers_are_only_unused_keys() {
        for (key, trigger) in [
            (Key::ScrollLock, "Scroll_Lock"),
            (Key::Pause, "Pause"),
            (Key::F13, "F13"),
            (Key::F14, "F14"),
            (Key::F15, "F15"),
            (Key::F16, "F16"),
        ] {
            assert_eq!(preferred_trigger(key.to_vk()), Some(trigger));
        }
        for key in [Key::RightCtrl, Key::RightAlt, Key::RightShift] {
            assert_eq!(preferred_trigger(key.to_vk()), None);
        }
        assert_eq!(preferred_trigger(0x1B), None); // Never suggest Escape.
        assert_eq!(preferred_trigger(0), None);
        assert_eq!(preferred_trigger(0x41), None);
    }

    #[test]
    fn unsupported_portal_and_denial_have_distinct_fallbacks() {
        for error in [
            zbus::fdo::Error::UnknownMethod(String::new()),
            zbus::fdo::Error::UnknownInterface(String::new()),
            zbus::fdo::Error::ServiceUnknown(String::new()),
        ] {
            assert_eq!(portal_error(error.into(), "setup"), Failure::Unavailable);
        }
        for name in [
            "org.freedesktop.DBus.Error.UnknownMethod",
            "org.freedesktop.DBus.Error.UnknownInterface",
            "org.freedesktop.DBus.Error.ServiceUnknown",
        ] {
            for wrapped in [false, true] {
                let error = method_error(name);
                assert!(
                    matches!(&error, zbus::Error::MethodError(actual, ..) if actual.as_str() == name)
                );
                let error = if wrapped {
                    ashpd::Error::Portal(ashpd::PortalError::ZBus(error))
                } else {
                    ashpd::Error::Zbus(error)
                };
                assert_eq!(portal_error(error, "setup"), Failure::Unavailable);
            }
        }
        assert_eq!(
            portal_error(
                ashpd::Error::PortalNotFound(
                    "org.freedesktop.portal.GlobalShortcuts".try_into().unwrap(),
                ),
                "setup",
            ),
            Failure::Unavailable
        );
        assert_eq!(
            portal_error(
                ashpd::Error::Response(ashpd::desktop::ResponseError::Cancelled),
                "bind"
            ),
            Failure::Denied
        );
        assert_eq!(
            portal_error(
                ashpd::Error::Response(ashpd::desktop::ResponseError::Other),
                "bind"
            ),
            Failure::Denied
        );
        assert_eq!(
            portal_error(
                ashpd::Error::Portal(ashpd::PortalError::NotAllowed(String::new())),
                "bind"
            ),
            Failure::Denied
        );
        assert_eq!(
            portal_error(ashpd::Error::InvalidAppID, "bind"),
            Failure::Denied
        );
    }

    fn method_error(name: &str) -> zbus::Error {
        let call = zbus::Message::method_call("/org/freedesktop/portal/desktop", "Register")
            .unwrap()
            .build(&())
            .unwrap();
        let reply = zbus::Message::error(&call.header(), name)
            .unwrap()
            .build(&"Portal error")
            .unwrap();
        zbus::Error::from(reply)
    }
}
