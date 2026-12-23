//! Startup and shutdown.

use super::{overlay, privacy, single_instance, tray, ui};
use crate::app::{cli, coordinator, engine, keystore, state};
use crate::core::config::Config;
use windows::Win32::System::Console::{AttachConsole, ATTACH_PARENT_PROCESS};

/// QA hooks, the Windows twin of macOS `HLAS_STEP`:
/// - `HLAS_STEP=N` opens the welcome tour at step N;
/// - `HLAS_SHOW=settings|history|result|meeting|pill-recording|pill-transcribing|pill-error`
///   opens one surface for screenshots;
/// - `HLAS_PAGE=N` picks the Settings page, 0 is Dictation.
fn qa_hooks() {
    if let Ok(step) = std::env::var("HLAS_STEP") {
        ui::send(ui::Command::OpenOnboarding(step.parse().unwrap_or(0)));
    }
    match std::env::var("HLAS_SHOW").as_deref() {
        Ok("settings") => ui::send(ui::Command::OpenSettings),
        Ok("history") => ui::send(ui::Command::OpenHistory),
        Ok("result") => ui::send(ui::Command::ShowResult {
            text:
                "Ahoj Evo, dneska proberu návrh, doplním podklady a večer ti to pošlu. Souhlasíš?"
                    .into(),
            original:
                "ahoj evo dneska proberu návrh doplním podklady a večer ti to pošlu souhlasíš"
                    .into(),
            message: "You switched applications. Your text is ready to copy.".into(),
        }),
        Ok("pill-recording") => {
            overlay::show(overlay::Pill::Recording { smart: false });
            std::thread::spawn(|| loop {
                let t = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_millis() as f32;
                overlay::set_level(0.25 + 0.25 * (t / 120.0).sin().abs());
                std::thread::sleep(std::time::Duration::from_millis(30));
            });
        }
        // With HLAS_FAKE_AUDIO a whole meeting runs by itself.
        Ok("meeting") => crate::app::meeting::start(),
        Ok("pill-transcribing") => overlay::show(overlay::Pill::Transcribing),
        Ok("pill-error") => overlay::show(overlay::Pill::Message {
            text: "Your Groq API key was rejected. Check it in Settings.".into(),
            error: true,
        }),
        _ => {}
    }
}

pub fn main() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    if cli::wants_cli(&args) {
        super::power::disable_throttling();
        // A GUI-subsystem exe has no console of its own; print to the caller's.
        unsafe {
            let _ = AttachConsole(ATTACH_PARENT_PROCESS);
        }
        return cli::run(&args);
    }

    // `hlas://activate?key=...` from the page shown after payment. Any web page
    // can open that link, so nothing changes until the user confirms here; the
    // key then goes into Credential Manager, which both instances read.
    let link_key = args
        .iter()
        .find_map(|a| crate::core::cloud::key_from_activation_url(a));
    let via_url = args.iter().any(|a| {
        a.trim()
            .get(..7)
            .is_some_and(|s| s.eq_ignore_ascii_case("hlas://"))
    });
    let activated = link_key.is_some_and(|key| {
        let Ok(stored) = keystore::read_key(keystore::HLAS_CLOUD) else {
            super::dialog::message(
                "Cannot read Credential Manager. Your licence was not changed.",
                false,
            );
            return false;
        };
        let cloud = Config::load().engine == crate::core::config::Engine::HlasCloud;
        match crate::core::cloud::activation_question(&key, stored.as_deref(), cloud) {
            None => true,
            Some(question) if super::dialog::message(&question, true) => {
                if keystore::set_key(keystore::HLAS_CLOUD, &key).is_err() {
                    super::dialog::message(
                        "Could not save your licence in Credential Manager.",
                        false,
                    );
                    return false;
                }
                true
            }
            Some(_) => {
                log::info!("Hlas Cloud activation link declined");
                false
            }
        }
    });

    // A URL handler is short-lived. The desktop process never inherits the URL,
    // even for invalid or declined links. Only a confirmed handler sets the flag.
    if via_url {
        let result = std::env::current_exe().and_then(|path| {
            let mut child = std::process::Command::new(path);
            if activated {
                child.env("HLAS_ACTIVATED", "1");
            }
            child.spawn()
        });
        if result.is_err() {
            super::dialog::message("Could not restart Hlas.", false);
            return 1;
        }
        return 0;
    }
    let activated = std::env::var("HLAS_ACTIVATED").as_deref() == Ok("1")
        && keystore::get_key(keystore::HLAS_CLOUD)
            .and_then(|k| crate::core::cloud::normalize_key(&k))
            .is_some();
    std::env::remove_var("HLAS_ACTIVATED");
    let Some(_instance) = single_instance::acquire() else {
        if activated {
            single_instance::signal_activated();
        } else {
            single_instance::signal_existing();
        }
        return 0;
    };
    crate::app::logging::init();
    log::info!("Hlas for Windows {} starting", env!("CARGO_PKG_VERSION"));
    super::power::disable_throttling();

    let config = Config::load();
    state::init(config.clone());
    engine::model::migrate_legacy();
    // Persist the migrated 0.1.0 config in its new home.
    state::update_config(|c| {
        if activated {
            c.engine = crate::core::config::Engine::HlasCloud;
        }
    });
    // Launch-at-login must point at this exe, wherever it was installed.
    if super::autostart::is_enabled() {
        let _ = super::autostart::set(true);
    }

    overlay::start();
    coordinator::start(config.hotkey_vk);
    crate::app::meeting::recover();
    ui::start();

    if config.has_onboarded && config.check_updates {
        crate::app::update::check_in_background(false);
    }
    let blocked = !privacy::mic_access().is_allowed();
    if !config.has_onboarded || blocked {
        ui::send(ui::Command::OpenOnboarding(if config.has_onboarded {
            1
        } else {
            0
        }));
    }
    if activated {
        log::info!("Hlas Cloud licence activated from link");
        ui::send(ui::Command::OpenSettings);
    }
    qa_hooks();

    let quit = tray::run();
    crate::app::meeting::shutdown();
    // Stops a running dictation, import or recovery process first, so none
    // outlives the app and locks hlas.exe for the installer.
    crate::app::coordinator::send(crate::app::coordinator::Event::Cancel);
    std::thread::sleep(std::time::Duration::from_millis(150));
    let code = match quit {
        Ok(()) => 0,
        Err(e) => {
            log::error!("tray failed: {e}");
            1
        }
    };
    engine::local::unload_now();
    log::info!("Hlas quit");
    code
}
