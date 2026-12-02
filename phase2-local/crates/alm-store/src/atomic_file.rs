use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

#[cfg(test)]
#[path = "atomic_file_tests.rs"]
mod tests;

const LOCK_NAME: &str = ".alm-atomic.lock";

/// Serializes cooperating app writers in this directory, then syncs a private sibling and
/// publishes it by rename. External writers that ignore the advisory lock are not protected.
/// The empty lock file must remain in place: unlinking it would split writers across inodes.
/// A crash may leave an unreferenced stage, but never a blocking lock or partial final file.
pub(crate) fn save(path: &Path, bytes: &[u8], create_only: bool) -> io::Result<()> {
    save_with(path, create_only, |file| file.write_all(bytes))
}

fn save_with(
    path: &Path,
    create_only: bool,
    write: impl FnOnce(&mut File) -> io::Result<()>,
) -> io::Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let name = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
    if name == LOCK_NAME {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let lock = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(parent.join(LOCK_NAME))?;
    lock.lock()?;
    if create_only {
        match fs::symlink_metadata(path) {
            Ok(_) => return Err(io::ErrorKind::AlreadyExists.into()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => (),
            Err(error) => return Err(error),
        }
    }
    let (stage, file) = loop {
        let mut staged_name = name.to_os_string();
        staged_name.push(format!(
            ".stage-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let stage = path.with_file_name(staged_name);
        match OpenOptions::new().write(true).create_new(true).open(&stage) {
            Ok(file) => break (stage, file),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => (),
            Err(error) => return Err(error),
        }
    };
    let mut stage = Stage {
        path: stage,
        armed: true,
    };
    let mut file = file;
    let written = write(&mut file).and_then(|()| file.sync_all());
    drop(file);
    written?;
    fs::rename(&stage.path, path)?;
    stage.armed = false;
    #[cfg(any(
        target_os = "linux",
        target_os = "android",
        target_os = "macos",
        target_os = "ios",
        target_os = "freebsd"
    ))]
    File::open(parent)?.sync_all()?;
    Ok(())
}

struct Stage {
    path: PathBuf,
    armed: bool,
}

impl Drop for Stage {
    fn drop(&mut self) {
        if self.armed {
            let _ = fs::remove_file(&self.path);
        }
    }
}
