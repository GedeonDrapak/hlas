//! Launch at login through `~/.config/autostart/` (block 2C), the XDG
//! Autostart way that GNOME, KDE and the other desktops follow.

use anyhow::{Context, Result};
use std::os::unix::{ffi::OsStrExt, fs::MetadataExt};
use std::path::{Path, PathBuf};

const FILE_NAME: &str = "hlas.desktop";

fn entry_path() -> Result<PathBuf> {
    // `dirs` honours $XDG_CONFIG_HOME.
    Ok(dirs::config_dir()
        .context("no config directory")?
        .join("autostart")
        .join(FILE_NAME))
}

pub fn is_enabled() -> bool {
    entry_path()
        .and_then(|p| Ok(std::fs::read_to_string(p)?))
        .map(|text| entry_enabled(&text))
        .unwrap_or(false)
}

pub fn set(enabled: bool) -> Result<()> {
    let path = entry_path()?;
    if !enabled {
        return match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                Err(e).with_context(|| format!("removing {}", path.display()))
            }
            _ => Ok(()),
        };
    }
    let exe = executable()?;
    write_entry(&path, &exe)
}

pub(super) fn executable() -> Result<PathBuf> {
    select_executable(
        std::env::var_os("APPIMAGE").as_deref().map(Path::new),
        std::env::var_os("APPDIR").as_deref().map(Path::new),
        std::env::current_exe().context("own executable path")?,
    )
}

fn trusted(path: &Path) -> bool {
    let (Ok(real), Ok(file), Ok(process)) = (
        path.canonicalize(),
        std::fs::symlink_metadata(path),
        std::fs::metadata("/proc/self"),
    ) else {
        return false;
    };
    // Intermediate symlinks are not checked individually. TOCTOU until login is
    // acceptable: the file and every folder above it belong to us or root and
    // no other user can write to them, so only we or root can change them.
    let (uid, gid) = (process.uid(), process.gid());
    let ours = |m: &std::fs::Metadata| only_user_can_write(m.mode(), m.uid(), m.gid(), uid, gid);
    file.is_file()
        && ours(&file)
        && [path, real.as_path()].into_iter().all(|route| {
            route.is_absolute()
                && !route.as_os_str().as_bytes().ends_with(b" (deleted)")
                && !route
                    .components()
                    .any(|c| c.as_os_str().as_bytes().starts_with(b".mount_"))
                && route
                    .ancestors()
                    .skip(1)
                    .all(|dir| std::fs::metadata(dir).is_ok_and(|m| m.is_dir() && ours(&m)))
        })
}

/// Whether only user `uid` (primary group `gid`) or root can change a file or
/// folder with this owner, group and mode. The owner of a folder can always
/// swap what is in it, so the owner must be us or root. Group write is safe
/// only for our own private group (the user-private-group convention behind
/// umask 002, where the group id equals the user id); a shared group such as
/// `users` or `staff` lets its other members replace the file.
fn only_user_can_write(mode: u32, owner: u32, group: u32, uid: u32, gid: u32) -> bool {
    (owner == 0 || owner == uid)
        && mode & 0o002 == 0
        && (mode & 0o020 == 0 || (group == gid && gid == uid))
}

pub(super) fn appimage_file(
    image: Option<&Path>,
    appdir: Option<&Path>,
    exe: &Path,
) -> Option<PathBuf> {
    let image = image?;
    let dir = appdir
        .filter(|dir| dir.is_absolute())?
        .canonicalize()
        .ok()?;
    (exe.starts_with(dir) && trusted(image)).then(|| image.to_path_buf())
}

