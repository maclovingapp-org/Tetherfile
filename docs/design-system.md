# Tetherfile design system

Owner decision, 21 Nov 2026: Tetherfile uses the native macOS look, following the Macloving Mac UI rules
(`macloving-mac-ui`: the main-window profile, the compact sidebar, the inspector and Settings profiles). This
replaces the earlier "Ticket" design (custom palette, Plus Jakarta Sans, custom glyphs), which is gone from the
code. The ten concepts in `docs/concepts/` are history, not the current direction.

## Window

```
+------------------------------------------------------+
| o o o  translucent window material (sidebar)         |
|         +------------------------------------------+ |
| Phones  | [‹ ›] [Internal storage › DCIM]  [⇣4][…] | |
| Storage |  files (inset table / icons)  | Transfers| |
| Places  |                               | inspector| |
| [Import]|  footer: counts, free space   |          | |
+------------------------------------------------------+
```

- `.windowStyle(.hiddenTitleBar)`; the window background is an `NSVisualEffectView` (`.sidebar`, `.behindWindow`,
  follows window activity). The window moves from the strip above the container and the sidebar's top; content
  drags (selection, file drags) are never taken by the window background.
- Sidebar: 228 pt, always visible, drawn with a `ScrollView` (no `List`, no toggle; `CommandGroup(replacing:
  .sidebar)` removes the menu item). Sections: Phones (name, % used or the state such as Locked), Storage (free
  space), Places. Import Photos (`.glassProminent`) and Disconnect (`.glass`) are pinned at the bottom.
- Container: `controlBackgroundColor`, 12 pt continuous corners, 12 pt margin top/right/bottom, shadow black 2%
  radius 5 y 1. Each screen draws its own top bar first inside it (`Screen` in `MainWindow.swift`).
- Top bar: 14 pt top and sides, 10 pt bottom; 36 pt capsule controls 10 pt apart in one `GlassEffectContainer`.
  Back/Forward, the breadcrumb (fits its content, steps collapse to "…"), the transfers toggle with the count,
  New Folder and Sort, List/Icons, search (⌘F focuses it, Escape clears).
- Transfers inspector: the Macloving inspector style, a flat `quaternaryLabelColor` 60% panel with 18 pt corners,
  320 pt wide, 12 pt gutter and right/bottom clearance, width reserved in the layout (never over the table). Cards
  inside use 10 pt corners (18 − 8 inset). Name clashes are answered in the card: Replace, Skip, Keep Both, and
  "Do this for every name clash" for folder copies.

## Type

System font only, four sizes: 11 (`.subheadline`: secondary text, headings), 13 (`.body`, `.headline`), 15
(`.title3`: inspector and sheet titles), 22 (`.title`: status-page titles). Numbers that change use monospaced
digits. The Text Size setting enlarges only the file list and icon view (`Typeface.listFont`).

## Colour

System colours and the accent from System Settings (`Palette` in `DesignSystem.swift`): window, container,
separator, label levels, quaternary for hover and tracks, `controlAccentColor` for selection and progress, green /
orange / red for status, always with a word or symbol. No custom palette, gradients or tinted glass.

## Symbols and icons

SF Symbols through `Glyph` (`Glyphs.swift`), one symbol per action everywhere; `AppTests` checks each exists.
File rows use the system file-type icons (`FileIcon`, as in Finder) until the photo thumbnail arrives.

## Compact sidebar rows (shared with Settings)

28 pt rows, 14 pt symbol in an 18 pt column, 8 pt gap, 13 pt label (semibold when selected), 8 pt corners, 12 pt
outer inset. Selected row: regular glass; hover: quaternary fill. Trailing status/counts keep their width; the name
truncates in the middle, with a tooltip.

## Settings

A 700 × 460 window: search and the categories (General, Import Photos, Storage) on the left, a compact page title
and native grouped forms (`.formStyle(.grouped)`) on the right. Search filters the categories and the rows on the
page, with a no-results line.

## Other surfaces

Sheets (Import Photos), alerts, menus and Quick Look keep the system presentation. Status pages (locked, charging
only, another app, failed, unplugged, safe to unplug, no phone) are a leading column: symbol, title, one sentence,
numbered steps, standard buttons. Onboarding uses the MaclovingOnboarding template's native style with SF Symbol
rows and the real app icon.
