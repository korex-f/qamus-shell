# qamus for the Omarchy shell

A dictionary overlay for the [Omarchy](https://omarchy.org/) shell, built on [qamus](https://github.com/korex-f/qamus), an offline English and French dictionary for the command line.

![The overlay looking up "maison"](preview.png)

## Features

- Type a word and see suggestions as you type (English and French, tagged `EN` and `FR`).
- A compact preview of the selected word: IPA, translations with gender, the first definitions and synonyms.
- `Enter` opens the full entry in a floating terminal.
- Copy a word in any app and a small card appears under the pointer.
- A "Recent" list of the words you looked up, shown when the query is empty.
- An optional bar widget: click for the overlay, right click for the switches and recent words.
- Follows the Omarchy theme and language (English and French).

The plugin has no dictionary logic of its own. It runs `qamus suggest` and `qamus <word> --offline --json` and shows the answer as plain text.

## Requirements

| What | Why |
|---|---|
| `qamus` 0.1.4 or newer, on the shell's `PATH` | the dictionary. Install options: [github.com/korex-f/qamus#install](https://github.com/korex-f/qamus#install) (AUR, Homebrew, Nix, release packages, cargo) |
| the en-fr data pack: `qamus data install en-fr` | offline entries |
| `wl-clipboard` (`wl-copy`, `wl-paste`) | copy a translation, copy lookup, selection key |
| `jq` | the selection key |
| Omarchy 4.6 or newer | the shell |

## Install

```bash
omarchy plugin add https://github.com/korex-f/qamus-shell --enable
```

Restart the shell once after installing or updating (`omarchy restart shell`), because a running shell can keep using the old files. Update later with `omarchy plugin update io.github.korex-f.qamus`.

Open it once to try: `omarchy-shell shell toggle io.github.korex-f.qamus`.

## Keybindings

Add this block at the end of `~/.config/hypr/bindings.lua`:

```lua
-- qamus: begin
do
  local qamus = os.getenv("HOME") .. "/.config/omarchy/plugins/io.github.korex-f.qamus/hypr/qamus.lua"
  local file = io.open(qamus, "r")
  if file then
    file:close()
    pcall(dofile, qamus)
  end
end
-- qamus: end
```

| Keys | Action |
|---|---|
| `SUPER` + `CTRL` + `Q` | toggle the dictionary |
| `SUPER` + `SHIFT` + `CTRL` + `Q` | open it with the highlighted text (primary selection) as the query |

Check that they are free on your setup with `omarchy menu keybindings --print`. To use other keys, copy the `o.bind` lines from `hypr/qamus.lua` into `bindings.lua`.

Inside the overlay:

| Key | Action |
|---|---|
| typing | search (debounced, stale answers are dropped) |
| `Down` / `Tab`, `Up` / `Shift+Tab` (also `Ctrl+N` / `Ctrl+P`) | move the selection |
| `Enter` | open the full entry in a floating terminal and close |
| `Ctrl+C` or `Ctrl+Y` | copy the first translation with `wl-copy`, then close |
| `Ctrl+Delete` | forget the selected recent word (empty query only) |
| `Ctrl+Shift+Delete` | clear the whole history (empty query only) |
| `Esc`, click outside | close |

A query that starts with `-` is not looked up.

## Bar widget

A small dictionary icon for the bar. Put it on the bar with:

```bash
omarchy bar put io.github.korex-f.qamus --section right
```

(or add it from the bar settings; `omarchy bar move` places it elsewhere). The shell must be restarted once after updating the plugin, since the widget is a new file (`omarchy restart shell`).

| Click | Action |
|---|---|
| left | open or close the overlay, same as the keybinding |
| right | a card with the **Copy lookup** and **History** switches, **Clear history**, and the last 5 recent words (a click opens the overlay on that word) |

The icon is dimmed while copy lookup is off, and its tooltip says so. The switches change the same `copyLookup` and `history` settings described below, so the keybinding, the shell settings and the widget always agree. When the widget is on the bar, the shell saves these settings in its bar entry in `shell.json` instead of the plugin entry; the plugin reads both. The widget starts no timer and no process of its own, and reads the history file only after you open its card.

## Copy lookup

Copy a word with `Ctrl+C` in any app (double-click it first) and a small card appears just below the mouse pointer: headword, IPA, the first translations and, when it adds something, one short definition. It is looked up offline.

- The card does not take keyboard focus, so your app keeps it. It goes away after about 6 seconds, when the pointer moves away, on the next copy, or on click. Clicking it opens the overlay with the word filled in.
- Wayland does not tell the shell where a word is, so the card goes at the pointer.
- It is on by default. Turn it off with `"copyLookup": false` in this plugin's entry of `~/.config/omarchy/shell.json`, or toggle it from a keybinding (this also shows a short notification):

  ```lua
  o.bind("SUPER + CTRL + ALT + Q", "Copy lookup on/off (qamus)", [[omarchy-shell shell summon io.github.korex-f.qamus '{"popup":"toggle"}']])
  ```

  `"on"` and `"off"` work in place of `"toggle"`. Use `summon`, not `toggle`, which would close the overlay when it is open. While the setting is off, no clipboard watcher runs.

Privacy rules, because the clipboard can hold passwords:

- One `wl-paste --type text --watch` process prints a marker per change. Nothing is read until a 250 ms debounce passes, and nothing is read when the offered types include `x-kde-passwordManagerHint` (password managers set it).
- The text is read once and cut at 256 bytes. It is ignored unless, after trimming whitespace and punctuation, it is at most 48 characters and 3 words, made of letters of any script, spaces, apostrophes and hyphens. Digits, newlines, URLs, paths, identifiers such as `foo_bar` or `fooBar()`, and anything with symbols are skipped silently.
- Only then does `qamus suggest` run, and the card shows only for a real word (an exact match or an inflection), not for a prefix.
- Commands are argument vectors; the clipboard text is never part of a shell string, never logged and never written to disk.

## History

With an empty query the overlay shows a "Recent" list. Arrow keys and `Enter` work as on suggestions: selecting a word previews it, `Enter` opens the full entry.

A word is recorded when:

- you press `Enter` to open its full entry,
- you leave it selected for about a second (the preview stays up), or copy its translation,

The copy-lookup card is passive: when it merely appears it records nothing, so a word you copied only for the clipboard never lands in Recent. Clicking the card opens the overlay on the word, and the rules above apply from there.

Each entry is `{word, lang, at}`, newest first, one per (word, language), at most 100. A repeat moves to the top.

- Stored in `$XDG_STATE_HOME/qamus/shell-history.json` (default `~/.local/state/qamus/shell-history.json`), written atomically, read when the overlay opens. The file is checked on read: at most 64 KB, 100 entries, words up to 64 characters, language codes of 2 or 3 lowercase letters; anything else is dropped.
- It stays on your machine. Nothing is sent anywhere, and the clipboard text itself is never stored, only a word that qamus found in its dictionary.
- Forget one word with `Ctrl+Delete`, everything with `Ctrl+Shift+Delete`, or from a keybinding or the shell:

  ```bash
  omarchy-shell shell summon io.github.korex-f.qamus '{"history":"clear"}'
  ```

  Deleting the file works too.
- Turn it off with `"history": false` in this plugin's entry of `~/.config/omarchy/shell.json`. Nothing is read or recorded then (an existing file is left alone until you clear it).

## Network and privacy

- The plugin always calls qamus with `suggest` or `--offline`, so it never reaches the network. qamus's online fallback (`qamus <word>` without `--offline`) is never used here.
- The clipboard is only read for copy lookup, under the rules above, and is never logged or saved.
- History is local only (see above) and can be switched off.
- All text from qamus is treated as untrusted: output over 256 KB is ignored, lists and strings are capped, control characters are removed, and everything is shown as plain text.

## Remove

```bash
omarchy plugin remove io.github.korex-f.qamus
```

Then delete the block between `-- qamus: begin` and `-- qamus: end` from `~/.config/hypr/bindings.lua`, and the copy-lookup toggle keybinding if you added it. Run `hyprctl reload`.

Optional cleanup:

- the history: `rm ~/.local/state/qamus/shell-history.json`
- the dictionary data: `qamus data remove en-fr`
- qamus itself: uninstall it with the package manager you installed it with.

## Development

```bash
bin/test
```

runs the logic tests (`tests/tst_logic.qml`, with `qmltestrunner`, offscreen), checks that every UI string exists in both catalogs and that every `Text` is `Text.PlainText`, and runs `omarchy plugin validate`. The parsing, bounding, history and request-guard logic lives in `src/Logic.js`.

To try a local qamus build, link it as `~/.local/bin/qamus` (the shell's `PATH` has `~/.local/bin` before `/usr/bin`) and remove the link afterwards. The `QAMUS_BIN` environment variable of the shell process also overrides the binary.

Strings are in `i18n/` (`en.json`, `fr.json`). Add a file per language code to translate.

## Licence

Dual-licensed: you may use this plugin under either the MIT licence ([LICENSE](LICENSE)) or the Apache licence 2.0 ([LICENSE-APACHE](LICENSE-APACHE)), at your option.

The qamus data pack has its own licences (CC BY-SA 4.0 and CC BY 2.0 FR); see `qamus --about`.