fn select_executable(image: Option<&Path>, appdir: Option<&Path>, exe: PathBuf) -> Result<PathBuf> {
    if let Some(image) = appimage_file(image, appdir, &exe) {
        return Ok(image);
    }
    if (exe == Path::new("/usr/lib/hlas/hlas-cpu") || exe == Path::new("/usr/lib/hlas/hlas-vulkan"))
        && trusted(Path::new("/usr/bin/hlas"))
    {
        return Ok(PathBuf::from("/usr/bin/hlas"));
    }
    if trusted(&exe) {
        return Ok(exe);
    }
    anyhow::bail!(
        "Launch at login needs Hlas installed from the .deb, or the AppImage file kept in a folder of yours that no other user or shared group can write to"
    )
}

/// Keep an existing target; repair only an enabled entry whose target is missing.
pub fn refresh() -> Result<()> {
    if std::fs::read_to_string(entry_path()?).is_ok_and(|text| needs_refresh(&text)) {
        set(true)?;
    }
    Ok(())
}

fn needs_refresh(text: &str) -> bool {
    entry_enabled(text) && entry_target(text).is_some_and(|path| !path.exists())
}

fn write_entry(path: &Path, exe: &Path) -> Result<()> {
    let text = entry(exe)?;
    let dir = path.parent().context("autostart directory")?;
    std::fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
    // Write and rename, so a crash never leaves a half-written entry.
    let tmp = dir.join(format!(".{FILE_NAME}.tmp"));
    std::fs::write(&tmp, text).with_context(|| format!("writing {}", tmp.display()))?;
    std::fs::rename(&tmp, path).with_context(|| format!("writing {}", path.display()))?;
    Ok(())
}

fn entry(exe: &Path) -> Result<String> {
    let exe = exe
        .to_str()
        .context("the executable path is not valid UTF-8")?;
    Ok(format!(
        "[Desktop Entry]\n\
         Type=Application\n\
         Name=Hlas\n\
         Comment=Dictation from a keyboard shortcut\n\
         Exec={}\n\
         X-Hlas-Path={}\n\
         Icon=hlas\n\
         Terminal=false\n\
         X-GNOME-Autostart-enabled=true\n",
        exec_value(&[exe]),
        escape_value(exe)
    ))
}

/// Builds an `Exec=` value per the Desktop Entry Specification: an argument
/// with reserved characters is double-quoted, and inside the quotes `"`, `` ` ``,
/// `$` and `\` get a backslash. Then the string-value escapes apply on top
/// (`\` becomes `\\`, so a literal backslash ends up as four), and `%` is
/// doubled so it is never read as a field code.
fn exec_value(args: &[&str]) -> String {
    args.iter()
        .map(|a| escape_value(&quote_arg(a)).replace('%', "%%"))
        .collect::<Vec<_>>()
        .join(" ")
}

// X-Hlas-Path needs only string escapes, not the Exec quoting/field-code grammar.
fn entry_target(text: &str) -> Option<PathBuf> {
    let value = text
        .lines()
        .skip_while(|line| *line != "[Desktop Entry]")
        .skip(1)
        .take_while(|line| !line.starts_with('['))
        .find_map(|line| line.strip_prefix("X-Hlas-Path="))?;
    let mut path = String::new();
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        path.push(if c == '\\' {
            match chars.next()? {
                '\\' => '\\',
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                _ => return None,
            }
        } else {
            c
        });
    }
    let path = PathBuf::from(path);
    path.is_absolute().then_some(path)
}

fn quote_arg(arg: &str) -> String {
    const RESERVED: &[char] = &[
        ' ', '\t', '\n', '"', '\'', '\\', '>', '<', '~', '|', '&', ';', '$', '*', '?', '#', '(',
        ')', '`',
    ];
    if !arg.is_empty() && !arg.contains(RESERVED) {
        return arg.to_string();
    }
    let mut out = String::with_capacity(arg.len() + 2);
    out.push('"');
    for c in arg.chars() {
        if matches!(c, '"' | '`' | '$' | '\\') {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('"');
    out
}

/// The general escapes for values of type string.
fn escape_value(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for c in value.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '\r' => out.push_str("\\r"),
            _ => out.push(c),
        }
    }
    out
}

