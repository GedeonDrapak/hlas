//! Startup: CLI mode, commands for a running instance (block 2A), or the
//! desktop app (blocks 2A and 2C).
//!
//! - `hlas` starts the desktop app, or asks a running one to show itself.
//! - `hlas --toggle` / `--cancel` / `--recover` / `--meeting` go to the running instance over its socket.
//!   With none running, `--toggle` starts the app and then starts dictating,
//!   so the first press of the desktop shortcut launches Hlas.
//! - `hlas --set-key <account>` reads a key from stdin (never argv, which
//!   lands in shell history and `ps`); `--clear-key <account>` removes it.
//! - `hlas hlas://activate?key=...` stores a Hlas Cloud licence. Any web
//!   page can open such a link, so it never switches the engine and never
//!   replaces a saved licence (see `activation`). A running instance only
//!   hears that a licence was saved. A process that becomes the instance
//!   re-executes itself without the link first, so the key does not stay in
//!   `/proc/<pid>/cmdline` (readable by every local user) for the session.

use super::overlay::{self, Pill, DESKTOP_ENTRY, NOTIFICATION_ICON};
use super::single_instance::{self, Command, Instance};
use super::{autostart, tray};
use crate::app::coordinator::{self, Event};
use crate::app::{cli, engine, keystore, logging, meeting, state};
use crate::core::config::{Config, Engine};
use crate::platform::ui::{self, Command as UiCommand};
use std::io::{IsTerminal, Read};
use std::path::Path;
use std::time::Duration;

/// Longest key accepted on stdin. Real keys are well under 200 bytes.
const MAX_KEY: usize = 4096;

pub fn main() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    #[cfg(feature = "vulkan")]
    if args.get(1).map(String::as_str) == Some("--probe-gpu") {
        use whisper_rs::whisper_rs_sys as sys;
        // The probe runs in its own short-lived process, without a model or user data.
        let available = unsafe {
            [
                sys::ggml_backend_dev_type_GGML_BACKEND_DEVICE_TYPE_GPU,
                sys::ggml_backend_dev_type_GGML_BACKEND_DEVICE_TYPE_IGPU,
            ]
            .iter()
            .any(|kind| !sys::ggml_backend_dev_by_type(*kind).is_null())
        };
        return i32::from(!available);
    }
    if cli::wants_cli(&args) {
        return cli::run(&args);
    }
    if has(&args, "--set-key") {
        return set_key(value(&args, "--set-key"));
    }
    if has(&args, "--clear-key") {
        return clear_key(value(&args, "--clear-key"));
    }
    // A typo must not start the whole desktop app instead.
    if let Some(unknown) = unknown_option(&args) {
        eprintln!("hlas: unknown option {unknown}, see --help");
        return 2;
    }

    // `hlas://activate?key=...` from the page shown after payment. The key
    // goes into the keyring, which both instances read.
    let link_key = args
        .iter()
        .find_map(|a| crate::core::cloud::key_from_activation_url(a));
    let mut activated = false;
    let mut refused = false;
    if let Some(key) = &link_key {
        // An unreadable keyring must not look like an empty one.
        let saved = match keystore::read_key(keystore::HLAS_CLOUD) {
            Ok(saved) => saved,
            Err(e) => {
                eprintln!("hlas: {}", store_error("read the Hlas Cloud licence", &e));
                return 1;
            }
        };
        match activation(saved.as_deref(), key) {
            Activation::Same => activated = true,
            Activation::Store => {
                if let Err(e) = keystore::set_key(keystore::HLAS_CLOUD, key) {
                    eprintln!("hlas: {}", store_error("store the Hlas Cloud licence", &e));
                    return 1;
                }
                activated = true;
            }
            Activation::Refuse => {
                eprintln!("hlas: {REFUSED}");
                notify_now(REFUSED);
                refused = true;
            }
        }
    }

    let request = if has(&args, "--toggle") {
        Some(Command::Toggle)
    } else if has(&args, "--cancel") {
        Some(Command::Cancel)
    } else if has(&args, "--recover") {
        Some(Command::Recover)
    } else if has(&args, "--meeting") {
        Some(Command::Meeting)
    } else {
        None
    };

    let instance = match single_instance::acquire() {
        Ok(Some(instance)) => instance,
        Ok(None) => {
            let command = match request {
                Some(command) => command,
                None if activated => Command::Activated,
                // The refusal was already shown; "already running" would only confuse.
                None if refused => return 0,
                None => Command::Show,
            };
            return match single_instance::send(command) {
                Ok(()) => 0,
                Err(e) => {
                    eprintln!("hlas: {e:#}");
                    1
                }
            };
        }
        Err(e) => {
            eprintln!("hlas: cannot check for a running Hlas: {e:#}");
            return 1;
        }
    };
    if matches!(request, Some(Command::Cancel | Command::Recover)) {
        // Recovery audio exists only in the running process, not on disk.
        let action = if request == Some(Command::Recover) {
            "recover"
        } else {
            "cancel"
        };
        eprintln!("hlas: Hlas is not running, nothing to {action}");
        return 0;
    }
    if args.iter().skip(1).any(|a| is_link(a)) {
        // The licence is in the keyring now (or was refused, already shown).
        // Linux cannot rewrite /proc/<pid>/cmdline, so start over without
        // the link. A trusted, mounted AppImage gets a fresh mount and releases
        // the old FUSE server's argv. With extract-and-run, the old runtime
        // keeps its original argv until Hlas exits.
        if activated {
            notify_now(activated_notice(Config::load().engine));
        }
        // Releases the lock and removes the socket, so the new image takes
        // them over. Another `hlas` that wins the lock meanwhile gets our
        // --toggle over its socket, as with any second start.
        drop(instance);
        return restart_without_link(&args);
    }
    run_desktop(instance, request)
}

