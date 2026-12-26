# Auto-type by window title

Called over an app, the command palette (⇧⌘Space) can put the login that the window's title names first, and ↵ types
what a rule says instead of the username and password. It's made for terminals: with the window titled
`root@web-1: ~` and `sudo` waiting, ⇧⌘Space ↵ types the password of the login named `web-1` and presses Return.

It's off until you turn on **Settings › Shortcuts › Match the window's title**. Like all typing into other apps, it needs
Accessibility for **Triwarden Auto-Type**.

## Rules

A rule says which window it is for and which keys to press there:

```
@{name} => password enter
```

**Window** is text to find in the title. Upper and lower case are the same.

| Write | To find |
| --- | --- |
| text | That text, starting and ending where words do. Letters, digits, `-` and `_` make up words, so `@web-1` isn't found in `root@web-10` or `root@web-1-old`, but is in `root@web-1.example.com` |
| `*` | Anything, or nothing: `Proxmox*{host}`. Text next to a `*` can be part of a longer word, but a placeholder's value never is |
| `{name}`, `{username}`, `{host}` | The login's name, username, or first website's host |
| `{field:Alias}` | The login's custom text field named Alias. Hidden fields can't be used here |

A login that has no value for a placeholder doesn't match.

**Keys** are pressed in order, separated by spaces.

| Write | To type |
| --- | --- |
| `username`, `password` | The login's username or password |
| `totp` | The current one-time code |
| `field:PIN`, `field:"Root password"` | A custom text or hidden field |
| `tab`, `enter` | That key |

There is no way to write other text: a rule only types the login's own values. If the login is missing one of them, or a
value contains a line break or another control character (typed into a terminal, that would press Return halfway),
nothing is typed and the palette says why.

## One rule for every login, and exceptions

The rule in Settings is for every login, so its window part has to name the login with a placeholder.

A login's own rule goes in a custom field named `autotype`, and replaces the one in Settings for that login.

| `autotype` field | What it does |
| --- | --- |
| `Cisco AnyConnect => username tab password enter` | Types into the window with that title |
| `@{name} => username enter password enter` | Same window as the general rule, other keys |
| `off` | Never matches this login by title |

Add several `autotype` fields for several windows. A rule with a mistake matches nothing, and the palette shows the
mistake under the login. Custom fields sync like the rest of the login, and other Bitwarden clients show them as plain
fields. Any client is welcome to support the same format.

## What happens on ↵

- Several logins can match. The one whose rule accounts for more of the title comes first: `web-1.example.com` before
  `web-1`.
- ↵ types the rule's keys, and the palette's footer names them. ⌃↵ and ⌥↵ still type just the username or the password.
- ↵ pressed before the title is known waits for it, then runs the result that was highlighted. If the title put another
  login there, nothing is typed: press ↵ again.
- The global shortcut that types an app's only login (⌥⌘\\) never types by title. It opens the palette, with the match
  first. The menu bar panel doesn't match titles.
- Browsers and websites installed as apps aren't matched by title, because a page can call itself anything. They have the
  front tab's address and the browser extension.

## Safety

- **A title is a hint, not proof.** A terminal's title can be set by whatever runs in it, a remote server included. That's
  why a match is always shown first and typed only when you press ↵. Look at the name before you do.
- **Triwarden can't see what the window is waiting for.** If there's no password prompt, the password ends up on the
  command line, and `enter` runs it. Leave `enter` out of the rule if you'd rather press Return yourself.
- Anyone who can edit a shared login can edit its rule and its values. They could make it match your windows and put a
  command where the password was. The palette's footer shows the keys, not the values.
- Titles are read only while the setting is on, and are never saved or logged.
