use std::fs;
use std::sync::Mutex;

use tauri_plugin_dialog::FilePath;

use super::share;
use crate::{
    Trial, billing_tests::day, ipc::State, outputs::platform::ShareOutput, screen_tests::Root,
};

fn owner(root: &Root) -> Trial {
    Trial::open(&root.0, Some(day())).unwrap()
}

#[test]
fn listing_contains_only_regular_named_files_from_the_current_account() {
    let root = Root::new("backup-list-accounts");
    let mut trial = owner(&root);
    let first = trial.backup_create().unwrap();
    fs::write(root.0.join("backups/older.json"), b"unattributed").unwrap();
    assert!(!trial.backups().iter().any(|(name, _)| name == "older.json"));
    let directory = trial.backup_dir();
    fs::write(directory.join(".hidden.json"), b"hidden").unwrap();
    fs::write(directory.join("not-json.txt"), b"other").unwrap();
    fs::create_dir(directory.join("directory.json")).unwrap();

    trial.switch_account("trial-b").unwrap();

    assert!(trial.backups().is_empty());
    assert!(share::file(&trial, &first).is_err());
}

#[test]
fn listing_excludes_hidden_files_and_directories() {
    let root = Root::new("backup-list-files");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    fs::write(trial.backup_dir().join(".hidden.json"), b"hidden").unwrap();
    fs::create_dir(trial.backup_dir().join("directory.json")).unwrap();

    let listed = trial.backups();

    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].0, name);
}

#[cfg(unix)]
#[test]
fn listing_and_share_reject_symbolic_links() {
    let root = Root::new("backup-list-symlink");
    let mut trial = owner(&root);
    trial.backup_create().unwrap();
    let external = root.0.join("external.json");
    fs::write(&external, b"private").unwrap();
    std::os::unix::fs::symlink(&external, trial.backup_dir().join("link.json")).unwrap();

    assert!(!trial.backups().iter().any(|(name, _)| name == "link.json"));
    assert!(share::file(&trial, "link.json").is_err());
    assert!(trial.backup_restore("link.json").is_err());
}

#[test]
fn web_share_returns_the_listed_json_bytes_without_an_output_copy() {
    let root = Root::new("backup-share-bytes");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let original = fs::read(trial.backup_dir().join(&name)).unwrap();

    let file = share::file(&trial, &name).unwrap();

    assert_eq!(file.name, name);
    assert_eq!(file.mime, "application/json");
    assert_eq!(file.bytes, original);
    assert!(!trial.outputs.join(name).exists());
}

#[test]
fn share_rejects_unlisted_or_unsafe_names_and_non_owner_sessions() {
    let root = Root::new("backup-share-denied");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    for invalid in ["../shop.json", ".hidden.json", "missing.json", "file.txt"] {
        assert!(share::file(&trial, invalid).is_err(), "{invalid}");
    }
    trial.owner = false;
    assert!(trial.backups().is_empty());
    assert!(share::file(&trial, &name).is_err());
    trial.owner = true;
    trial.revoked = true;
    assert!(trial.backups().is_empty());
    assert!(share::file(&trial, &name).is_err());
    trial.revoked = false;
    trial.rest_config = Some(crate::dev_authority::RestConfig {
        url: String::new(),
        auth: String::new(),
        apikey: String::new(),
    });
    assert!(trial.backups().is_empty());
    assert!(share::file(&trial, &name).is_err());
}

#[test]
fn backup_share_is_classified_as_owner_only_backup_access() {
    use crate::session_policy::{Access, classify};
    use alm_core::permissions::Capability;

    assert_eq!(
        classify("backup_share"),
        Some(Access::Gate(Capability::Backup))
    );
}

#[test]
fn an_unlisted_backup_never_opens_the_save_dialog() {
    let root = Root::new("backup-share-unlisted");
    let state = Mutex::new(owner(&root));
    let access = State::for_test(&state, "backup_share").unwrap();
    let mut opened = false;

    let result = share::save_with(&access, "missing.json", |_| {
        opened = true;
        None
    });

    assert!(result.is_err());
    assert!(!opened);
}

#[test]
fn cancelling_the_save_dialog_writes_nothing_and_leaves_trial_unlocked() {
    let root = Root::new("backup-share-cancel");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let output = trial.outputs.join(&name);
    let state = Mutex::new(trial);
    let access = State::for_test(&state, "backup_share").unwrap();

    let result = share::save_with(&access, &name, |_| {
        drop(
            state
                .try_lock()
                .expect("dialog must not hold the trial lock"),
        );
        None
    })
    .unwrap();

    assert!(result.is_none());
    assert!(!output.exists());
}