/// An activation link on the command line. Broader than
/// `cloud::key_from_activation_url` (any `hlas://` argument, any case), so
/// everything that may carry a key is dropped and the restarted process
/// never restarts again.
fn is_link(arg: &str) -> bool {
    arg.trim()
        .get(..7)
        .is_some_and(|scheme| scheme.eq_ignore_ascii_case("hlas://"))
}

/// The arguments after the program name, without activation links.
fn without_link(args: &[String]) -> Vec<&String> {
    args.iter().skip(1).filter(|a| !is_link(a)).collect()
}

/// Whether the canonical APPDIR names a type2 runtime's FUSE mount.
fn is_appimage_mount(appdir: Option<&Path>) -> bool {
    use std::os::unix::ffi::OsStrExt;
    appdir
        .and_then(Path::file_name)
        .is_some_and(|name| name.as_bytes().starts_with(b".mount_"))
}

/// Replaces this process without activation links. A trusted, mounted AppImage
/// restarts from its disk file, closing inherited descriptors on exec to release
/// the old FUSE server and its argv. Otherwise re-executes the current binary
/// without changing descriptors. With extract-and-run, the old runtime keeps its
/// original argv while Hlas runs. Returns only on failure; descriptors stay open
/// if exec fails.
fn restart_without_link(args: &[String]) -> i32 {
    use std::os::unix::process::CommandExt;
    let error = match std::env::current_exe() {
        Ok(exe) => {
            let appdir = std::env::var_os("APPDIR");
            let appdir = appdir.as_deref().map(Path::new);
            let canonical_appdir = appdir.and_then(|dir| dir.canonicalize().ok());
            let image = autostart::appimage_file(
                std::env::var_os("APPIMAGE").as_deref().map(Path::new),
                appdir,
                &exe,
            )
            .filter(|_| is_appimage_mount(canonical_appdir.as_deref()));
            let target = match image {
                Some(image) if cloexec_inherited_fds().is_ok() => image,
                _ => exe,
            };
            let mut command = std::process::Command::new(target);
            if let Some(name) = args.first() {
                command.arg0(name);
            }
            command.args(without_link(args)).exec()
        }
        Err(e) => e,
    };
    eprintln!("hlas: cannot restart without the activation link: {error}");
    1
}

fn cloexec_inherited_fds() -> std::io::Result<()> {
    // Finish reading before changing flags, so a read error leaves the current
    // mount's keepalive intact across the fallback exec of current_exe().
    let entries = std::fs::read_dir("/proc/self/fd")?.collect::<std::io::Result<Vec<_>>>()?;
    for entry in entries {
        let Some(fd) = entry
            .file_name()
            .to_str()
            .and_then(|name| name.parse::<libc::c_int>().ok())
            .filter(|fd| *fd >= 3)
        else {
            continue;
        };
        // SAFETY: fcntl only changes descriptor flags. A descriptor that has
        // since closed is harmless; no descriptor is closed before exec.
        unsafe {
            let flags = libc::fcntl(fd, libc::F_GETFD);
            if flags >= 0 {
                libc::fcntl(fd, libc::F_SETFD, flags | libc::FD_CLOEXEC);
            }
        }
    }
    Ok(())
}

