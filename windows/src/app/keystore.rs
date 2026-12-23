//! API keys via `keyring`: Windows Credential Manager or the Linux Secret
//! Service (GNOME Keyring, KWallet). Keys never touch config.json or the log.

use anyhow::Result;
use keyring::Entry;

const SERVICE: &str = "com.gedeon.hlas";
pub const GROQ: &str = "groq-api-key";
pub const OPENAI: &str = "openai-api-key";
pub const GEMINI: &str = "gemini-api-key";
pub const ELEVENLABS: &str = "elevenlabs-api-key";
/// Hlas Cloud licence key (not an API key, but just as secret).
pub const HLAS_CLOUD: &str = "hlascloud-license";

fn entry(account: &str) -> Result<Entry> {
    Ok(Entry::new(SERVICE, account)?)
}

pub fn set_key(account: &str, secret: &str) -> Result<()> {
    entry(account)?.set_password(secret)?;
    Ok(())
}

pub fn get_key(account: &str) -> Option<String> {
    // A store that cannot be reached (e.g. no Secret Service in an SSH
    // session on Linux) is not the same as a missing key: say so.
    read_key(account).unwrap_or_else(|e| store_unavailable(account, &e))
}

/// Like `get_key`, but an unreachable store is an error instead of `None`,
/// for callers that must not mistake it for a missing key.
pub fn read_key(account: &str) -> Result<Option<String>> {
    match entry(account)?.get_password() {
        Ok(k) => Ok(Some(k.trim().to_string()).filter(|k| !k.is_empty())),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn store_unavailable(account: &str, e: &dyn std::fmt::Display) -> Option<String> {
    log::warn!("credential store read failed for {account}: {e}");
    #[cfg(target_os = "linux")]
    eprintln!("hlas: cannot read {account} from the Secret Service: {e}");
    None
}

pub fn has_key(account: &str) -> bool {
    get_key(account).is_some()
}

/// Deletes a key. Deleting a missing key is not an error; an unreachable
/// store is (`hlas --clear-key` reports it).
pub fn delete_key(account: &str) -> Result<()> {
    match entry(account)?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(e) => Err(e.into()),
    }
}
