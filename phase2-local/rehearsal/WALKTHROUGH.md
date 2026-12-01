# Local shop-day walkthrough

This is a synthetic rehearsal. Use the sealed [OPENING.md](OPENING.md) for the steps and expected figures, [RESULTS.md](RESULTS.md) for the two historical runs, and [SOURCE-STATUS.md](SOURCE-STATUS.md) for the current receipt checks. See [Pre-test preparation](PRETEST.md) for the later check list.

## Opt-in console replay (later)

For a separately scheduled run, stage this checkout (including [`shop_day.rs`](../crates/alm-sync/examples/shop_day.rs)), the locked Rust toolchain and Cargo cache, and an existing empty absolute scratch directory. From `phase2-local`:

```sh
TMPDIR="/absolute/path/to/synthetic-scratch" cargo run --locked --offline -p alm-sync --example shop_day
```

The example uses the shared synthetic seed and fixed business date in its own `LocalAuthority`, creates a new journal, reopens it and removes its scratch subdirectory on the normal completion path. The current source now checks the two Owner receipt rates, supplier count and amount, and newly reopened archive. **NOT RUN** after the changes: retain the [two prior exit-1 runs](RESULTS.md) and capture any later transcript separately with its source/build identity.

## Offline GUI fixture gate

**NOT RUN.** Stage a matching desktop development binary built with the non-default `alm-app/dev-shop-day` feature, and use a trusted, private temporary parent (for example an existing absolute directory via `TMPDIR` on macOS). Run offline. Pass exactly one explicit rehearsal argument to the binary:

```sh
/absolute/path/to/alm-app --dev-shop-day=new
/absolute/path/to/alm-app --dev-shop-day=reopen:REPLACE_WITH_PRINTED_TOKEN
```

Prepare the fixture inventory from [OPENING.md](OPENING.md):

- [ ] Record the build, printed root and reopen token. `new` always creates a separate root; only `reopen:<token>` with the same temporary parent reopens that marked rehearsal. Close the first process before reopening. Use the same argument on Windows. Ordinary builds do not accept the rehearsal flag; inherited `ALM_SHOP_DAY` has no effect. Do not copy the console journal, use a default profile, or set `ALM_HOSTED_REST`.
- [ ] Verify the [shared opening seed](../crates/alm-sync/src/shop_day.rs): one lot, pending PO, named customer and loading default, empty posted ledgers/GST, and **One Loose** in the picker. Start as Manager; use **Review → Owner** or **Manager** to change role against the same simulated shop. Drafts, projections and queues are separated by account.
- [ ] Verify page date and Cash Book eligibility agree on 30 April 2025 (IST). The opt-in path pins both clocks and does not use saved credentials or REST settings. No shared clock changes or native delivery in this rehearsal.

Do not continue if any setup check fails. A fresh default app or a passing console replay cannot substitute for the fixture. See the [source handoff](PRETEST-CHANGES.md) for remaining checks.

## Separate manual GUI checklist

Start only after the offline GUI fixture gate is satisfied. Use the sealed opening figures and both simulated roles; no real credentials, customer details, tax IDs or payment instruments.