fn run_desktop(mut instance: Instance, request: Option<Command>) -> i32 {
    logging::init();
    log::info!("Hlas for Linux {} starting", env!("CARGO_PKG_VERSION"));

    let config = Config::load();
    state::init(config.clone());
    // No `engine::model::migrate_legacy` here: it moves the model out of the
    // Windows roaming profile, where 0.1.0 kept it. Linux never had that.
    autostart::migrate();
    // Repair missing autostart targets; preserve an existing working copy.
    if let Err(e) = autostart::refresh() {
        log::warn!("could not refresh launch at login: {e}");
    }

    overlay::start();
    coordinator::start(config.hotkey_vk);
    if !config.has_onboarded {
        ui::send(UiCommand::OpenOnboarding(0));
    }
    if config.has_onboarded && config.check_updates {
        crate::app::update::check_in_background(false);
    }
    // Queue the launching --toggle before the socket serves anything, so a
    // --cancel sent meanwhile lands after it instead of being dropped as idle.
    if request == Some(Command::Toggle) {
        coordinator::send(Event::Toggle);
    }
    // Before a new recording: it looks for unfinished files.
    meeting::recover();
    if request == Some(Command::Meeting) {
        meeting::start();
    }
    if let Err(e) = instance.serve(on_command) {
        log::error!("{e:#}, --toggle will not reach this instance");
    }

    match tray::run() {
        Ok(()) => {}
        Err(e) => {
            // No D-Bus session or no tray service at all. Dictation still
            // works from the shortcut, so keep running until SIGTERM or
            // SIGINT, whose default action ends the process. The lock goes
            // with it; the next start replaces the socket file.
            tray::mark_offline();
            log::warn!("no tray ({e:#}), running without one until SIGTERM or SIGINT");
            loop {
                std::thread::park();
            }
        }
    }
    engine::local::unload_now();
    log::info!("Hlas quit");
    drop(instance);
    0
}

/// What the instance does with a command from another `hlas` process.
fn on_command(command: Command) {
    match command {
        Command::Toggle => coordinator::send(Event::Toggle),
        Command::Recover => coordinator::send(Event::RecoverLocal),
        // Another local process can ask, but the question on screen decides.
        Command::Meeting => meeting::toggle(),
        Command::Cancel => {
            coordinator::send(Event::Cancel);
            // The download notice offers hlas --cancel too, also when no
            // tray host shows the menu.
            tray::cancel_download();
        }
        Command::Show => {
            let view = if state::config().has_onboarded {
                UiCommand::OpenSettings
            } else {
                UiCommand::OpenOnboarding(0)
            };
            if !ui::send(view) {
                notify("Hlas is already running.");
            }
        }
        // Says only that a link stored a licence; it changes no setting, so
        // another local process gains nothing by sending it.
        Command::Activated => {
            log::info!("Hlas Cloud licence saved from link");
            notify(activated_notice(state::config().engine));
        }
    }
}

/// What an activation link may do with the licence it carries. The answer
/// depends only on the keyring, not on the engine: a running instance may
/// hold a newer engine than config.json, and the link must not race it.
#[derive(Debug, PartialEq, Eq)]
enum Activation {
    /// No licence saved yet: store the link's.
    Store,
    /// The link carries the licence already saved.
    Same,
    /// Another licence is saved: a link must not swap it silently.
    Refuse,
}

fn activation(saved: Option<&str>, link: &str) -> Activation {
    match saved {
        None => Activation::Store,
        Some(saved) if saved == link => Activation::Same,
        Some(_) => Activation::Refuse,
    }
}

const REFUSED: &str = "Another Hlas Cloud licence is already saved, so the link changed nothing. \
                       To replace it, run hlas --set-key hlascloud.";

/// The engine stays as the user chose it: a link from any web page must not
/// move dictation from this PC to the cloud.
fn activated_notice(engine: Engine) -> &'static str {
    if engine == Engine::HlasCloud {
        "Hlas Cloud is active."
    } else {
        "Hlas Cloud licence saved. To use it, choose Hlas Cloud on the Engine page in Settings."
    }
}

/// A notification from this short-lived process, before or without the
/// desktop app's notification thread.
fn notify_now(text: &str) {
    let shown = notify_rust::Notification::new()
        .appname("Hlas")
        .summary("Hlas")
        .body(&overlay::escape_markup(text))
        .icon(NOTIFICATION_ICON)
        .hint(notify_rust::Hint::DesktopEntry(DESKTOP_ENTRY.into()))
        .show();
    if let Err(e) = shown {
        log::warn!("notification failed: {e}");
    }
}

