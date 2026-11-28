# alm-app (Tauri development trial)

Rust renders every screen's HTML from `alm-core` results; `ui/glue.js` only sends the
clicked action and form fields and shows the returned HTML. Screens read the seeded
synthetic fixture (`alm-core` feature `demo-fixture`) and are development-only.

```sh
cargo run --locked --offline -p alm-app
cargo tauri android build --debug --apk --target aarch64
```

## Generic glue

`ui/glue.js` has no screen code. Rust markup drives four generic behaviours:
`<template id="screen-modal">` opens the overlay (its × carries the closing command);
`form[data-live]` sends its fields plus `_changed` after typing and replaces the
`data-target` fragment; `input[data-search]` lists Rust options whose `data-fill` query
string fills the form (`data-submit` submits an intent); `button[data-copy]` writes the
command's text to the clipboard. Tests: `node --test tests/*.test.cjs`.

## DEC-035 packet display

`src/quantity_display.rs` formats exact nonnegative packet ratios with Indian digit grouping
and the HTML `fmtN` display precision (two decimal places, rounded, without trailing zeroes).
It formats exact stock piece counts using the current nonzero pack size, for example 93 pieces
in a pack of 10 as `9 + 3pc`; exact multiples remain whole packets. Display rounding never
changes stored quantities. The existing integer grouping helper is shared with GST printing.

Stock, Reorder, Order, Products and dead-stock labels use the current ledger's exact piece
count and current pack. Dashboard and Sales add the exact packet ratios from each sale's frozen
pack snapshots before formatting. Stock quantities come from the same checkpoint's Owner book
or cost-free Manager book; no whole-packet `on_hand` field is reinterpreted as pieces. Manager
views continue to exclude buy rates, FIFO lots, stock value and profit (DEC-034).

The core also exposes `open_daily_piece_movement_register` with signed piece balances and the
current display pack. Newly recorded receipts retain the credited product and pack snapshot in
the existing book representation. Older receipts without these snapshots produce an explicit
missing-snapshot error instead of a guessed historical balance. The older whole-packet movement
API remains for compatibility; the app currently has no dated movement screen. The source oracle
is `ALM_Business_Manager.html` lines 394–398, 1033–1062, 1150–1157, 2760–2799 and 6110–6129;
DEC-035 is in `docs/DECISIONS.md`.

## Platform notes

- **Android safe area.** The system-bar and display-cutout padding is applied natively in
  `gen/android/app/src/main/java/in/alm/trial/MainActivity.kt` (a
  `setOnApplyWindowInsetsListener` on the content view that pads it by the system bars, cutout
  and on-screen keyboard (IME), so the WebView ends at the keyboard and search lists stay visible). `tauri android init` regenerates `gen/android`
  and overwrites this file: reapply the listener after any regeneration and re-check that the
  header clears the status bar and the footer clears the navigation bar.
- **Android printing and sharing** go through the same `MainActivity.kt` (`AlmAndroid.print`
  via `PrintManager`, `AlmAndroid.share` via `ACTION_SEND`); they are lost on regeneration too.
- **macOS printing.** WKWebView ignores `window.print()`, so the page calls the
  `print_page` command (`WebviewWindow::print()`).
- **Device date.** The page sends the device's local calendar date once at start (`start`
  command); Rust parses it and owns every date rule.
