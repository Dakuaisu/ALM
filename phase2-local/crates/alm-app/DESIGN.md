# ALM app design system

## 1. Atmosphere & identity

ALM is a compact shop-management interface. Its existing frozen HTML styling is the visual
reference: familiar table and form controls, clear status colors, and a responsive app shell.

## 2. Color

`ui/alm.css` defines the light, dark, and system palettes. Use its semantic variables:
`--bg`, `--bg2`, `--panel`, `--panel2`, `--line`, `--line2`, `--txt`, `--mut`, `--mut2`,
`--brand`, `--brand2`, `--accent`, `--accent-weak`, `--good`, `--warn`, `--bad`, and their
status backgrounds and borders. Do not introduce new raw colors in screen markup.

## 3. Typography

The existing body uses the Inter/Segoe UI/system sans-serif stack at 13.5px and 1.45 line height.
Shared styles provide 17px page headings, 13px buttons and table cells, 12px small buttons,
and 11–11.5px section labels and help text. Numeric cells use tabular figures via `.num`.

## 4. Spacing & layout

Follow the existing `.card`, `.row`, `.tbl-wrap`, and table styles rather than introducing
screen-specific visual values. The existing system uses compact 6–24px spacing, a 24px content
inset on desktop and 12px on narrow screens, and an overflow-scrolling table container.

## 5. Components

- **Card:** `.card` with `.sectit` and optional `.help`; default surface and border tokens.
- **Button:** `.btn`, with `.primary`, `.sm`, and `.danger` variants; hover, active, and visible
  keyboard focus states come from the shared stylesheet. Buttons retain semantic labels.
- **Data table:** `.tbl-wrap > table` with header and body rows; an `.empty` row represents an
  empty list. Actions use native buttons and, for confirmation, native `details`/`summary`.
- **Modal and input:** shared `.modal`, `.inp`, and `views::widgets` markup preserve labels,
  focus indication, and keyboard operation.
- **Autocomplete:** `.autobox` pairs the input with a compact `.btn.sm` Browse control.
  `.autolist` retains its existing surface and row styling; the keyboard-selected row uses
  the same accent as hover. Browse and result buttons remain independently actionable.

## 6. Motion & interaction

Use the existing button, navigation, and modal transitions. New actions do not add animation.
The existing reduced-motion rules remain in `ui/alm.css`.

## 7. Depth & surface

Cards and tables use `--panel`, `--line`, `--radius`, and `--sh-sm`; modals use `--sh`.
Buttons use `--radius-sm` and the existing semantic foreground/background states.

## 8. Accessibility constraints & existing debt

Controls must remain keyboard accessible, visibly focused, named, and usable with the existing
48px coarse-pointer minimum in `ui/app.css`. Narrow tables remain horizontally scrollable.
The original HTML's compact text sizes, inline spacing, and emoji labels are existing styling;
this task does not redesign them. Browser and assistive-technology verification is outstanding.