fn notify(text: &str) {
    overlay::show_for(
        Pill::Message {
            text: text.into(),
            error: false,
        },
        Duration::from_secs(4),
    );
}

/// The first argument that looks like an option the desktop start does not
/// know. Other arguments (an activation link) pass.
fn unknown_option(args: &[String]) -> Option<&str> {
    args.iter().skip(1).map(String::as_str).find(|a| {
        a.starts_with('-') && !matches!(*a, "--toggle" | "--cancel" | "--recover" | "--meeting")
    })
}

fn has(args: &[String], flag: &str) -> bool {
    args.iter().any(|a| a == flag)
}

fn value(args: &[String], flag: &str) -> Option<String> {
    args.iter()
        .position(|a| a == flag)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

const ACCOUNTS: &str = "groq, openai, gemini, elevenlabs or hlascloud";

fn account(name: &str) -> Option<&'static str> {
    match name {
        "groq" => Some(keystore::GROQ),
        "openai" => Some(keystore::OPENAI),
        "gemini" => Some(keystore::GEMINI),
        "elevenlabs" => Some(keystore::ELEVENLABS),
        "hlascloud" => Some(keystore::HLAS_CLOUD),
        _ => None,
    }
}

/// `hlas --set-key <account>`: the key comes on stdin, trimmed.
fn set_key(name: Option<String>) -> i32 {
    let name = name.unwrap_or_default();
    let Some(account) = account(&name) else {
        eprintln!("hlas: --set-key needs an account: {ACCOUNTS}");
        return 2;
    };
    let mut stdin = std::io::stdin();
    if stdin.is_terminal() {
        eprintln!("Paste the {name} key, then press Enter and Ctrl+D:");
    }
    let mut raw = String::new();
    if let Err(e) = (&mut stdin)
        .take(MAX_KEY as u64 + 1)
        .read_to_string(&mut raw)
    {
        eprintln!("hlas: cannot read the key from stdin: {e}");
        return 1;
    }
    if raw.len() > MAX_KEY {
        eprintln!("hlas: that is too long for a key, nothing was stored");
        return 2;
    }
    let mut key = raw.trim().to_string();
    if key.is_empty() {
        eprintln!(
            "hlas: no key on stdin, nothing was stored (to remove a key use --clear-key {name})"
        );
        return 2;
    }
    if account == keystore::HLAS_CLOUD {
        match crate::core::cloud::normalize_key(&key) {
            Some(normalized) => key = normalized,
            None => {
                eprintln!(
                    "hlas: that does not look like a Hlas Cloud licence key, nothing was stored"
                );
                return 2;
            }
        }
    }
    match keystore::set_key(account, &key) {
        Ok(()) => {
            eprintln!("hlas: {name} key stored in the Secret Service");
            0
        }
        Err(e) => {
            eprintln!(
                "hlas: {}",
                store_error(&format!("store the {name} key"), &e)
            );
            1
        }
    }
}

/// `hlas --clear-key <account>`. A key that was not there is not an error.
fn clear_key(name: Option<String>) -> i32 {
    let name = name.unwrap_or_default();
    let Some(account) = account(&name) else {
        eprintln!("hlas: --clear-key needs an account: {ACCOUNTS}");
        return 2;
    };
    match keystore::delete_key(account) {
        Ok(()) => {
            eprintln!("hlas: {name} key removed");
            0
        }
        Err(e) => {
            eprintln!(
                "hlas: {}",
                store_error(&format!("remove the {name} key"), &e)
            );
            1
        }
    }
}

