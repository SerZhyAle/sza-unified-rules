# PQShell.Modern - UI kit conformance record (`UI-01`..`UI-54`)

Companion conformance record for `PQShellModern.exe` (`tools/harness/portfolio/gui/modern/`), consuming pinned `Sza.UiKit` `26.1227.1748` (`net10.0-windows`, WPF). Cites binding contracts by id and section only (zero catalog filesystem paths).

## Checklist

| Row | Contract(s) | Status | Evidence / Note |
| --- | --- | --- | --- |
| `UI-01` Window shell | `WINDOWS-UI 0.16` §19.1 A-E | [x] | `ModernShellWindow` (`KitWindow`, `WindowKind.Shell`, DWM `ApplyTitleBar`); verified on `STAGING2` (100/125/150%, Light/Dark, DWM frame) |
| `UI-02` Left menu tree | `SETTINGS-NAVIGATION 2.8` O-R | [x] | `BuildNavTree()` with glyphs, selection fill, weight 600, persisted via `PqKitHost.LoadNavState`/`SaveNavState` |
| `UI-03` Menu groups | `SETTINGS-NAVIGATION 2.8` S-X, AD | [x] | Collapsible `NavSection` groups (`Workspace`, `Operations`, `Diagnostics`, `Shell`), `InitiallyOpen = true` |
| `UI-04` Jump row | `SETTINGS-NAVIGATION 2.8` Y-AA | [x] | Tear-off window actions and `nav.open-external` links (`Open in VS Code`, offline HTML help) |
| `UI-05` Data tree (places) | `WINDOWS-UI 0.16` §19.5 T-X | N/A | PQShell.Modern surfaces use tabular lists, not hierarchical places trees |
| `UI-06` Page header | `WINDOWS-UI 0.16` §19.1 J-L | [x] | Identity-tinted glyph, title, concise purpose, compact `Shell` menu + `?` help button (`layoutIssues=0` on `STAGING2`) |
| `UI-07` Search boxes | `WINDOWS-UI 0.16` §19.1 M-P, §19.6 G | [x] | Rail search (`Search (Ctrl+F)`), table filter boxes, and Markdown/Terminal search |
| `UI-08` Status line | `WINDOWS-UI 0.16` §19.6 R-V | [x] | Bottom status line with live banner, repo count, theme, and density (`BuildStatusLine`) |
| `UI-09` Sparse-page flow | `WINDOWS-UI 0.16` §19.2 C-G | [x] | Appearance and About use `Sza.UiKit` `SettingsPage` / `ReportDialog` flow |
| `UI-10` Collapsible group | `COLLAPSIBLE-GROUP 1.4` §9 D-H | [x] | `CommandLogConsoleHost` and `queue.steer` collapsible groups with count and summary |
| `UI-11` Setting row, description and hint | `APP-SETTINGS 0.10` §14; `WINDOWS-UI 0.16` §19.2 J, L-R | [x] | `BootstrapShellSpec`, `NewSpecDialog`, `RegisterProjectDialog`, `ProviderRoutesWindow` |
| `UI-12` Apply modes and validation | `APP-SETTINGS 0.10` §14; `WINDOWS-UI 0.16` §19.3 A-B | [x] | Instant theme/density toggles; validated `DraftResult.Refused` in New Spec, Register, and Grade Routes |
| `UI-13` Check box and on/off options | `BOOLEAN-OPTION 2.3`; `WINDOWS-UI 0.16` §19.3 H-I | [x] | `BoolSetting` and `ChoiceStyle.Radio` (ticket type, auto-enable default off, terminal toggles) |
| `UI-14` Choice editor | `WINDOWS-UI 0.16` §19.3 D, J-L, §19.9 | [x] | `ChoiceSetting` dropdowns (project, complexity, permission mode, theme, density) |
| `UI-15` Text editor, read-only text, path | `WINDOWS-UI 0.16` §19.3 C, M-P | [x] | `TextSetting` with placeholder, monospace/LTR path values, selectable read-only Doctor/Error reports |
| `UI-16` Number editor | `WINDOWS-UI 0.16` §19.3 Q-U, §19.9 | [x] | `NumberSetting` for 0-100 exact grade, scrollback lines, and reserve percent |
| `UI-17` Shortcut editor | `INPUT-CHORD 0.7` Q-R; `WINDOWS-UI 0.16` §19.3 X-Y | N/A | No customizable shortcut-binding editor UI in PQShell.Modern |
| `UI-18` Secret editor | `WINDOWS-UI 0.16` §19.3 V-W | N/A | PQShell.Modern stores no secrets, tokens, or passwords |
| `UI-19` Editor states | `WINDOWS-UI 0.16` §19.3 B, E-G | [x] | Supplied by `Sza.UiKit` `26.1227.1748` dictionaries; verified in Light/Dark on `STAGING2` / `HW11` |
| `UI-20` Buttons | `BUTTONS 2.5` §13 O, T-Y | [x] | `KitCommand` variants (`Primary`, standard, `Submenu`, `DisabledReason`) across bar/dialog rows |
| `UI-21` Glyph-only controls and names | `BUTTONS 2.5`; `ICON-RENDER 0.29` | [x] | `PqKitStrings` tooltips + `AutomationProperties.SetName` / `PageHelpTip` |
| `UI-22` Command bar | `BUTTONS 2.5` §13 Q-S | [x] | Compact header `KitCommandBar` with `shell.menu` grouping preventing overflow at 100/125/150% DPI |
| `UI-23` Menus and context menus | `WINDOWS-UI 0.16` §19.4 B-F, §19.9; `ICON-SET 0.51` §42 | [x] | `shell.menu`, `Stop` submenu, `Columns` chooser, and row context menus (`Shift+F10`/`Apps`) |
| `UI-24` Link, shortcut text, rule | `WINDOWS-UI 0.16` §19.2 H, §19.4 J; `APP-STYLE 0.16` K | [x] | About links, `help:` Markdown links, inline shortcut hints, kit hairlines |
| `UI-25` List with columns | `WINDOWS-UI 0.16` §19.5 A-I, §19.9; `APP-BEHAVIOUR 0.16` rule 2 | [x] | `PqDataTableHost` / `KitList` (`ColumnSizing.User`), persistent width/order/visibility/sort across restart (`STAGING2` Phase 2 PASS) |
| `UI-26` Selection | `WINDOWS-UI 0.16` §19.5 J-O; `APP-STYLE 0.16` J | [x] | Kit selection fills paired with non-color `[HELD]`/`[PIN]`/`[NEXT]` text/glyph cues |
| `UI-27` Details pane | `WINDOWS-UI 0.16` §19.5 P-S, §19.9 | [x] | Selected-row `SettingGroup` details on Projects, Queue, Limits, Providers, and empty placeholder |
| `UI-28` Placeholder, empty, loading, error | `WINDOWS-UI 0.16` §19.6 D-G, §19.9 | [x] | `EmptyState` guidance, loading indicator, Retry error strip; `ProvidersWindow` degrades gracefully to local registry when `pq.ps1` is absent |
| `UI-29` Controls of a hand-written body | `WINDOWS-UI 0.16` §19.8 A-B | [x] | Enforced by `pqshell-modern-shell.tests.ps1` Case 5 (`W2-xaml`, `W2-control`, `W2-template`, `W2-kit-style`, `W2-window-subclass`, `W3-colour`, `W8-winforms`) |
| `UI-30` Information, success, warning, error and lock bars | `WINDOWS-UI 0.16` §19.6 H-J, §19.9; `APP-STYLE 0.16` L | [x] | Non-color tone cues (`Tone.Ok`, `Tone.Info`, `Tone.Warning`, `Tone.Danger`) across banners and strips |
| `UI-31` The four part states | `WINDOWS-UI 0.16` §19.2 N, §19.6 K-O | [x] | `IInstalledParts` implemented via `AllInstalledParts` in `PqKitHost` |
| `UI-32` Progress | `WINDOWS-UI 0.16` §19.6 P-Q, §19.9 | [x] | Kit loading progress bar paired with `Loading..` / `Checking..` strings |
| `UI-33` Tooltips | `WINDOWS-UI 0.16` §19.4 G-I, §19.9 | [x] | Kit tooltip style with `PqKitStrings` and command descriptions |
| `UI-34` Tabs | `WINDOWS-UI 0.16` §19.1 Q-R, §19.9 | N/A | Unused by UI kit standard; navigation uses left `NavTree` |
| `UI-35` Scroll bars | `WINDOWS-UI 0.16` §19.2 S-T, §19.9 | [x] | Kit-themed system scrollbars; zero NaN/Disabled-clipping `ScrollViewer`s verified on `STAGING2` |
| `UI-36` Floating notice and on-air chip | `WINDOWS-UI 0.16` §19.6 W-Z, §19.9 | [x] | `IPageSession.Notify` and `KitNoticeAlertSink` for Session Deck alerts |
| `UI-37` Dialog frame | `BUTTONS 2.5` §13 N; `WINDOWS-UI 0.16` §19.7 B-D, §19.9; `APP-BEHAVIOUR 0.16` rule 5 | [x] | `KitDialog` / `WindowSpec` frames across all secondary windows (`About`, `Doctor`, `Limits`, `Providers`, `Routes`, `New Spec`, `Register`, `Reports`) |
| `UI-38` The nine dialog frames | `WINDOWS-UI 0.16` §19.7 H-J | [x] | Reuses `ReportDialog` and `EditorDialog` from `Sza.UiKit.Dialogs`; zero raw `Form`/`Window` subclasses |
| `UI-39` Message inside a dialog | `WINDOWS-UI 0.16` §19.7 K-M | [x] | Status glyph, headline, and plain-language guidance in `Doctor`, `Reports`, `About`, and `New Spec` errors |
| `UI-40` Opening a window | `WINDOWS-UI 0.16` §19.1 S-V | [x] | `KitApp.OpenWindow` via `ModernShellWindow` / `OperationalDialogCoordinator` single-instance registry |
| `UI-41` Glyph set | `ICON-SET 0.55`; `ICON-RENDER 0.29` | [x] | `KitGlyphPack.Default` embedded icons plus `PqKitGlyphs` (`IKitGlyphProvider`) frozen product silhouettes; zero private icon files |
| `UI-42` Glyphs in the tree | `SETTINGS-NAVIGATION 2.8` AB-AC | [x] | 16-unit monochrome glyphs rendered across `NavTree` rows |
| `UI-43` Glyph in a page header | `ICON-RENDER 0.29` | [x] | 20-unit page header glyph tinted by `PqThemePalette.IdentityInk` |
| `UI-44` Status glyphs and tones | `ICON-RENDER 0.29` §43; `APP-STYLE 0.16` M-N | [x] | Status glyph + tone + literal word (`Active`, `[HELD]`, `[PIN]`, `[OK]`, `[OFF]`) paired together |
| `UI-45` Glyph direction | `ICON-RENDER 0.29` | N/A | English-only LTR build; RTL mirroring is not shipped |
| `UI-46` Colour roles and themes | `APP-STYLE 0.17` H-I, O-Q; `WINDOWS-UI 0.16` §19.5 O, §19.8 K | [ ] | `KitPaletteBridge` with WCAG AA `>= 4.5:1` Light/Dark overrides (`PqThemePalette.cs` sole colour file); Light & Dark verified live on `STAGING2` / `HW11`. Open hardware item: live OS High Contrast theme toggle |
| `UI-47` Sizes, type and spacing | `UI-SIZING 1.5`; `WINDOWS-UI 0.16` §19.8 H-J, §19.9 | [x] | `KitMetrics.ForProfile` (`Compact` default / `Ordinary` toggle) with live `ScaleChanged` |
| `UI-48` Scale | `WINDOWS-SCALE 0.4` §11 E | [ ] | `PerMonitorV2` manifest; verified live on `STAGING2` at 100%, 125%, and 150% DPI (`layoutIssues=0`). Open hardware item: physical multi-monitor mixed DPI & 175% |
| `UI-49` Right-to-left | `WINDOWS-UI 0.16` §19.8 E-G | N/A | PQShell ships English-only (`IsRightToLeft => false`); paths/targets enforce LTR |
| `UI-50` Keyboard and focus | `WINDOWS-UI 0.16` §19.8 B-D, §19.9 | [x] | `F1` help, `F5` refresh, `Ctrl+F` search, `Esc` close/clear, `Shift+F10`/`Apps` row menu, keyboard traversal |
| `UI-51` Screen-reader names | `APP-BEHAVIOUR 0.16` rule 9 | [ ] | `AutomationProperties.Name` and `AutomationId` set on tables, search boxes, command bars, and icon controls. Open hardware item: spoken screen-reader output run |
| `UI-52` Strings and languages | `APP-BEHAVIOUR 0.16` rule 7; `PRODUCT-IDENTITY 0.12` §13 | [x] | `PqKitStrings` delegates matching English strings to `KitDefaultStrings("en")` with product wording overrides, two-dot ellipses (`..`), un-translated product name (`PQShell`) |
| `UI-53` Window placement | `APP-BEHAVIOUR 0.16` rule 10 | [x] | `PqKitHost.LoadPlacement` / `SavePlacement` persisted in `modern-ui-state.json` |
| `UI-54` Help route | `CONTEXT-HELP 0.11` §14 T | [x] | `F1` and header `?` route through `PqKitHost.HelpMap` (`KitHelpMap`) and `PqContextHelpCatalog` to `ContextHelpWindow` (`22`+ topics, offline HTML fallback); verified live on `STAGING2` / `HW11` for main window, Provider Limits, Doctor, and About |