/// An entry counts as on unless it hides itself or switches GNOME autostart off.
fn entry_enabled(text: &str) -> bool {
    let mut in_entry = false;
    let mut seen_entry = false;
    for line in text.lines().map(str::trim) {
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
            seen_entry |= in_entry;
            continue;
        }
        if !in_entry {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        match (key.trim(), value.trim()) {
            ("Hidden", "true") | ("X-GNOME-Autostart-enabled", "false") => return false,
            _ => {}
        }
    }
    seen_entry
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs::{symlink, PermissionsExt};
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicUsize = AtomicUsize::new(0);
            let path = std::env::temp_dir().join(format!(
                "hlas-autostart-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&path).unwrap();
            // Not group-writable whatever the umask, so a shared primary
            // group does not make every fixture untrusted.
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            fs::remove_dir_all(&self.0).unwrap();
        }
    }

    #[test]
    fn appimage_selection_requires_a_trusted_file_and_its_own_mount() {
        let tmp = TempDir::new();
        let image = tmp.0.join("Hlas.AppImage");
        let untrusted = tmp.0.join("writable.AppImage");
        let mount = tmp.0.join(".mount_X");
        let alias = tmp.0.join("appdir-link");
        fs::write(&image, b"hlas").unwrap();
        fs::set_permissions(&image, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(&untrusted, b"hlas").unwrap();
        fs::set_permissions(&untrusted, fs::Permissions::from_mode(0o757)).unwrap();
        fs::create_dir(&mount).unwrap();
        symlink(&mount, &alias).unwrap();
        let exe = mount.join("usr/bin/hlas");
        let installed = tmp.0.join("usr/bin/hlas");
        // As in the autostart fixtures, acceptance needs a private TMPDIR.
        let process = fs::metadata("/proc/self").unwrap();
        let safe_base = tmp.0.ancestors().all(|p| {
            let m = fs::metadata(p).unwrap();
            only_user_can_write(m.mode(), m.uid(), m.gid(), process.uid(), process.gid())
        });
        let image_arg = Some(image.as_path());
        let appdir = Some(mount.as_path());
        for (name, image_arg, appdir, binary, accepted) in [
            ("AppImage", image_arg, appdir, &exe, true),
            (
                "canonical APPDIR",
                image_arg,
                Some(alias.as_path()),
                &exe,
                true,
            ),
            ("inherited APPIMAGE", image_arg, appdir, &installed, false),
            ("deb", None, None, &installed, false),
            ("untrusted", Some(untrusted.as_path()), appdir, &exe, false),
            ("missing APPDIR", image_arg, None, &exe, false),
            (
                "relative APPDIR",
                image_arg,
                Some(Path::new("relative")),
                &exe,
                false,
            ),
        ] {
            assert_eq!(
                appimage_file(image_arg, appdir, binary),
                (accepted && safe_base).then(|| image.clone()),
                "{name}"
            );
        }
    }

    #[test]
    fn trust_and_selection_use_real_files() {
        let tmp = TempDir::new();
        let process = fs::metadata("/proc/self").unwrap();
        let (uid, gid) = (process.uid(), process.gid());
        // A shared temp ancestor makes even the safe fixtures untrusted. Use a
        // private TMPDIR to exercise acceptance as well as rejection.
        let safe_base = tmp.0.ancestors().all(|p| {
            let m = fs::metadata(p).unwrap();
            only_user_can_write(m.mode(), m.uid(), m.gid(), uid, gid)
        });
        // Group write passes only for our private group (uid == gid). CI
        // runners often have another primary group; then it is refused.
        let private_group = uid == gid;
        for (dir, mode, name, file_mode, group_write, allowed) in [
            ("home", 0o755, "hlas", 0o755, false, true),
            ("usr/bin", 0o755, "hlas", 0o755, false, true),
            (
                "home/Applications",
                0o775,
                "Hlas.AppImage",
                0o775,
                true,
                true,
            ),
            ("group-file", 0o755, "hlas", 0o775, true, true),
            ("shared", 0o1777, "hlas", 0o755, false, false),
            (".mount_X", 0o755, "hlas", 0o755, false, false),
            ("deleted", 0o755, "hlas (deleted)", 0o755, false, false),
            ("writable", 0o755, "hlas", 0o757, false, false),
        ] {
            let parent = tmp.0.join(dir);
            fs::create_dir_all(&parent).unwrap();
            // Folders create_dir_all made on the way follow the umask.
            for between in parent.ancestors().skip(1) {
                if between == tmp.0 {
                    break;
                }
                fs::set_permissions(between, fs::Permissions::from_mode(0o755)).unwrap();
            }
            fs::set_permissions(&parent, fs::Permissions::from_mode(mode)).unwrap();
            let exe = parent.join(name);
            fs::write(&exe, b"hlas").unwrap();
            fs::set_permissions(&exe, fs::Permissions::from_mode(file_mode)).unwrap();
            let expected = allowed && safe_base && (!group_write || private_group);
            assert_eq!(trusted(&exe), expected, "{dir}/{name}");
            assert_eq!(select_executable(None, None, exe.clone()).is_ok(), expected);
        }
        let installed = tmp.0.join("usr/bin/hlas");
        let image = tmp.0.join("home/Applications/Hlas.AppImage");
        let mount = tmp.0.join(".mount_X");
        let alias = tmp.0.join("appdir-link");
        symlink(&mount, &alias).unwrap();
        for appdir in [None, Some(mount.as_path()), Some(alias.as_path())] {
            let result = select_executable(Some(&image), appdir, installed.clone());
            if safe_base {
                assert_eq!(result.unwrap(), installed); // Ignore inherited APPIMAGE.
            } else {
                assert!(result.is_err());
            }
        }
        let result = select_executable(Some(&image), Some(&alias), mount.join("hlas"));
        if safe_base && private_group {
            assert_eq!(result.unwrap(), image); // APPDIR must be canonicalized first.
        } else {
            assert!(result.is_err());
        }
        for (target, name) in [("shared", "shared-link"), (".mount_X", "mount-link")] {
            let link = tmp.0.join(name);
            symlink(tmp.0.join(target), &link).unwrap();
            assert!(!trusted(&link.join("hlas")));
        }
        let link = tmp.0.join("image-link");
        symlink(&image, &link).unwrap();
        assert!(!trusted(&link));
        assert!(!trusted(&tmp.0));
        assert!(!trusted(Path::new("relative/hlas")));
        assert!(select_executable(None, None, "relative/hlas".into()).is_err());
    }

    #[test]
    fn only_we_or_root_may_be_able_to_write() {
        const ME: u32 = 1000;
        const OTHER: u32 = 1001;
        // (mode, owner, group, my primary group, trusted)
        for (mode, owner, group, gid, trusted) in [
            (0o755, ME, ME, ME, true),
            (0o755, 0, 0, ME, true),
            (0o700, ME, OTHER, ME, true),
            // Another user's folder: they can swap the file in it.
            (0o755, OTHER, OTHER, ME, false),
            (0o700, OTHER, ME, ME, false),
            // World-writable, sticky or not.
            (0o757, ME, ME, ME, false),
            (0o1777, 0, 0, ME, false),
            // Group write: only our own private group.
            (0o775, ME, ME, ME, true),
            (0o2775, ME, ME, ME, true),
            (0o775, ME, OTHER, ME, false),
            (0o2775, 0, 50, ME, false),   // /usr/local as root:staff
            (0o775, ME, 100, 100, false), // primary group `users`, shared
            (0o755, ME, 100, 100, true),
        ] {
            assert_eq!(
                only_user_can_write(mode, owner, group, ME, gid),
                trusted,
                "mode {mode:o} owner {owner} group {group} gid {gid}"
            );
        }
    }

    #[test]
    fn written_entry_round_trips_and_repairs_only_missing_enabled_targets() {
        let tmp = TempDir::new();
        let path = tmp.0.join("autostart").join(FILE_NAME);
        for name in [
            "Hlas.AppImage",
            "řeč 100%",
            "a\tb\nc\rd",
            r#"a"b$c`d\e\n'f"#,
        ] {
            let exe = tmp.0.join(name);
            fs::write(&exe, b"hlas").unwrap();
            write_entry(&path, &exe).unwrap();
            let text = fs::read_to_string(&path).unwrap();
            assert_eq!(entry_target(&text), Some(exe.clone()));
            assert!(!needs_refresh(&text));
            fs::remove_file(exe).unwrap();
            assert!(needs_refresh(&text));
            for disabled in ["Hidden=true\n", "X-GNOME-Autostart-enabled=false\n"] {
                assert!(!needs_refresh(&(text.clone() + disabled)));
            }
        }
        for text in [
            "",
            "[Desktop Entry]\nExec=/missing\n",
            "[Other]\nX-Hlas-Path=/missing\n",
            "[Desktop Entry]\nX-Hlas-Path=relative\n",
            "[Desktop Entry]\nX-Hlas-Path=/bad\\x\n",
        ] {
            assert!(!needs_refresh(text));
        }
        assert!(!path.with_file_name(format!(".{FILE_NAME}.tmp")).exists());
    }

    #[test]
    fn plain_path_is_not_quoted() {
        assert_eq!(exec_value(&["/usr/bin/hlas"]), "/usr/bin/hlas");
    }

    #[test]
    fn spaces_are_quoted() {
        assert_eq!(
            exec_value(&["/home/u/My Apps/hlas"]),
            r#""/home/u/My Apps/hlas""#
        );
    }

    #[test]
    fn quoting_escapes_then_string_escapes() {
        // " $ ` get one backslash inside the quotes; that backslash is then
        // doubled by the string escapes.
        assert_eq!(exec_value(&[r#"/a"b"#]), r#""/a\\"b""#);
        assert_eq!(exec_value(&["/a$b"]), r#""/a\\$b""#);
        assert_eq!(exec_value(&["/a`b"]), r#""/a\\`b""#);
        // A literal backslash needs four.
        assert_eq!(exec_value(&[r"/a\b"]), r#""/a\\\\b""#);
    }

    #[test]
    fn percent_is_doubled() {
        assert_eq!(exec_value(&["/opt/100%/hlas"]), "/opt/100%%/hlas");
        assert_eq!(exec_value(&["/opt/a b%/hlas"]), r#""/opt/a b%%/hlas""#);
    }

    #[test]
    fn other_reserved_characters_are_quoted() {
        for c in ['\'', '>', '<', '~', '|', '&', ';', '*', '?', '#', '(', ')'] {
            let arg = format!("/x{c}y");
            assert_eq!(exec_value(&[&arg]), format!("\"{arg}\""), "{c}");
        }
        assert_eq!(exec_value(&["/a\tb"]), r#""/a\tb""#);
        assert_eq!(exec_value(&["/a", "b c"]), r#"/a "b c""#);
    }

    #[test]
    fn written_entry_is_enabled() {
        let text = entry(Path::new("/home/u/.local/bin/hlas")).unwrap();
        assert!(text.contains("\nExec=/home/u/.local/bin/hlas\n"));
        assert!(text.contains("\nX-GNOME-Autostart-enabled=true\n"));
        assert!(entry_enabled(&text));
    }

    #[test]
    fn hidden_or_switched_off_entries_are_off() {
        assert!(!entry_enabled("[Desktop Entry]\nExec=hlas\nHidden=true\n"));
        assert!(!entry_enabled(
            "[Desktop Entry]\nExec=hlas\nX-GNOME-Autostart-enabled=false\n"
        ));
        assert!(!entry_enabled(""));
        assert!(entry_enabled(
            "[Desktop Entry]\nExec=hlas\n[Desktop Action x]\nHidden=true\n"
        ));
    }
}
