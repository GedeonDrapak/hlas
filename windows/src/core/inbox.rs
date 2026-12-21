//! An opt-in local recording inbox. Only complete, stable recordings are read.
//! No recursion, symlinks, cloud calls, history or automatic deletion.
use anyhow::Result;
use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

const MIN_AGE: Duration = Duration::from_secs(16);

type Stamp = (u64, SystemTime);
#[derive(Default)]
pub struct Inbox {
    seen: HashMap<PathBuf, (Stamp, bool)>,
}

fn stamp(path: &Path) -> Option<Stamp> {
    let m = path.symlink_metadata().ok()?;
    if !m.is_file() || m.len() == 0 {
        return None;
    }
    Some((m.len(), m.modified().ok()?))
}

fn publish(out: &Path, text: &str) -> Result<()> {
    anyhow::ensure!(!text.trim().is_empty(), "No speech detected");
    let tmp = out.with_extension(format!("txt.{}.part", std::process::id()));
    let mut file =
        super::config::open_private(fs::OpenOptions::new().create_new(true).write(true), &tmp)?;
    let result = (|| {
        file.write_all(text.as_bytes())?;
        file.sync_all()?;
        drop(file);
        // link is atomic and never replaces an existing transcript.
        fs::hard_link(&tmp, out)
    })();
    let _ = fs::remove_file(tmp);
    result?;
    Ok(())
}

impl Inbox {
    pub fn scan(
        &mut self,
        dir: &Path,
        transcribe: impl FnMut(&Path) -> Result<String>,
    ) -> Result<()> {
        self.scan_at(dir, SystemTime::now(), transcribe)
    }

    fn scan_at(
        &mut self,
        dir: &Path,
        now: SystemTime,
        mut transcribe: impl FnMut(&Path) -> Result<String>,
    ) -> Result<()> {
        let mut next = HashMap::new();
        for entry in fs::read_dir(dir)? {
            let path = entry?.path();
            if path
                .file_name()
                .is_none_or(|n| n.to_string_lossy().starts_with('.'))
            {
                continue;
            }
            let ext = path
                .extension()
                .unwrap_or_default()
                .to_string_lossy()
                .to_ascii_lowercase();
            if !matches!(
                ext.as_str(),
                "m4a" | "aac" | "wav" | "mp3" | "ogg" | "flac" | "mp4"
            ) {
                continue;
            }
            let mut out = path.as_os_str().to_os_string();
            out.push(".txt");
            let out = PathBuf::from(out);
            if out.symlink_metadata().is_ok() {
                continue;
            }
            let Some(current) = stamp(&path) else {
                continue;
            };
            let mut attempted = false;
            if let Some((old, done)) = self.seen.get(&path) {
                if *old == current && now.duration_since(current.1).unwrap_or_default() >= MIN_AGE {
                    attempted = true;
                    if !done {
                        let result = transcribe(&path).and_then(|text| {
                            anyhow::ensure!(
                                stamp(&path) == Some(current),
                                "File changed during transcription"
                            );
                            publish(&out, &text)
                        });
                        if let Err(e) = result {
                            eprintln!("{}: {e}", path.display());
                        }
                    }
                }
            }
            next.insert(path, (current, attempted));
        }
        self.seen = next;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn waits_for_stable_files_and_never_replaces_text() {
        let dir = std::env::temp_dir().join(format!("hlas-inbox-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let audio = dir.join("talk.m4a");
        let text = dir.join("talk.m4a.txt");
        fs::write(&audio, "a").unwrap();
        fs::write(dir.join(".incomplete.wav"), "x").unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&audio, dir.join("symlink.wav")).unwrap();
        let mut inbox = Inbox::default();
        inbox.scan(&dir, |_| panic!()).unwrap();
        fs::write(&audio, "abc").unwrap();
        inbox.scan(&dir, |_| panic!()).unwrap();
        let modified = stamp(&audio).unwrap().1;
        inbox
            .scan_at(&dir, modified + Duration::from_secs(15), |_| {
                panic!("still too new")
            })
            .unwrap();
        inbox
            .scan_at(&dir, modified + MIN_AGE, |p| {
                assert_eq!(p, audio);
                Ok("česky".into())
            })
            .unwrap();
        assert_eq!(fs::read_to_string(&text).unwrap(), "česky");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(text.metadata().unwrap().permissions().mode() & 0o777, 0o600);
        }
        assert!(publish(&text, "replacement").is_err());
        inbox.scan(&dir, |_| panic!()).unwrap();
        fs::remove_dir_all(dir).unwrap();
    }
}