1. **Manager — Purchase Orders:** Choose **Receive** on the existing PO and enter three packets, quantity only. Check **Completed** and 8 pieces in **Stock**.
2. **Manager — New Bill:** Select the test customer, add one packet and one **One Loose** crate, **Save Bill as Draft**, then **Post bill** with **Paid ₹** `0`. Verify #1 for ₹19.24, including ₹2.24 loading rounded once, and 5 pieces remaining.
3. **Manager — Receive Payment:** For the same customer, **Save Payment** of ₹7.00 in **Cash**. Check ₹12.24 udhaar in **Customers**; don't edit #1.
4. **Manager — New Bill, then Sales:** Post #2 for one packet with **Paid ₹** `13.49`. Cash reaches ₹20.49. Choose **Cancel → Cancel this bill** on #2. Check **CANCELLED** keeps #2, #1 stays active, no #3 appears, cash returns to ₹7.00, and stock goes from 3 to 5 pieces.
5. **Manager — Privacy:** Check quantities, selling totals, receipt, and balance are visible, but buying rates, stock value, lot costs or allocations, margin, profit, and **GST Sales** are not accessible.
6. **Owner — GST Sales:** Use **New GST Invoice** for two at ₹118.00 each, inclusive of 18% intrastate GST. Check ₹236.00 gross, ₹200.00 taxable, ₹18.00 each CGST and SGST, and zero IGST. Confirm no change to ordinary sales, stock, cash, or udhaar. Don't send or share the invoice.
7. **Manager — Cash Book; Owner — reconcile:** Use **Add Day Entry** for today, enter ₹7.00 counted cash and zero online and expenses, check zero differences, and **Save**. Reopen the same shop as Owner and verify the saved close and GST invoice. Reconcile ₹19.24 net ordinary sales = ₹7.00 cash + ₹12.24 udhaar, and check closing stock A=0, B=5 pieces at ₹20.00 FIFO value where surfaced.
8. **Owner: Suppliers and archive.** Check one counted PO and ₹24.00 Total Bought. Capture a new backup in the isolated root while signed in as Owner and check that its archived receipt rate is 800 paise per packet when the capture is reopened for inspection. Don't sign out and expect the app-held backup to survive. Use no historical backup to infer the current capture; exercise external restore and session cleanup separately below.

Record manual observations separately as pass, mismatch, blocked, or unobserved. Wire checks don't verify GUI behavior. Keep `OPENING.md` unchanged; don't post extra transactions to force a match.

## Separate DEC-036 count check (NOT RUN)

Use a different disposable synthetic shop, not the sealed cash-close fixture. Check the form and saved results as Owner and Manager where DEC-034 permits stock count. The [first gate](PRETEST-CHANGES.md#ordered-first-gate-not-run) covers Rust and SQL separately from this GUI check.

1. With a two-piece pack and five pieces on hand, open **Stock Adjust**. Expect **Full packets** prefilled as `2`, **Loose pieces** blank, and the fridge figure in whole packets. With `2` unchanged and loose blank, change only the fridge figure. Expect pieces, lots, movements and movement epoch to stay unchanged.
2. Reopen and change full packets while leaving loose pieces blank. Expect refusal. Enter `0` to count no loose pieces. On a fresh case, enter `2` full packets and `3` loose pieces; expect exactly seven pieces, not a validation error.
3. Change exact on-hand pieces after opening the dialog, without changing its whole-packet display, and try to save the original review. Repeat with a changed pack size. Both stale reviews must save nothing, including the fridge figure.
4. On a one-piece pack, verify that the form keeps one count field. Keep observations separate from the sealed replay and don't write them into `OPENING.md`.

## Separate DEC-037 backup check (NOT RUN)

Use a different disposable synthetic profile, a private save location outside the app data folder, and separate accounts. Don't share to a real recipient or use a real backup.

1. As Owner, open **Backup & Restore**, create a **Full Backup (.json)**, and save an external copy from the listed backup through the same share/save path as Excel and CSV exports. Confirm the file exists at the chosen destination. Another account must not be able to list or restore the on-device backup. Manager must not be able to save an external copy or restore one.
2. As Owner, use **Choose a backup file…** to select the external copy. Expect validation in a fresh location before restore. Verify that a valid file restores settings and reloads posted data from the authority, not that it replaces the authority database. Try an invalid synthetic file and confirm nothing changes.
3. Check each session ending separately: sign-out, Owner downgrade, revocation, sign-in service ending the session, and a change of authority connection. Expect the account's app-held backups, restored and chosen-file copies, and other files containing Owner-only figures to be removed. Older unowned backups in the shared folder must never be listed and must be removed on the first session end. The external copy must remain.
4. Check that the Backup section advises saving or sharing a copy to keep it. Verify removal messages on sign-out, downgrade and revocation, and that a failed removal reports incomplete cleanup instead of claiming success. Normal sign-out keeps unsent queued actions; downgrade and revocation still discard them. Record these checks separately from the sealed run.
