//! The refresh token across launches, against a stand-in GoTrue on 127.0.0.1 (synthetic,
//! unsigned tokens; the REST URL answers nothing): sign-in keeps only the refresh token, a
//! relaunch signs in silently, a revoked token leads to the sign-in screen, and sign-out,
//! revocation and downgrade delete it.
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use crate::credentials::MemoryStore;
use crate::dev_authority::{LoginForm, RestForm};
use crate::{Trial, billing_tests::day};
use alm_core::{ProductId, Role};
use alm_sync::{RestAuthority, SalesAuthority};

const USER: &str = "fake-owner-id";

#[path = "device_root_tests.rs"]
mod device_root_tests;

#[derive(Default)]
struct Auth {
    revoked: bool,
    issued: u32,
    password_logins: u32,
    refresh_reply: Option<(&'static str, &'static str)>,
    first_expiry: Option<u64>,
}

fn base64url(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0_u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
        for i in 0..=chunk.len() {
            out.push(char::from(TABLE[(n >> (18 - 6 * i) & 63) as usize]));
        }
    }
    out
}

fn session(auth: &mut Auth, role: &str) -> String {
    auth.issued += 1;
    let exp = if auth.issued == 1 {
        auth.first_expiry.unwrap_or(4_102_444_800)
    } else {
        4_102_444_800
    };
    let claims = format!(
        r#"{{"sub":"{USER}","email":"owner@alm.test","exp":{exp},"app_metadata":{{"role":"{role}"}}}}"#
    );
    let access = format!("e30.{}.c2ln", base64url(claims.as_bytes()));
    format!(
        r#"{{"access_token":"{access}","refresh_token":"refresh-{}","expires_at":{exp}}}"#,
        auth.issued
    )
}

/// Serves `/token` (password and refresh grants) and `/logout`, one request per connection.
fn gotrue(role: &'static str) -> (String, Arc<Mutex<Auth>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let state = Arc::new(Mutex::new(Auth::default()));
    let shared = state.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let mut length = 0;
            loop {
                let mut header = String::new();
                reader.read_line(&mut header).unwrap();
                if header.trim().is_empty() {
                    break;
                }
                if let Some(v) = header.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = v.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).unwrap();
            let mut auth = shared.lock().unwrap();
            let (status, answer) = if line.contains("grant_type=password") {
                auth.password_logins += 1;
                auth.revoked = false;
                ("200 OK", session(&mut auth, role))
            } else if line.contains("grant_type=refresh_token") {
                if let Some((status, reply)) = auth.refresh_reply.take() {
                    (status, reply.to_owned())
                } else if auth.revoked {
                    (
                        "400 Bad Request",
                        r#"{"error_description":"Invalid Refresh Token"}"#.to_owned(),
                    )
                } else {
                    ("200 OK", session(&mut auth, role))
                }
            } else if line.contains("/logout") {
                auth.revoked = true;
                ("204 No Content", String::new())
            } else {
                ("404 Not Found", String::new())
            };
            drop(auth);
            let _ = write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}",
                answer.len()
            );
        }
    });
    (url, state)
}

fn device(root: &std::path::Path, store: &MemoryStore) -> Trial {
    let mut trial = Trial::open(root, Some(day())).unwrap();
    trial.credentials = Box::new(store.clone());
    trial.resume_session().unwrap();
    trial
}

fn rest_device(root: &std::path::Path, store: &MemoryStore, auth: &str) -> Trial {
    let mut trial = device(root, store);
    trial
        .settings_rest(&RestForm::new("http://127.0.0.1:9", auth, ""))
        .unwrap();
    trial
}

fn rest_replies(replies: Vec<(&'static str, String)>) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for (status, answer) in replies {
            let (mut stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut length = 0;
            for line in reader.by_ref().lines() {
                let line = line.unwrap();
                if line.is_empty() {
                    break;
                }
                if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = v.trim().parse().unwrap();
                }
            }
            reader.read_exact(&mut vec![0; length]).unwrap();
            write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}",
                answer.len()
            )
            .unwrap();
        }
    });
    url
}