#[test]
fn desktop_save_writes_original_bytes_only_to_the_chosen_path() {
    let root = Root::new("backup-share-save");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let original = fs::read(trial.backup_dir().join(&name)).unwrap();
    let output = trial.outputs.join(&name);
    let external = Root::new("backup-external-destination");
    let destination = external.0.join("chosen-backup.json");
    let state = Mutex::new(trial);
    let access = State::for_test(&state, "backup_share").unwrap();

    let result = share::save_with(&access, &name, |_| {
        Some(FilePath::Path(destination.clone()))
    })
    .unwrap();

    let Some(ShareOutput::Saved(saved)) = result else {
        panic!("expected the chosen save path")
    };
    assert_eq!(saved, destination.display().to_string());
    assert_eq!(fs::read(destination).unwrap(), original);
    assert!(!output.exists());
}

#[test]
fn account_change_while_saving_prevents_export() {
    let root = Root::new("backup-share-switch");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let destination = root.0.join("must-not-save.json");
    let state = Mutex::new(trial);
    let access = State::for_test(&state, "backup_share").unwrap();

    let result = share::save_with(&access, &name, |_| {
        state.lock().unwrap().switch_account("trial-b").unwrap();
        Some(FilePath::Path(destination.clone()))
    });

    assert!(result.is_err());
    assert!(!destination.exists());
}

#[test]
fn role_change_while_saving_prevents_export() {
    let root = Root::new("backup-share-downgrade");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let destination = root.0.join("must-not-save.json");
    let state = Mutex::new(trial);
    let access = State::for_test(&state, "backup_share").unwrap();

    let result = share::save_with(&access, &name, |_| {
        state.lock().unwrap().owner = false;
        Some(FilePath::Path(destination.clone()))
    });

    assert!(result.is_err());
    assert!(!destination.exists());
}

#[test]
fn a_backup_removed_while_saving_is_not_exported() {
    let root = Root::new("backup-share-removed");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let source = trial.backup_dir().join(&name);
    let destination = root.0.join("must-not-save.json");
    let state = Mutex::new(trial);
    let access = State::for_test(&state, "backup_share").unwrap();

    let result = share::save_with(&access, &name, |_| {
        fs::remove_file(&source).unwrap();
        Some(FilePath::Path(destination.clone()))
    });

    assert!(result.is_err());
    assert!(!destination.exists());
}

#[test]
fn invalid_picked_archive_does_not_change_shop_or_create_a_restored_copy() {
    let root = Root::new("backup-picked-invalid");
    let mut trial = owner(&root);
    let source = root.0.join("bad.json");
    fs::write(&source, b"not an archive").unwrap();
    let name = trial.file_copy_in("backup", &source).unwrap();
    let before = fs::read(root.0.join("shop.json")).unwrap();

    assert!(trial.backup_restore(&name).is_err());

    assert_eq!(fs::read(root.0.join("shop.json")).unwrap(), before);
    assert!(!root.0.join("restored/bad-restored-1.json").exists());
}

#[test]
fn picked_backup_restores_from_a_fresh_copy() {
    let root = Root::new("backup-picked-valid");
    let mut trial = owner(&root);
    let name = trial.backup_create().unwrap();
    let external = root.0.join("chosen.json");
    fs::copy(trial.backup_dir().join(name), &external).unwrap();
    let picked = trial.file_copy_in("backup", &external).unwrap();

    trial.backup_restore(&picked).unwrap();

    assert_eq!(trial.restored.as_ref().unwrap().0, picked);
    assert!(root.0.join("restored/chosen-restored-1.json").is_file());
}

#[test]
fn backup_view_offers_share_for_each_listed_file() {
    let html = crate::views::backup_section(&[("first.json".into(), 12)], None);

    assert!(html.contains("data-command=\"backup_share\" data-q=\"first.json\" data-save=\"1\""));
    assert!(html.contains(r#"aria-label="Share or save first.json">📤 Save a copy</button>"#));
    assert!(html.contains(concat!(
        "Backups stay on this device only until sign-out; ",
        "use Save a copy to keep one and Choose a backup file… ",
        "to bring a saved copy back."
    )));
    assert!(html.contains("data-action=\"backup_restore\" data-q=\"first.json\""));
}
