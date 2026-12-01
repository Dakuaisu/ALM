use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

/// Writes and syncs a private sibling file before publishing it. An interrupted write can only
/// leave an unreferenced stage; it cannot block a later writer or expose a partial final file.
pub(crate) fn save(path: &Path, bytes: &[u8], create_only: bool) -> io::Result<()> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let name = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
    let (stage, mut file) = loop {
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
    let written = file.write_all(bytes).and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| {
        if create_only {
            // Atomic publication without replacing an existing archive.
            fs::hard_link(&stage, path)
        } else {
            fs::rename(&stage, path)
        }
    });
    let _ = fs::remove_file(stage);
    result
}