fn seed_session(root: &std::path::Path) -> (Trial, MemoryStore, Arc<Mutex<Auth>>) {
    let (auth, state) = gotrue("owner");
    let store = MemoryStore::default();
    let mut trial = rest_device(root, &store, &auth);
    trial
        .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
        .unwrap();
    trial
        .store_batch(&trial.authority.pull(Role::Owner, None).unwrap())
        .unwrap();
    trial.refresh().unwrap();
    trial
        .outbox
        .record(
            "synthetic-pending",
            &alm_sync::Intent::RecordRestore.canonical(),
        )
        .unwrap();
    (trial, store, state)
}

#[test]
fn gateway_refusals_keep_the_session_and_queued_work() {
    let root = crate::screen_tests::Root::new("gateway-auth");
    let (mut trial, store, _) = seed_session(&root.0);
    let before = trial.projection.checkpoint().unwrap();
    for (status, body) in [
        ("401 Unauthorized", r#"{"message":"connection refused"}"#),
        ("403 Forbidden", ""),
    ] {
        let url = rest_replies(vec![(status, body.into())]);
        trial.rest = Some(RestAuthority::new(&url, "synthetic"));
        trial.refresh().unwrap();
        assert!(!trial.revoked && trial.session.is_some());
        assert!(trial.message.contains("gateway"));
        assert_eq!(trial.outbox.unresolved().unwrap().len(), 1);
        assert_eq!(trial.projection.checkpoint().unwrap(), before);
        assert_eq!(store.entries()[USER], "refresh-1");
    }
}

#[test]
fn explicit_role_change_and_sign_out_finish_cleanup_after_independent_failures() {
    struct FailDelete(MemoryStore);
    use crate::credentials::CredentialStore;
    impl CredentialStore for FailDelete {
        fn load(&self, account: &str) -> Result<Option<String>, String> {
            self.0.load(account)
        }
        fn save(&self, account: &str, refresh: &str) -> Result<(), String> {
            self.0.save(account, refresh)
        }
        fn delete(&self, _: &str) -> Result<(), String> {
            Err("synthetic delete failure".into())
        }
    }
    for (mode, response) in [
        ("revoked", Some(("403 Forbidden", r#"{"code":"ALM06"}"#))),
        ("sql-denied", Some(("403 Forbidden", r#"{"code":"42501"}"#))),
        (
            "manager",
            Some((
                "200 OK",
                r#"{"role":"manager","checkpoint":123,"as_of_ms":1000,"rows":null}"#,
            )),
        ),
        ("signed-out", None),
    ] {
        for failed_file in [false, true] {
            let root = crate::screen_tests::Root::new(mode);
            let (mut trial, store, auth) = seed_session(&root.0);
            trial.stock.lots = Some(ProductId::new(1));
            if failed_file {
                std::fs::write(&trial.outputs, "synthetic occupied output path").unwrap();
                std::fs::create_dir(root.0.join("restored")).unwrap();
            } else {
                trial.credentials = Box::new(FailDelete(store.clone()));
            }
            if let Some((status, answer)) = response {
                let url = rest_replies(vec![(status, answer.into())]);
                trial.rest = Some(RestAuthority::new(&url, ""));
                trial.refresh().unwrap();
            } else {
                trial.rest_logout().unwrap();
            }
            assert_eq!(trial.revoked, matches!(mode, "revoked" | "sql-denied"));
            if mode == "manager" {
                assert_eq!(trial.role(), Role::Manager);
            }
            assert!(trial.session.is_none() && trial.rest.is_none());
            assert!(
                trial.signed_out() && trial.require_owner().is_err() && trial.stock.lots.is_none()
            );
            assert!(trial.posted.product_stock(ProductId::new(1)).is_none());
            assert!(trial.projection.checkpoint().unwrap().is_none());
            assert!(!root.0.join("signed-in-account.txt").exists());
            assert!(!root.0.join("restored").exists());
            assert!(auth.lock().unwrap().revoked, "server sign-out still ran");
            assert!(trial.message.contains(if failed_file {
                "remove outputs"
            } else {
                "synthetic delete failure"
            }));
            assert!(trial.message.contains("Cleanup incomplete"));
            assert_eq!(
                trial.message.contains("removed from this device"),
                !failed_file
            );
            assert_eq!(
                trial.outbox.unresolved().unwrap().len(),
                usize::from(mode == "signed-out")
            );
            let state = Mutex::new(trial);
            for command in ["export_file", "share_text", "bill_image_share"] {
                assert!(
                    crate::ipc::State::for_test(&state, command)
                        .unwrap()
                        .lock()
                        .is_err()
                );
            }
            drop(state);
            assert!(device(&root.0, &store).signed_out());
        }
    }
}

#[test]
fn token_expiry_renews_and_retries_a_pull_once() {
    let root = crate::screen_tests::Root::new("reactive-token-renewal");
    let (mut trial, store, _) = seed_session(&root.0);
    let (checkpoint, _) = trial.projection.checkpoint().unwrap().unwrap();
    let url = rest_replies(vec![
        (
            "401 Unauthorized",
            r#"{"code":"PGRST301","message":"JWT expired"}"#.into(),
        ),
        (
            "200 OK",
            format!(
                r#"{{"role":"owner","checkpoint":{checkpoint},"as_of_ms":123456,"rows":null}}"#
            ),
        ),
    ]);
    trial.rest = Some(RestAuthority::new(&url, ""));
    trial.refresh().unwrap();
    assert_eq!(store.entries()[USER], "refresh-2");
    assert_eq!(
        trial.projection.checkpoint().unwrap(),
        Some((checkpoint, 123_456))
    );
    assert!(trial.session.is_some() && !trial.revoked);
}

#[test]
fn a_signed_in_owner_can_select_the_simulation() {
    let root = crate::screen_tests::Root::new("owner-simulation-switch");
    let (mut trial, _, _) = seed_session(&root.0);
    trial.settings_rest_off().unwrap();
    assert!(trial.rest_config.is_none() && trial.rest.is_none());
    assert_eq!(trial.account, crate::trial::ACCOUNT);
    assert!(!root.0.join("rest-authority.txt").exists());
}

#[test]
fn unexpected_auth_responses_leave_the_current_session_intact() {
    let root = crate::screen_tests::Root::new("auth-temporary-failure");
    let (mut trial, store, auth) = seed_session(&root.0);
    let checkpoint = trial.projection.checkpoint().unwrap();
    for reply in [
        ("200 OK", "<html>Temporarily offline</html>"),
        ("200 OK", r#"{"message":"not a session"}"#),
        ("502 Bad Gateway", r#"{"message":"upstream unavailable"}"#),
        ("408 Request Timeout", r#"{"message":"timeout"}"#),
        ("429 Too Many Requests", r#"{"message":"try again later"}"#),
    ] {
        auth.lock().unwrap().refresh_reply = Some(reply);
        assert!(
            trial
                .renew_session_token()
                .unwrap_err()
                .contains("No answer")
        );
        assert!(trial.session.is_some());
        assert_eq!(trial.projection.checkpoint().unwrap(), checkpoint);
        assert_eq!(store.entries()[USER], "refresh-1");
    }
    auth.lock().unwrap().refresh_reply = Some((
        "400 Bad Request",
        r#"{"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token"}"#,
    ));
    assert!(
        trial
            .renew_session_token()
            .unwrap_err()
            .starts_with("Your session ended")
    );
    assert!(trial.signed_out() && trial.projection.checkpoint().unwrap().is_none());
}

#[test]
fn refresh_margin_handles_a_slow_device_and_logout_renews_an_expired_token() {
    let (url, _) = gotrue("owner");
    let mut session =
        alm_sync::GoTrueSession::sign_in(&url, "", "owner@alm.test", "synthetic").unwrap();
    let device_clock = session.expires_at() - 70; // ten seconds of lifetime left, clock 60 seconds slow
    session.access_token_at(device_clock).unwrap();
    assert_eq!(session.refresh_token(), "refresh-2");

    let (url, auth) = gotrue("owner");
    auth.lock().unwrap().first_expiry = Some(1_700_000_000);
    let session =
        alm_sync::GoTrueSession::sign_in(&url, "", "owner@alm.test", "synthetic").unwrap();
    session.sign_out().unwrap();
    let auth = auth.lock().unwrap();
    assert_eq!(auth.issued, 2);
    assert!(auth.revoked);
}

#[test]
fn a_relaunch_signs_in_silently_with_the_stored_refresh_token_and_sign_out_deletes_it() {
    let root = crate::screen_tests::Root::new("credentials-relaunch");
    let (auth, state) = gotrue("owner");
    let store = MemoryStore::default();
    let mut trial = rest_device(&root.0, &store, &auth);
    trial
        .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
        .unwrap();
    // Only the refresh token is kept, under the account; never the password or access token.
    assert_eq!(store.entries().len(), 1);
    assert_eq!(store.entries()[USER], "refresh-1");
    assert!(
        !store
            .entries()
            .values()
            .any(|v| v.contains("synthetic-password") || v.contains("e30."))
    );
    drop(trial);

    // Relaunch: signed in without a password; the rotated refresh token replaces the old one.
    let mut trial = device(&root.0, &store);
    assert!(!trial.signed_out(), "{}", trial.message);
    assert_eq!(
        trial.signed_in().map(|(email, _)| email),
        Some("owner@alm.test")
    );
    assert_eq!(state.lock().unwrap().password_logins, 1);
    assert_eq!(store.entries()[USER], "refresh-2");
    assert!(
        !trial
            .render("settings")
            .unwrap()
            .contains(r#"data-action="rest_login""#)
    );

    // Sign-out ends the session at the service and deletes the stored token.
    trial.rest_logout().unwrap();
    assert!(store.entries().is_empty());
    assert!(!root.0.join("signed-in-account.txt").exists());
    drop(trial);
    let trial = device(&root.0, &store);
    assert!(trial.signed_out());
}

#[test]
fn a_revoked_refresh_token_leads_to_the_sign_in_screen_and_is_deleted() {
    let root = crate::screen_tests::Root::new("credentials-revoked");
    let (auth, state) = gotrue("owner");
    let store = MemoryStore::default();
    let mut trial = rest_device(&root.0, &store, &auth);
    trial
        .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
        .unwrap();
    drop(trial);
    // Signed out elsewhere: the service revoked every refresh token of the session.
    state.lock().unwrap().revoked = true;
    let mut trial = device(&root.0, &store);
    assert!(trial.signed_out());
    assert!(trial.message.contains("Your session ended"));
    assert!(store.entries().is_empty(), "the refused token is deleted");
    assert!(
        trial
            .render("bill")
            .unwrap()
            .contains(r#"data-action="rest_login""#)
    );
}

#[test]
fn a_token_without_a_role_and_a_stale_marker_leave_nothing_stored() {
    let root = crate::screen_tests::Root::new("credentials-no-role");
    let (auth, _) = gotrue("none");
    let store = MemoryStore::default();
    let mut trial = rest_device(&root.0, &store, &auth);
    assert!(
        trial
            .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
            .is_err()
    );
    assert!(store.entries().is_empty());
    // A marker without a stored token (deleted elsewhere) is dropped at launch.
    std::fs::write(root.0.join("signed-in-account.txt"), USER).unwrap();
    let trial = device(&root.0, &store);
    assert!(trial.signed_out());
    assert!(!root.0.join("signed-in-account.txt").exists());
}

#[test]
fn a_revocation_or_downgrade_seen_by_the_device_deletes_the_stored_token() {
    for downgrade in [false, true] {
        let root = crate::screen_tests::Root::new("credentials-purge");
        let (auth, _) = gotrue("owner");
        let store = MemoryStore::default();
        let mut trial = rest_device(&root.0, &store, &auth);
        trial
            .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
            .unwrap();
        assert_eq!(store.entries().len(), 1);
        if downgrade {
            let _ = trial.downgrade(alm_core::Role::Manager);
        } else {
            trial.revoke().unwrap();
        }
        assert!(store.entries().is_empty(), "downgrade {downgrade}");
        assert!(!root.0.join("signed-in-account.txt").exists());
        // DEC-034: the session ends at once; the device asks for a sign-in.
        assert!(
            trial.session.is_none() && trial.signed_out(),
            "downgrade {downgrade}"
        );
        assert!(trial.require_session().is_err());
        // A later refresh is not written back.
        let _ = trial.session_token();
        assert!(store.entries().is_empty(), "downgrade {downgrade}");
    }
}

fn files_containing(dir: &std::path::Path, needle: &[u8], found: &mut Vec<std::path::PathBuf>) {
    for entry in std::fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            files_containing(&path, needle, found);
        } else if std::fs::read(&path)
            .unwrap()
            .windows(needle.len())
            .any(|w| w == needle)
        {
            found.push(path);
        }
    }
}

#[test]
fn a_credential_store_that_refuses_the_token_leaves_the_session_in_memory_only() {
    let root = crate::screen_tests::Root::new("credentials-unavailable");
    let (auth, state) = gotrue("owner");
    let mut trial = Trial::open(&root.0, Some(day())).unwrap();
    trial.credentials = Box::new(crate::credentials::UnavailableStore);
    trial.resume_session().unwrap();
    trial
        .settings_rest(&RestForm::new("http://127.0.0.1:9", &auth, ""))
        .unwrap();
    trial
        .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
        .unwrap();
    // Signed in, told the session will not be remembered.
    assert_eq!(
        trial.signed_in().map(|(email, _)| email),
        Some("owner@alm.test")
    );
    assert!(
        trial.message.contains("will not be remembered"),
        "{}",
        trial.message
    );
    let settings = trial.render("settings").unwrap();
    assert!(settings.contains("will not be remembered"));
    assert!(!settings.contains(r#"data-action="rest_login""#));
    // A refresh still works in memory and is not written anywhere.
    trial.session_token().unwrap();
    assert!(!root.0.join("signed-in-account.txt").exists());
    let mut found = Vec::new();
    for needle in ["refresh-", "synthetic-password", "e30."] {
        files_containing(&root.0, needle.as_bytes(), &mut found);
    }
    assert!(found.is_empty(), "plaintext secrets on disk: {found:?}");
    // Sign-out works although the store cannot be reached.
    trial.rest_logout().unwrap();
    assert!(trial.signed_out());
    drop(trial);
    // Relaunch: nothing to resume; the sign-in screen shows.
    let mut trial = Trial::open(&root.0, Some(day())).unwrap();
    trial.credentials = Box::new(crate::credentials::UnavailableStore);
    trial.resume_session().unwrap();
    assert!(trial.signed_out());
    assert_eq!(state.lock().unwrap().password_logins, 1);
    // A marker left by an earlier build with a store that now cannot be read is dropped.
    std::fs::write(root.0.join("signed-in-account.txt"), USER).unwrap();
    let mut trial = Trial::open(&root.0, Some(day())).unwrap();
    trial.credentials = Box::new(crate::credentials::UnavailableStore);
    trial.resume_session().unwrap();
    assert!(trial.signed_out());
    assert!(!root.0.join("signed-in-account.txt").exists());
}

/// The real Keychain / Credential Manager under a test-only service name. With
/// `ALM_EXPECT_NO_KEYCHAIN=1` (the macOS CI job runs this with an empty `HOME`, which has no
/// default keychain) the store must refuse and sign-in must still succeed, not remembered.
#[cfg(any(target_os = "macos", target_os = "windows"))]
#[test]
fn sign_in_with_the_platform_store_is_remembered_or_says_it_is_not() {
    let expect_failure = std::env::var("ALM_EXPECT_NO_KEYCHAIN").is_ok_and(|v| v == "1");
    let root = crate::screen_tests::Root::new("credentials-platform");
    let (auth, _) = gotrue("owner");
    let store = || crate::credentials::PlatformStore::new("in.alm.trial.test.session");
    let mut trial = Trial::open(&root.0, Some(day())).unwrap();
    trial.credentials = Box::new(store());
    trial
        .settings_rest(&RestForm::new("http://127.0.0.1:9", &auth, ""))
        .unwrap();
    trial
        .rest_login(&LoginForm::new("owner@alm.test", "synthetic-password"))
        .unwrap();
    assert!(!trial.signed_out());
    let stored = crate::credentials::CredentialStore::load(&store(), USER);
    if expect_failure {
        assert!(stored.is_err(), "the store was expected to be unavailable");
    }
    match stored {
        Ok(token) => {
            assert!(!trial.not_remembered, "{}", trial.message);
            assert!(token.is_some_and(|t| t.starts_with("refresh-")));
            drop(trial);
            let mut trial = Trial::open(&root.0, Some(day())).unwrap();
            trial.credentials = Box::new(store());
            trial.resume_session().unwrap();
            assert!(!trial.signed_out(), "{}", trial.message);
            trial.rest_logout().unwrap();
            assert_eq!(
                crate::credentials::CredentialStore::load(&store(), USER).unwrap(),
                None
            );
        }
        Err(_) => {
            assert!(trial.not_remembered);
            assert!(
                trial.message.contains("will not be remembered"),
                "{}",
                trial.message
            );
            assert!(!root.0.join("signed-in-account.txt").exists());
            trial.rest_logout().unwrap();
            assert!(trial.signed_out());
        }
    }
}