## Sign-off

- **Surface name & version:** `PQShellModern.exe` `2026.12.25.6` (from `CANON_VERSION`), `Sza.UiKit` `26.1227.1748` (`net10.0-windows`, WPF)
- **Static & fast gates:** `pqshell-modern-shell`, `pqshell-state`, `pqshell-terminal`, `assert-portable.ps1`, `check-rules.ps1`, `check-documents.py` (all exit `0`)
- **Stage verification:** `STAGING2` (`1920x1080`) at `100%`, `125%`, and `150%` display scaling in Light and Dark themes (`Phase 1` visual-tree audit + `F1` help + `Phase 2` column persistence restart check + DWM frame capture `dwm-frame-100.png`)
- **Open hardware-only items:**
  - `UI-46`: live Windows High Contrast OS theme toggle (code uses `KitPalette.HighContrastBase`, untested on real OS High Contrast session)
  - `UI-48`: physical multi-monitor mixed-DPI dragging and `175%` scaling
  - `UI-51`: spoken screen-reader output verification (Narrator/NVDA)
- **Limitations of `STAGING2`:** single virtual display, virtual GPU, Windows 11 Pro 26H2 (`uk-UA`), no `pq.ps1` checkout on guest (live CLI fallback verified on `ProvidersWindow`), not a real-host I/O benchmark.
