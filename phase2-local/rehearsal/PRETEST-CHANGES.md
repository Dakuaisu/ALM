# ALM pre-test changes (2026-11-30)

Source preparation only, on `27bfbb6` plus the prior unstaged sprint. [Sealed opening](OPENING.md), [both earlier exit-1 runs](RESULTS.md), and the independent review are unchanged.

| Item | Implemented / still open | Later validation (NOT RUN) |
|---|---|---|
| 1. Owner receipt and supplier accounting | [Console example](../crates/alm-sync/examples/shop_day.rs) expects 800 paise for both Owner shapes, keeps absent/null Manager checks, and adds separate supplier count (1), amount (2,400 paise) and 800-paise archive capture/reopen checks. Explicit Owner zero still uses the existing path and its [rate controls](../crates/alm-core/src/confirmation/purchase_orders/tests/receiving/rate_inputs.rs). | Replay a new scratch journal from the sealed seed; record the independently checked values and exit separately from both prior runs. |
| 2. F-039 retained product identity | [Forward migration](../../supabase/migrations/20261209060000_preserve_purchase_product_identity.sql) checks retained line IDs and applied receipt inventory IDs on the actual SQL create path after replay. No edit, delete, role, replay or NULL-history policy change. | Apply in order to a disposable database; run [identity definitions](../../supabase/tests/database/purchase_product_identity.test.sql), including edits and exact retries. |
| 3. DEC-034 pre-write import | [LocalAuthority](../crates/alm-sync/src/local/authority.rs) compares the canonical Rust mapping before committing. New forward SQL migrations [repair legacy input](../../supabase/migrations/20261209080000_legacy_map2_repair.sql) and [derive the canonical plan](../../supabase/migrations/20261209090000_legacy_map2_canonical.sql) from raw JSON inside the existing `public.import_legacy` path. Older migrations, exact committed retries and historical readback are unchanged. **SOURCE ONLY / NOT RUN.** | Apply forward on a disposable database. Run [pgTAP](../../supabase/tests/database/legacy_canonical_import.test.sql), original A/B and schema-3 conformance and differential cases, and both app REST cases. Check ordered plans, repeat identity and absence of writes on refusal. |
| 4. Offline GUI shop day | [Desktop launch](../crates/alm-app/src/shop_day.rs) requires both a desktop binary with the non-default `dev-shop-day` feature and an explicit `--dev-shop-day=…` argument. Ordinary startup and inherited `ALM_SHOP_DAY` do not opt in. The [shared seed](../crates/alm-sync/src/shop_day.rs), fixed clocks, locked scratch root/token, separate role accounts and offline/credential isolation are unchanged. | Follow the [GUI walkthrough](WALKTHROUGH.md#offline-gui-fixture-gate) on a disposable desktop. Verify the default launch, explicit feature/argument gate, isolation, same-token reopen and sealed figures. |
| 5. DEC-036 physical counts | **SOURCE ONLY / NOT RUN.** [Core](../crates/alm-core/src/confirmation/catalog/physical_count.rs), LocalAuthority and the [forward SQL migration](../../supabase/migrations/20261209100000_count_stock_loose_pieces.sql) check review terms first, keep blank distinct from zero, and move exact pieces only on a difference. Stock Adjust shows prefilled **Full packets** and blank **Loose pieces** on multi-piece packs, with one count field on single-piece packs. The fridge stays whole packets. | Run both-role count cases, codec and journal cases, app form cases, and pgTAP (37), including stale terms, movement and replay. |
| 6. Fresh legacy mapping parity | **SOURCE ONLY / NOT RUN.** Fresh LocalAuthority imports must be current `legacy-map-2`, like SQL; no current client emitter of map 1 was found. Historical mapper verification and known-request replay are unchanged. | Run the cross-authority fresh map-1 refusal and original A/B positive cases; check that refusal leaves the request and staged state untouched. |
| 7. F-037 archive work bound | **SOURCE ONLY / NOT RUN.** [Archive regression](../crates/alm-core/src/confirmation/archive_records/scaling_tests.rs) counts historical-balance operations at 32/64/128 bills and compares every archived prior balance and date with the per-bill preview. No production behavior changed. | Run `archive_historical_balances_match_preview_with_bounded_work_when_history_grows`; inspect the deterministic bound, not elapsed time. |
| 8. Part A fixes and DEC-037 (F-008), including Part C | **SOURCE ONLY / NOT RUN.** Part A preserves historical count retry payloads. Part C reduces legacy full `shop.json` archives to settings-only and leaves already settings-only bytes untouched. Queue-keeping session endings replace confirmed and rejected intents with `-` and clear their outcomes, including refusal text that can contain figures. Request IDs, statuses, numbering and unresolved payloads stay intact. Downgrade and revocation retain the full outbox purge. | Run the three targeted checks in step 1, check historical count retries and changed requests, then use the [separate backup check](WALKTHROUGH.md#separate-dec-037-backup-check-not-run). |

## Legacy import compatibility

**SOURCE ONLY / NOT RUN.** For original A, the SQL mapper now accumulates row-local issues in field and nested-row order. `pay_4` is mapped to quarantine with `amount 10.005 is below a paisa` at `/payments/0`; the other eligible records continue through normal staging. Non-whole quantities produce their own ordered reasons. For original B, the raw metadata and lists are repaired, the source timestamp drives generated dates, and the v1.3/v1.4 ID stream repairs product/stock/order links, adjustments and logs. Original array rows retain their raw indices, while newly generated rows have no raw array pointer. Stock pointers follow the Rust raw-key lookup. Owner-only gating and exact previously committed replay still precede fresh-plan validation.

The [conformance definitions](../crates/alm-sync/tests/conformance/mod.rs), [Postgres differential definitions](../crates/alm-sync/tests/differential_postgres.rs), and [app REST review definitions](../crates/alm-app/src/rest_e2e.rs) retain original A and B as positive cases and reject changed bodies, reasons or provenance. The [server runner](../scripts/server_checks.sh) no longer skips them and defines a fresh seed for each app REST case. Isolated A expects four quarantines and isolated B two. The simple schema-3 fixture remains separate additional coverage.

The fresh SQL path still requires `legacy-map-2`, compares the whole server-derived plan and stages that derived plan only after an exact match. Duplicate JSON keys, numeric negative zero lost by JSONB, ambiguous decimal spelling, non-finite or out-of-range numbers, depth beyond 120, and representations PostgreSQL cannot store (such as NUL escapes) fail closed rather than guessing. Ordinary finite sub-paisa and fractional-quantity values are quarantined per row, not rejected at the file boundary. No new role, service or trust in client-provided validation was added. No additional policy decision is needed for the two original synthetic fixtures; runtime parity is not yet demonstrated.

**Source inspection:** Rust syntax parsed with `rustfmt` in stdout-only mode; tracked scoped diff whitespace checked; both evidence-file SHA-256 hashes matched before and after. SQL was inspected as text only.

**NOT RUN:** No build, tests, SQL, migrations, replay, GUI, hosted/CI calls or deployment in this pass. The protected import, migration, rollback, hosted integration and production gates remain unchanged.

**Count storage limits:** SQL caps the total at `u32::MAX` without casting an overflowing product. The existing signed `integer` packet/fridge columns still cap those derived SQL values at `i32::MAX`; Rust can represent higher values. Full-range parity for those particular values requires widening the existing SQL columns and related consumers, which this migration intentionally leaves unchanged.

**Count replay (Part A, SOURCE ONLY / NOT RUN):** Part A resolves the previously noted REST retry conflict from adding null optional count fields to an older request. The compatibility case is a retry of the same historical request, not permission to accept changed count terms under the same request ID. Historical LocalAuthority journal identity remains unchanged.

**DEC-037 remaining limits (SOURCE ONLY / NOT RUN):**

1. Unsent queued actions on normal sign-out retain their existing behavior (DEC-037, **Unchanged**).
2. `simulated-authority/journal.txt` is the built-in simulation's own authority store, not a device copy.
3. Projection sidecar failures are reported as incomplete cleanup.
4. Native Save, share and picker behavior has not been verified.

## Ordered first gate (NOT RUN)

Run only in a separately scheduled local synthetic session, from the repository root unless noted. Stop at the first failure or missing prerequisite. Record commands, source identity (including unstaged changes), exit codes and observations separately from the historical runs.

1. [ ] Check Rust coverage in sequence: core and import fixtures; sync including LocalAuthority, count journal replay and its integration targets; targeted Part C outbox, interrupted initialization and device-root cleanup checks; app form/intent, backup save/restore and session cleanup tests with and without the opt-in fixture; then the wider workspace. Server-dependent coverage is step 3, not implied by a workspace pass.

   ```sh
   (cd phase2-local && cargo fmt --all -- --check)
   (cd phase2-local && cargo test --locked --offline -p alm-core --all-targets --features demo-fixture)
   (cd phase2-local && cargo test --locked --offline -p alm-sync --all-targets --features local-authority)
   (cd phase2-local && cargo test --locked --offline -p alm-store --test outbox_projection)
   (cd phase2-local && cargo test --locked --offline -p alm-store --test interrupted_initialization)
   (cd phase2-local && cargo test --locked --offline -p alm-app --lib device_root_tests)
   (cd phase2-local && cargo test --locked --offline -p alm-app --all-targets)
    (cd phase2-local && cargo test --locked --offline -p alm-app --all-targets --features dev-shop-day)
    (cd phase2-local && bash ./scripts/ui_checks.sh)
   (cd phase2-local && cargo test --locked --offline --workspace)
   ```

2. [ ] Run SQL-only on a fresh disposable `postgres:17`. Require a locally prepared image under that tag with PostgreSQL 17 pgTAP installed, including the required extension files. No published ports or pulls. Apply the plain bootstrap, then every migration in filename order (including `20261209000000` through `20261209100000`, inclusive). A missing suite or unexpected plan blocks sign-off.

   ```bash
   (
     set -euo pipefail
     export LC_ALL=C
     db=$(docker run --pull=never --network none --rm -d -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17)
     trap 'docker rm -f "$db" >/dev/null' EXIT
     for _ in $(seq 1 60); do
       docker exec "$db" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break
       sleep 1
     done
     docker exec "$db" pg_isready -h 127.0.0.1 -U postgres
     psql_db() { docker exec -i "$db" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres "$@"; }
     psql_db < supabase/tests/plain_postgres/bootstrap.sql
     last=
     for migration in supabase/migrations/*.sql; do
       version=${migration##*/}; version=${version%%_*}
       [[ $version > 20261209100000 ]] && break
       printf '%s\n' "$migration"
       psql_db < "$migration"
       last=$version
     done
     test "$last" = 20261209100000
     for suite in supabase/tests/database/*.test.sql; do
       printf '\n%s\n' "$suite"
       out=$(psql_db -t -A < "$suite")
       printf '%s\n' "$out"
       printf '%s\n' "$out" | awk '
         /^1\.\.[0-9]+$/ { plans++; planned = substr($0, 4) + 0 }
         /^ok / { passed++ }
         /^not ok|^# Looks like|^Bail out!/ { failed = 1 }
         END { if (plans != 1 || planned < 1 || failed || passed != planned) exit 1 }
       '
     done
   )
   ```

   Compare each transcript with the expected plan under `supabase/tests/database/`:

   | pgTAP file | Plan |
   |---|---:|
   | `authority_commands.test.sql` | `no_plan()` |
   | `boundary_integrity.test.sql` | 12 |
   | `bounded_locks.test.sql` | 2 |
   | `canonical_dates.test.sql` | 19 |
   | `catalog_security.test.sql` | 12 |
   | `claim_roles.test.sql` | 7 |
   | `count_stock_loose_pieces.test.sql` | 37 |
   | `draft_identity.test.sql` | 8 |
   | `gst_numbers.test.sql` | 8 |
   | `incremental_pull.test.sql` | 12 |
   | `inventory_integrity.test.sql` | 8 |
   | `legacy_canonical_import.test.sql` | 18 |
   | `permission_matrix.test.sql` | `no_plan()` |
   | `piece_billing.test.sql` | `no_plan()` |
   | `piece_inventory.test.sql` | `no_plan()` |
   | `piece_projection.test.sql` | `no_plan()` |
   | `post_sale.test.sql` | 17 |
   | `projection_history.test.sql` | 4 |
   | `purchase_product_identity.test.sql` | 9 |
   | `request_lookup.test.sql` | 9 |

3. [ ] Run the separate disposable loopback stack. The runner covers `alm-sync` targets `conformance_postgres`, `permission_matrix`, `differential_postgres`, `dec035`, `piece_projection_restore`, `randomized`, `postgres_authority`, `postgres_replay`, `rest_authority`, `gotrue_session`; `alm-cli` target `verify_legacy_import`; and `alm-app --lib` REST tests including both `legacy_review_a_through_rest` and `legacy_review_b_through_rest` with fresh seeds. This command provisions images and pgTAP packages; Cargo offline does not make it an offline recipe. If provisioning is not authorized, leave this step blocked, not passed. Require both originals to succeed (A: four quarantines; B: two), exact retry identity and refusal of changed plans without writes. Keep schema-3 as additional coverage, not a substitute.

   ```sh
   (cd phase2-local && CARGO_FLAGS='--locked --offline' bash ./scripts/server_checks.sh)
   ```

   In the replay and REST targets, require an older count request to return its original result without another stock movement when the new optional fields are unset. Verify that changed terms still conflict. A passing fresh count is not evidence of historical retry compatibility.

4. [ ] Run the sealed console replay from a fresh scratch journal. Use an existing empty private absolute scratch directory, not either prior journal or the GUI root.

   ```sh
   (cd phase2-local && TMPDIR="/absolute/path/to/synthetic-scratch" cargo run --locked --offline -p alm-sync --example shop_day)
   ```

   Use [OPENING.md](OPENING.md) as written. On 30 April 2025, receipt gives A=2 pc, B=6 pc, total 8 pc worth 3,000 paise. Bill #1 consumes 3 pc (1.5 packets), loading 223.5 rounds once to 224 paise, total 1,924, FIFO cost 1,000. Receipt is 700 cash and leaves 1,224 udhaar. Bill #2 adds 1,349 cash (temporarily 2,049), leaves B=3 pc worth 1,200, then cancellation restores 2 pc and reverses 1,349 cash. #1 stays active, #2 stays cancelled, no #3. GST gross is 23,600, taxable 20,000, central and state tax 1,800 each, with no effect on stock, cash, ordinary invoices or balance. After Owner reopen: zero cash difference, zero online and expenses, A=0, B=5 pc (2 packets + 1 pc), FIFO value 2,000, and 1,924 = 700 + 1,224. Separately check the Owner receipt rate of 800 per packet, supplier count 1 and purchases 2,400, archived receipt rate 800, and Manager cost redaction. Do not add a count to the sealed script; use the [separate DEC-036 walkthrough](WALKTHROUGH.md#separate-dec-036-count-check-not-run).

5. [ ] Check the [DEC-037 backup flow](WALKTHROUGH.md#separate-dec-037-backup-check-not-run) on a different disposable app profile. Record native save and file-picker results separately from the Rust tests and sealed replay.
