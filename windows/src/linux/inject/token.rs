//! Restore tokens are credentials. Never include a token or an I/O error
//! containing its value in logs; replace the file atomically with mode 0600.

use std::fs::{self, OpenOptions, Permissions};
use std::io::{self, Read, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

static NEXT_FILE: AtomicU64 = AtomicU64::new(0);
/// Bumped by `forget`. A session saves its rotated grant only while this is
/// still the value it started with, so a grant forgotten mid-session stays gone.
static FORGOTTEN: AtomicU64 = AtomicU64::new(0);
/// Serializes `forget` with `save_since`, so no save slips in between.
static WRITE: Mutex<()> = Mutex::new(());
const MAX_TOKEN_BYTES: u64 = 16 * 1024;

/// Where the Remote Desktop grant is kept: `portal-token` in the data folder.
pub(super) fn grant_path() -> Option<PathBuf> {
    crate::core::config::Config::dir()
        .ok()
        .map(|dir| dir.join("portal-token"))
}

/// Whether a grant is saved, so the tray can offer to forget it.
pub fn saved() -> bool {
    grant_path().is_some_and(|path| path.is_file())
}

/// Drops the saved grant: the next paste on Wayland asks for permission again.
pub fn forget() -> io::Result<()> {
    let _write = WRITE.lock().unwrap_or_else(|e| e.into_inner());
    FORGOTTEN.fetch_add(1, Ordering::SeqCst);
    match grant_path() {
        Some(path) => save(&path, None),
        None => Ok(()),
    }
}

/// The value a session records when it starts, for `save_since`.
pub(super) fn epoch() -> u64 {
    FORGOTTEN.load(Ordering::SeqCst)
}

/// `save`, but a new grant is dropped when `forget` ran after `epoch`.
/// Removing a grant always goes through.
pub(super) fn save_since(path: &Path, token: Option<&str>, epoch: u64) -> io::Result<()> {
    let _write = WRITE.lock().unwrap_or_else(|e| e.into_inner());
    if token.is_some() && FORGOTTEN.load(Ordering::SeqCst) != epoch {
        return Ok(());
    }
    save(path, token)
}

pub(super) fn read(path: &Path) -> Option<String> {
    let metadata = fs::symlink_metadata(path).ok()?;
    if !metadata.is_file() || metadata.permissions().mode() & 0o777 != 0o600 {
        return None;
    }
    let mut value = String::new();
    fs::File::open(path)
        .ok()?
        .take(MAX_TOKEN_BYTES + 1)
        .read_to_string(&mut value)
        .ok()?;
    if value.is_empty() || value.len() as u64 > MAX_TOKEN_BYTES {
        None
    } else {
        Some(value)
    }
}

pub(super) fn save(path: &Path, token: Option<&str>) -> io::Result<()> {
    let Some(token) = token else {
        return match fs::remove_file(path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            result => result,
        };
    };
    let parent = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(parent)?;
    let temporary = parent.join(format!(
        ".portal-token-{}-{}",
        std::process::id(),
        NEXT_FILE.fetch_add(1, Ordering::Relaxed)
    ));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temporary)?;
    let result = (|| {
        file.set_permissions(Permissions::from_mode(0o600))?;
        file.write_all(token.as_bytes())?;
        file.sync_all()?;
        fs::rename(&temporary, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_forgotten_grant_is_not_saved_again() {
        let dir = std::env::temp_dir().join(format!("hlas-token-epoch-{}", std::process::id()));
        let path = dir.join("portal-token");
        let started = epoch();
        save_since(&path, Some("grant"), started).unwrap();
        assert_eq!(read(&path).as_deref(), Some("grant"));
        // A session that started before a `forget` holds an older epoch. The
        // global is left alone: other tests save grants in parallel.
        let stale = started.wrapping_sub(1);
        save_since(&path, Some("rotated"), stale).unwrap();
        assert_eq!(read(&path).as_deref(), Some("grant"));
        save_since(&path, None, stale).unwrap();
        assert!(read(&path).is_none());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn token_rotation_is_private_and_does_not_follow_symlinks() {
        let dir = std::env::temp_dir().join(format!(
            "hlas-token-test-{}-{}",
            std::process::id(),
            NEXT_FILE.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&dir).unwrap();
        let path = dir.join("portal-token");
        let other = dir.join("other");
        fs::write(&other, "unchanged").unwrap();
        std::os::unix::fs::symlink(&other, &path).unwrap();
        assert!(read(&path).is_none());
        save(&path, Some("first")).unwrap();
        assert_eq!(fs::read_to_string(&other).unwrap(), "unchanged");
        assert_eq!(
            fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert_eq!(read(&path).as_deref(), Some("first"));
        save(&path, Some("rotated")).unwrap();
        assert_eq!(read(&path).as_deref(), Some("rotated"));
        fs::set_permissions(&path, Permissions::from_mode(0o644)).unwrap();
        assert!(read(&path).is_none());
        save(&path, None).unwrap();
        assert!(!path.exists());
        fs::remove_dir_all(dir).unwrap();
    }
}
