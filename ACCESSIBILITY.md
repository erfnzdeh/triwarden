# Accessibility

Triwarden should work fully with VoiceOver, with the keyboard alone, and for people with low vision.
If something gets in your way, please [open an issue](https://github.com/sinhong2011/triwarden/issues)
with the `accessibility` label.

## VoiceOver

- While VoiceOver or Switch Control is running, the vault list and sidebar become standard macOS lists (they
  switch back when it stops). VoiceOver then reads the item list like Mail's message list (“table, row 1 of 231,
  Airbnb, selected”) and follows ↑ / ↓, and reads the sidebar like Finder's, with “expanded”/“collapsed” groups.
  The list's A–Z (or month) headings become a rotor: VO-U, then Letters or Months, lists the first item of each, and
  Return goes there; once Letters or Months is picked, VO-⌘-↓ / VO-⌘-↑ go to the next or previous one.
  To keep the standard lists on at other times, turn on **Settings › General › Use standard macOS lists**.
- Settings, the edit sheet and the login form are standard SwiftUI controls, so they read with their visible labels.
- Every icon-only button has a spoken label: favorite, edit, trash, restore, delete forever, lock,
  reveal/hide, copy *field*, generate password, remove field, clear search, retry Touch ID, open item.
- Vault rows, Quick Search results and AutoFill rows read as one element (name, then username or site).
  In the app's own drawn list a vault row has the button trait, and the selected one the selected trait; in the
  standard list it is a table row. A sidebar row reads its name and count together (“My vault, 211”).
- In the command palette (⇧⌘Space) the keyboard stays in the search field, like Spotlight or Alfred. Once you stop
  typing, VoiceOver reads the first result and its place (“GitHub, jane@example.com, 1 of 5”), or “No results”;
  ↑ / ↓ read each result as they move to it, and → reads the item's actions. Return, ⌥⌘C (password), ⇧⌘C (username)
  and ⌃⌘C (code) act on the result just read, and a copy is announced (“Password copied”). Pressing a result with
  VoiceOver (VO-Space) only highlights it, so the palette stays open; its actions (VO-⌘-Space) list Copy Password,
  Open in Vault and the rest.
- Menu bar panel rows read the same way (a code row also reads its current code), with a hint for what a
  click does (“Copies the code”). Copy Username, Copy Password, Copy code, Open Website and “Fill into *app*”
  are its actions. The status dot in the footer always reads the sync state and server.
- Segmented controls (Favorites / Codes / Recent, Password / Passphrase, …) read as a named group of buttons, the
  chosen one “selected”.
- Watchtower and password strength never rely on colour alone. Each colour dot has a text label
  (“Weak”, “Reused in 2 items”, “Strong · unique”).
- Secrets are hidden by default and announced as secure text until you choose Reveal.

## Keyboard

| Action | Keys |
|---|---|
| Filter the vault list | ⌘F |
| Find items or run commands | ⇧⌘Space |
| Move through items | ↑ / ↓ in the item list (⇧ or ⌘ to select several, ⌘A for all, Esc to clear) |
| Move through the sidebar | ↑ / ↓; → opens a group, ← closes it or goes up to the group a row is in |
| New login / secure note / folder | ⌘N / ⇧⌘N / ⌥⌘N |
| Edit item | ⌘E |
| Move to Trash | ⌘⌫ |
| Password generator | ⌘G |
| Command palette from anywhere | ⇧⌘Space by default (Settings › Shortcuts); ↑ / ↓ selects, ↵ opens, ⌘↵ copies password, ⌥↵ copies code, Esc closes. Over another app: ↵ types both fields, ⌃↵ username, ⌥↵ password, ⇧ also submits |
| AutoFill picker | type to search, ↑ / ↓, Return to fill or sign in |
| Menu bar panel | Tab moves between search, tabs and items (with Keyboard navigation on in System Settings); Return or Space does what a click does |
| Segmented controls | Tab moves between the choices (with Keyboard navigation on); Space chooses |
| Lock | ⇧⌘L |
| Sheets and dialogs | Return confirms, Esc cancels |

With Full Keyboard Access on (System Settings › Keyboard › Keyboard navigation), Tab reaches every control.

## Contrast

The brand colour is the sky blue of the mascot's tail, #80C5EF. It is used as a **fill** (buttons, the vault mark,
selection) with navy text, and a deeper vivid sky carries blue **text** where it has to be readable on light
backgrounds (WCAG 2.2 AA, relative-luminance formula):

| Use | Light | Dark |
|---|---|---|
| White labels on primary buttons | white on flat #0F74B3: **5.04:1**; Increase Contrast uses navy on #80C5EF: **7.86:1** | same |
| Navy text on tail-blue selection | #0B2A40 on #80C5EF: **7.86:1** | same |
| Blue text / links / icons | #0F74B3 on #F2F2F7: **4.51:1** (5.04:1 on white) | #80C5EF on #1E1E1E: **8.85:1** |

All other text uses system semantic colours (`.primary`, `.secondary`), which follow macOS Increase Contrast.
Count badges (Watchtower) use black on orange: about **10:1**.

## Motion

The animated dial, secret decoding, arrival effects and shared button, chip, segmented-control and copy-feedback
animations respect **Reduce Motion**. Shared controls use one animation policy; button press scaling is also disabled.
The standard lists (see VoiceOver above) change without animation: rows, groups and selection switch at once.

## Known gaps

- App windows, settings and the menu bar disable SwiftUI transaction animations with Reduce Motion.
  AppKit panels and system-provided animations still follow macOS behavior; a complete real-hardware walkthrough remains necessary.
- There is no automated accessibility test yet. Checks so far are code review, snapshot review and a
  VoiceOver pass over the vault list and sidebar on real hardware (reading the accessibility tree and what
  VoiceOver speaks). A full walkthrough of the other screens is tracked in the issues.
- In the standard sidebar, collapsing a group is announced as “row 2 collapsed” without its name: SwiftUI gives a
  disclosure group's row no name of its own. Moving onto the row reads it in full (“All Items, 231, expanded”).
- The UI tests click through the drawn lists (`--drawn-lists`); the standard lists are checked by hand
  (`--native-lists` shows them without VoiceOver).
