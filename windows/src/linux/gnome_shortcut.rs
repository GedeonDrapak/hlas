//! On GNOME, create the custom keyboard shortcut that runs `hlas --toggle`,
//! instead of sending the user to Settings with a command to paste. Only
//! after the user clicks the button. Other custom shortcuts are kept.

use anyhow::{bail, Context, Result};
use std::process::Command;

const SCHEMA: &str = "org.gnome.settings-daemon.plugins.media-keys";
const ITEM: &str = "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding";
const PATH: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/hlas/";
/// Free in a default GNOME. Super+H hides a window, Super+Space switches input.
pub const BINDING: &str = "<Control><Super>h";
pub const LABEL: &str = "Ctrl+Super+H";

pub fn available() -> bool {
    std::env::var("XDG_CURRENT_DESKTOP").is_ok_and(|d| d.contains("GNOME"))
        && gsettings(&["writable", SCHEMA, "custom-keybindings"]).is_ok_and(|s| s.trim() == "true")
}

pub fn create(command: &str) -> Result<()> {
    let current = gsettings(&["get", SCHEMA, "custom-keybindings"])?;
    let list = with_hlas(&current).context("Unexpected GNOME shortcut list")?;
    let item = format!("{ITEM}:{PATH}");
    gsettings(&["set", &item, "name", &gvariant("Hlas dictation")])?;
    gsettings(&["set", &item, "command", &gvariant(command)])?;
    gsettings(&["set", &item, "binding", &gvariant(BINDING)])?;
    gsettings(&["set", SCHEMA, "custom-keybindings", &list])?;
    Ok(())
}

/// gsettings parses its value as GVariant text. A shell-quoted command such
/// as `'/opt/Hlas.AppImage' --toggle` must be one quoted string, not parsed.
fn gvariant(text: &str) -> String {
    format!("'{}'", text.replace('\\', "\\\\").replace('\'', "\\'"))
}

/// Adds the Hlas entry to a GVariant string list like `['/a/', '/b/']` or `@as []`.
fn with_hlas(current: &str) -> Option<String> {
    let body = current.trim().trim_start_matches("@as").trim();
    let inner = body.strip_prefix('[')?.strip_suffix(']')?;
    let mut paths: Vec<String> = inner
        .split(',')
        .map(|p| p.trim().trim_matches('\'').to_string())
        .filter(|p| !p.is_empty())
        .collect();
    if paths.iter().any(|p| p.contains('\'') || p.contains('\\')) {
        return None;
    }
    if !paths.iter().any(|p| p == PATH) {
        paths.push(PATH.to_string());
    }
    let quoted: Vec<String> = paths.iter().map(|p| format!("'{p}'")).collect();
    Some(format!("[{}]", quoted.join(", ")))
}

fn gsettings(args: &[&str]) -> Result<String> {
    let out = Command::new("gsettings").args(args).output()?;
    if !out.status.success() {
        bail!(
            "gsettings failed: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn keeps_existing_shortcuts_and_adds_hlas_once() {
        assert_eq!(with_hlas("@as []\n").unwrap(), format!("['{PATH}']"));
        let other = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/";
        let both = with_hlas(&format!("['{other}']")).unwrap();
        assert_eq!(both, format!("['{other}', '{PATH}']"));
        assert_eq!(with_hlas(&both).unwrap(), both);
        assert!(with_hlas("garbage").is_none());
        assert_eq!(gvariant("'/a b'\\x --toggle"), "'\\'/a b\\'\\\\x --toggle'");
    }
}
