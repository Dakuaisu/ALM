# Local synthetic Manager draft demo

Launch with an **existing absolute device root** and a trusted synthetic account ID:

```sh
cargo run --locked --offline --bin alm-draft-demo -- --device-root /absolute/device/root --account demo-a
```

Use the same root with another account ID to select its separate drafts. IDs are case-sensitive and accept only ASCII letters, digits, `-`, and `_` (1–64 characters). The application derives `manager-accounts/account-<lowercase-hex-id>.sqlite3` under the root, verifies the account binding on reopen, and does not discover, copy, or migrate an unscoped database. The Rust entry point is `LocalSales::open_manager_account(root, account)`, which returns a `ManagerDraftStore` with only draft save and reopen operations.

The explicit `--db /absolute/path/to/legacy.sqlite3` launch remains available for the **legacy single-account** demo and existing synthetic fixtures. `LocalSales::open_sqlite` remains the unscoped fixture constructor; it is not used by scoped launches. Do not point legacy mode at account-scoped files.

To change a draft's quantity, `open` the draft (or start one with `new`), enter `edit`, then enter the one-based ordinary line number and the new positive whole-number quantity on separate lines. Crate rows are not editable. A changed quantity marks the draft `UNSAVED`; entering the same quantity leaves its state unchanged. Use `review` to inspect the edit and `save` to persist it before `new`, `open`, or `quit`.

These are local provisional drafts, not authenticated accounts or a posting authority. Use a trusted device root; the scope checks do not defend against concurrent changes by someone who can write to that root.

For the synthetic shop day and offline preparation of later app, installer and migration checks, see the [pre-test handoff](rehearsal/PRETEST.md) and [shop-day walkthrough](rehearsal/WALKTHROUGH.md).

## Local CI on macOS

Run `./scripts/local_ci.sh`. It stops at the first failure and reports elapsed seconds per stage and overall. It checks formatting, workspace clippy and tests, the browser-free UI glue suite (Node.js), the disposable server stack, the macOS app and disk image, the arm64 Android release APK and its packaged data policy, then the Windows MSVC release binary and target clippy. The cross-build does not produce or exercise the Windows installer. Tests that require a local server are ignored in the default Rust test run and explicitly enabled by `scripts/server_checks.sh`.

Use a populated Cargo cache, the frozen HTML for the replay tests, Docker, the Tauri CLI, JDK 17, the Android SDK and NDK, and the Android and Windows Rust targets used by CI. The Windows stage needs cargo-xwin and its compiler, linker and SDK. Set `ANDROID_HOME`, `NDK_HOME` and `JAVA_HOME` for nonstandard installations. Only the local workspace test stage omits elapsed-time assertions when the Mac's one-minute load exceeds 16; it prints the measured load and still runs the tests.

Cargo's `--offline` does not make local CI an offline preset. The server script pulls container images and installs pgTAP through apt. For offline preparation use the [cached fixture and installer checklist](rehearsal/PRETEST.md#offline-fixture-and-installer-preparation).

## Hosted evidence and integration gate

[The results register](../docs/RESULTS.md#release-gate-and-hosted-test-project) records a prior isolated hosted test run: 33 migrations applied in order, the Auth health/REST/migration-count checks, 13 pgTAP suites via `psql` with synthetic claim roles limited to each transaction, and a synthetic bill checked by separate Owner and Manager clients. `scripts/hosted_check.sh` is the read-only readiness check; there is no recorded exact command transcript for the manual migration, pgTAP or billing smoke run. This evidence does not cover the newer local migrations or a two-device app sync.

`sh ./scripts/hosted_integration.sh` is a **fail-closed gate** for broader hosted integration. It never loads credentials or contacts a server and always exits unsuccessfully. Do not run the existing disposable-server scripts against a hosted database: the REST conformance fixture truncates all `public` tables, and the migrations include schema-wide revokes on tables, sequences and functions that can affect unrelated objects. Existing pgTAP cases also depend on local bootstrap behavior and fixed fixture identities; transaction rollback does not isolate sequence advances. The current shared singleton authority and unscoped fixtures do not provide safe cleanup for REST writes.

The broader gate still requires a reviewed, object-scoped migration strategy, hosted-compatible and isolated pgTAP fixtures, and run-scoped conformance and REST fixtures with exact cleanup even after failure. Preserve the existing disposable-stack coverage separately. The future harness must use `/opt/homebrew/opt/libpq/bin/psql` with `PGSSLMODE=require`, keep credentials and subprocess output out of logs and files, and run only after `./scripts/local_ci.sh` has passed without overlapping Cargo tests.