/// A Secret Service failure in words a user can act on.
fn store_error(what: &str, e: &anyhow::Error) -> String {
    match e.downcast_ref::<keyring::Error>() {
        Some(keyring::Error::NoStorageAccess(_) | keyring::Error::PlatformFailure(_)) => format!(
            "cannot {what}: the Secret Service (GNOME Keyring or KWallet) is not available or \
             is locked. Run hlas inside your desktop session and unlock the keyring. ({e})"
        ),
        _ => format!("cannot {what}: {e}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn appimage_mount_accepts_fuse_appdir() {
        assert!(is_appimage_mount(Some(Path::new("/tmp/.mount_Hlas-abc"))));
    }

    #[test]
    fn appimage_mount_rejects_extracted_appdir() {
        assert!(!is_appimage_mount(Some(Path::new(
            "/tmp/.mount_parent/appimage_extracted_123"
        ))));
    }

    #[test]
    fn appimage_mount_rejects_missing_appdir() {
        assert!(!is_appimage_mount(None));
    }

    #[test]
    fn a_link_never_replaces_a_saved_licence() {
        assert_eq!(activation(None, "A"), Activation::Store);
        assert_eq!(activation(Some("A"), "A"), Activation::Same);
        assert_eq!(activation(Some("B"), "A"), Activation::Refuse);
    }

    #[test]
    fn a_link_never_switches_the_engine() {
        assert_eq!(activated_notice(Engine::HlasCloud), "Hlas Cloud is active.");
        for engine in Engine::ALL.into_iter().filter(|e| *e != Engine::HlasCloud) {
            assert_eq!(activated_notice(engine), "Hlas Cloud licence saved. To use it, choose Hlas Cloud on the Engine page in Settings.");
        }
    }

    #[test]
    fn accounts_map_to_keystore_entries() {
        assert_eq!(account("groq"), Some(keystore::GROQ));
        assert_eq!(account("openai"), Some(keystore::OPENAI));
        assert_eq!(account("gemini"), Some(keystore::GEMINI));
        assert_eq!(account("elevenlabs"), Some(keystore::ELEVENLABS));
        assert_eq!(account("hlascloud"), Some(keystore::HLAS_CLOUD));
        assert_eq!(account("Groq"), None);
        assert_eq!(account(""), None);
    }

    #[test]
    fn missing_account_is_a_usage_error() {
        assert_eq!(set_key(None), 2);
        assert_eq!(set_key(Some("soniox".into())), 2);
        assert_eq!(clear_key(None), 2);
    }

    #[test]
    fn flag_values() {
        let args: Vec<String> = ["hlas", "--set-key", "groq"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        assert!(has(&args, "--set-key"));
        assert!(!has(&args, "--toggle"));
        assert_eq!(value(&args, "--set-key").as_deref(), Some("groq"));
        assert_eq!(value(&args, "groq"), None);
    }

    #[test]
    fn unknown_options_are_refused() {
        let args = |list: &[&str]| -> Vec<String> {
            std::iter::once("hlas")
                .chain(list.iter().copied())
                .map(String::from)
                .collect()
        };
        assert_eq!(unknown_option(&args(&[])), None);
        assert_eq!(unknown_option(&args(&["--toggle"])), None);
        assert_eq!(unknown_option(&args(&["--cancel"])), None);
        assert_eq!(unknown_option(&args(&["--recover"])), None);
        assert_eq!(unknown_option(&args(&["hlas://activate?key=x"])), None);
        assert_eq!(unknown_option(&args(&["--togle"])), Some("--togle"));
        assert_eq!(unknown_option(&args(&["-t"])), Some("-t"));
        for option in ["--appimage", "--appimage-extract", "--appimage-offset=1"] {
            assert_eq!(
                unknown_option(&args(&["hlas://activate?key=x", "--toggle", option])),
                Some(option)
            );
        }
    }

    #[test]
    fn a_restart_drops_every_activation_link() {
        let link = "hlas://activate?key=hlas_ABCDE-FGH12-34567-89ABC-DEFGH";
        assert!(crate::core::cloud::key_from_activation_url(link).is_some());
        for arg in [
            link,
            " hlas://activate?key=x",
            "HLAS://activate?key=hlas_ABCDE-FGH12-34567-89ABC-DEFGH",
            "hlas://other",
        ] {
            assert!(is_link(arg), "{arg}");
        }
        for arg in [
            "hlas",
            "--toggle",
            "hlas:",
            "",
            "https://hlas.dev/?x=hlas://",
        ] {
            assert!(!is_link(arg), "{arg}");
        }
        let args: Vec<String> = ["/usr/bin/hlas", link, "--toggle", "HLAS://activate?key=y"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let rest = without_link(&args);
        assert_eq!(rest, ["--toggle"]);
        // The restarted process sees no link, so it does not restart again.
        assert!(!rest.iter().any(|a| is_link(a)));
        assert_eq!(unknown_option(&args), None);
    }

    #[test]
    fn store_errors_name_the_secret_service() {
        let e = anyhow::Error::from(keyring::Error::NoStorageAccess("no D-Bus".into()));
        let text = store_error("store the groq key", &e);
        assert!(text.contains("Secret Service"), "{text}");
        assert!(!text.contains('\u{2014}') && !text.contains('\u{2013}'));
    }
}
