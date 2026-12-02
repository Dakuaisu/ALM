use std::fs;
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Barrier};

use super::{save, save_with};

struct Scratch(PathBuf);

impl Scratch {
    fn new() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let path = std::env::temp_dir().join(format!(
            "alm-atomic-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[test]
fn persistent_empty_lock_is_reused_for_both_modes() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    save(&path, b"first", true).unwrap();
    let lock = dir.0.join(".alm-atomic.lock");
    assert_eq!(fs::read(&lock).unwrap(), b"");
    save(&path, b"second", false).unwrap();
    assert_eq!(fs::read(&lock).unwrap(), b"");
    assert_eq!(fs::read(path).unwrap(), b"second");
}

#[test]
fn concurrent_creators_publish_one_complete_value() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    let barrier = Arc::new(Barrier::new(8));
    let results = std::thread::scope(|scope| {
        let mut threads = Vec::new();
        for byte in 0..8_u8 {
            let barrier = Arc::clone(&barrier);
            let path = &path;
            threads.push(scope.spawn(move || {
                let data = vec![byte; 8192];
                barrier.wait();
                (byte, save(path, &data, true))
            }));
        }
        threads
            .into_iter()
            .map(|t| t.join().unwrap())
            .collect::<Vec<_>>()
    });
    let winners: Vec<_> = results
        .iter()
        .filter(|(_, result)| result.is_ok())
        .collect();
    assert_eq!(winners.len(), 1);
    assert!(
        results
            .iter()
            .filter_map(|(_, r)| r.as_ref().err())
            .all(|e| e.kind() == io::ErrorKind::AlreadyExists)
    );
    assert_eq!(fs::read(path).unwrap(), vec![winners[0].0; 8192]);
}

#[test]
fn create_only_preserves_existing_target() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    fs::write(&path, b"original").unwrap();
    assert_eq!(
        save(&path, b"new", true).unwrap_err().kind(),
        io::ErrorKind::AlreadyExists
    );
    assert_eq!(fs::read(path).unwrap(), b"original");
}

#[cfg(unix)]
#[test]
fn create_only_preserves_dangling_symlink() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    std::os::unix::fs::symlink("missing", &path).unwrap();
    assert_eq!(
        save(&path, b"new", true).unwrap_err().kind(),
        io::ErrorKind::AlreadyExists
    );
    assert_eq!(fs::read_link(path).unwrap(), PathBuf::from("missing"));
}

#[test]
fn publication_implementation_does_not_use_hard_links() {
    let source = include_str!("atomic_file.rs");
    assert!(!source.contains(concat!("fs::hard", "_link")));
}

#[test]
fn interrupted_stage_preserves_original_and_releases_lock() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    fs::write(&path, b"original").unwrap();
    let result = save_with(&path, false, |file| {
        file.write_all(b"partial")?;
        Err(io::ErrorKind::Interrupted.into())
    });
    assert_eq!(result.unwrap_err().kind(), io::ErrorKind::Interrupted);
    assert_eq!(fs::read(&path).unwrap(), b"original");
    assert!(!fs::read_dir(&dir.0).unwrap().any(|entry| {
        entry
            .unwrap()
            .file_name()
            .to_string_lossy()
            .contains(".stage-")
    }));
    save(&path, b"complete", false).unwrap();
    assert_eq!(fs::read(path).unwrap(), b"complete");
}

#[test]
fn interrupted_create_never_publishes_partial_data() {
    let dir = Scratch::new();
    let path = dir.0.join("archive");
    let result = save_with(&path, true, |file| {
        file.write_all(b"partial")?;
        Err(io::ErrorKind::Interrupted.into())
    });
    assert_eq!(result.unwrap_err().kind(), io::ErrorKind::Interrupted);
    assert_eq!(
        fs::symlink_metadata(&path).unwrap_err().kind(),
        io::ErrorKind::NotFound
    );
    save(&path, b"complete", true).unwrap();
    assert_eq!(fs::read(path).unwrap(), b"complete");
}

#[test]
fn both_modes_hold_the_directory_lock_while_staging() {
    for create_only in [true, false] {
        let dir = Scratch::new();
        let path = dir.0.join("archive");
        save_with(&path, create_only, |file| {
            let other = fs::OpenOptions::new()
                .read(true)
                .write(true)
                .open(dir.0.join(".alm-atomic.lock"))?;
            assert!(other.try_lock().is_err());
            file.write_all(b"complete")
        })
        .unwrap();
    }
}

#[test]
fn lock_file_cannot_be_a_destination() {
    let dir = Scratch::new();
    let path = dir.0.join(".alm-atomic.lock");
    assert_eq!(
        save(&path, b"data", false).unwrap_err().kind(),
        io::ErrorKind::InvalidInput
    );
}
