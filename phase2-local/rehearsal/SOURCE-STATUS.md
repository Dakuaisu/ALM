# F-047 and the synthetic shop-day receipt — source status

**Source review only.** This note reconciles the completed sprint with the sealed [opening sheet](OPENING.md) and [recorded shop-day results](RESULTS.md). It adds no run observations.

**Source update (2026-11-30):** See [PRETEST-CHANGES.md](PRETEST-CHANGES.md) for implementation and limits. Neither corrected path has been run.

## Earlier runs versus the current checkout

- **Run 1 and Run 2:** Both exited `1` after reopening and reconciling a fresh journal. Both recorded an order rate of **800 paise per packet**, a saved receipt field of **0**, and a FIFO lot cost of **800**. The observations for stock value, bills, udhaar, GST and Cash Book stand. The results record does not identify every failing assertion; the exit codes do not establish a FIFO valuation error.
- **What F-047 identified:** [The sprint handoff](../../SPRINT-HANDOFF.20261129-180037.local.md#f-047-medium-a-priced-delivery-received-by-a-manager-contributes-zero-to-the-owners-supplier-totals) traces the separately saved zero to the Owner's **Purchases** and **Total Bought**. The correct FIFO cost in the old runs could coexist with an understated supplier total. [The sprint results](../../SPRINT-RESULTS.20261129-180037.local.md#findings) record the correction and prior local/SQL controls; those controls are separate from this shop-day scenario.

## Current source path

| Leg | What is in the source now |
| --- | --- |
| App send | [`Trial::po_receive_save`](../crates/alm-app/src/purchases.rs#L21-L68) sends quantities and reviewed remaining quantities in `Intent::ReceiveGoods` for Manager. The temporary `"0"` used to parse the form is not a supplied rate on this intent. Owner sends `ReceivePurchaseOrder` with quantity/rate pairs. [`wire::command`](../crates/alm-sync/src/wire.rs#L136-L160) maps both to `receive_purchase_order`; only the priced intent includes `rate_minor` in each line. |
| Local receive | [`ReceiveGoods`](../crates/alm-sync/src/local/commands/purchasing.rs#L142-L171) calls the core as Manager with a zero input placeholder. [`receive_purchase_order`](../crates/alm-core/src/confirmation/purchase_orders/receiving.rs#L78-L94) freezes the order line's rate for the Manager receipt and [writes that value into `PurchaseReceipt.rate`](../crates/alm-core/src/confirmation/purchase_orders/receiving.rs#L160-L186). Owner input `0` is saved as zero. FIFO is a separate calculation and can still use the positive order rate when the input is zero. |
| SQL receive | [`alm_private.receive_purchase_order_api`](../../supabase/migrations/20261209020000_projection_and_replay.sql#L187-L212) checks the reviewed remaining quantities and appends each receipt using the order line rate when `rate_minor` is omitted and the supplied rate when present (including explicit `0`). [`manager_limits`](../../supabase/migrations/20261204000000_permission_matrix.sql#L162-L167) rejects priced Manager input. The [latest purchase lot change](../../supabase/migrations/20261209040000_purchase_and_day_integrity.sql#L1-L19) handles the FIFO cost separately. |
| Owner reporting / Manager redaction | The [Rust book](../crates/alm-core/src/confirmation/purchase_orders/book.rs) and [SQL Owner book](../../supabase/migrations/20261207030000_piece_projection.sql#L58-L77) carry the saved receipt rate. [`supplier_book`](../crates/alm-core/src/confirmation/purchase_orders/supplier_book.rs#L31-L68) sums receipt quantity × saved rate and counts each order with a positive receipt total; the [Suppliers screen](../crates/alm-app/src/views/suppliers.rs#L12-L32) renders that result. The [Rust Manager book](../crates/alm-core/src/projection/book/json.rs#L615-L665) and [SQL Manager book](../../supabase/migrations/20261205000000_manager_book.sql#L71-L82) remove PO line rates; the [current SQL receipt shape](../../supabase/migrations/20261207030000_piece_projection.sql#L177-L188) also has a `null` in the receipt rate slot, as does Rust. A redacted Manager value is not evidence of a saved zero. |
| Owner archive | [Backup creation](../crates/alm-app/src/backup.rs#L66-L88) includes [`Trial::archived_orders`](../crates/alm-app/src/outputs/purchase.rs#L21-L51). [`ArchivedPurchaseOrder::capture`](../crates/alm-core/src/synthetic_read_model/purchase_order/capture.rs#L69-L85) copies the saved receipt date, quantity and rate separately from the order line rate. Later quotes or line rates do not recalculate this receipt. Capture does not repair a historical zero in a saved record. |

For a **new receipt on this source**, the sealed priced delivery implies one counted PO and **2,400 paise (₹24.00)** in Owner supplier purchases, with **800** saved per packet in the Owner book and a new archive. This is derived from the opening sheet and the code, not an observed result or a change to the sealed amounts.

## Current assertions, not run

The example checks [the saved Owner receipt](../crates/alm-sync/examples/shop_day.rs#L127-L132) and [the Owner wire receipt](../crates/alm-sync/examples/shop_day.rs#L439-L446) against `800`; the former `Some(0)` expectation has been removed. The [Manager wire omission and null checks](../crates/alm-sync/examples/shop_day.rs#L419-L430) remain separate, as do the [supplier and archive checks](../crates/alm-sync/examples/shop_day.rs#L561-L596). Keep future observations separate from both earlier exit-1 runs.

The example pins the authority clock to the sealed business day. Normal app startup takes the device date; that does not pin the shop day used by the authority's [Manager close check](../crates/alm-sync/src/local/authority.rs#L38-L56). See the [GUI setup gate](WALKTHROUGH.md#offline-gui-fixture-gate) before any app walkthrough.

## DEC-036 physical stock count: SOURCE ONLY / NOT RUN

The [owner decision](../../docs/DECISIONS.md#dec-036-physical-stock-count-full-packets-and-loose-pieces-f-002) defines the same rules for core, LocalAuthority and SQL `count_stock`. A multi-piece pack uses full packets plus loose pieces; blank loose pieces are not an implicit zero. Stale exact pieces or pack size must refuse the save. See items 5 through 7 and the [ordered first gate](PRETEST-CHANGES.md#ordered-first-gate-not-run) for coverage. Neither the count checks nor the corrected fresh replay add observations here. The sealed figures and both prior exit-1 results remain unchanged.

## Part A and DEC-037 (F-008): SOURCE ONLY / NOT RUN

Part A resolves the historical count-request null replay concern. Verify the same-request retry and changed-request refusal separately from fresh counts. [DEC-037](../../docs/DECISIONS.md#dec-037-owner-backups-leave-the-device-with-the-session-f-008) settles backup retention: an Owner can save a listed backup outside the app or choose an external backup for restore, while app-held Owner copies are removed at session end. See item 8 in [PRETEST-CHANGES.md](PRETEST-CHANGES.md) and the [separate backup check](WALKTHROUGH.md#separate-dec-037-backup-check-not-run). Neither is a new shop-day observation.
