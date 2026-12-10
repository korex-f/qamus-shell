# qamus for the Omarchy shell

A dictionary overlay for the [Omarchy](https://omarchy.org/) shell, built on [qamus](https://github.com/korex-f/qamus), an offline English and French dictionary for the command line.

![The overlay looking up "maison"](preview.png)

## Features

- Type a word and see suggestions as you type (English and French, tagged `EN` and `FR`).
- A compact preview of the selected word: IPA, translations with gender, the first definitions and synonyms.
- `Enter` opens the full entry in a floating terminal.
- Copy a word in any app and a small card appears under the pointer.
- A "Recent" list of the words you looked up, shown when the query is empty.
- Listen to a word's pronunciation (`Ctrl+L`, or the ♪ button on the preview and the copy-lookup card) when qamus has a recording.
- Save words to a vocabulary file you can import into Anki (`Ctrl+S`, or the star on the copy-lookup card).
- Pick your own keybindings in a prompt (written to `bindings.lua` only when you press Save).
- Misspelled words get a "Did you mean" list.
- An optional bar widget: click for the overlay, right click for the switches and recent words.
- Follows the Omarchy theme and language (English and French).

The plugin has no dictionary logic of its own. It runs `qamus suggest --stdin` and `qamus lookup --stdin --offline --json` (the word is written to qamus's standard input, never put in a command line) and shows the answer as plain text.

## Requirements

| What | Why |
|---|---|
| `qamus` 0.1.6 or newer (it adds `--stdin`), on the shell's `PATH`; an older one shows "qamus 0.1.6 or newer is required" | the dictionary. Install options: [github.com/korex-f/qamus#install](https://github.com/korex-f/qamus#install) (Homebrew, Nix, release binaries, .deb/.rpm, an Arch PKGBUILD, or from source) |
| the en-fr data pack: `qamus data install en-fr` | offline entries |
| `wl-clipboard` 2.3.0 or newer (`wl-copy`, `wl-paste`) | copy a translation, copy lookup, selection key (2.3.0 sets `CLIPBOARD_STATE` for the privacy check) |
| `jq` | the clipboard reader, the OCR script and the key writer |
| `qamus` 0.1.8 or newer and an audio player (`pw-play` is on a stock Omarchy; `paplay`, `mpv` or `ffplay` also work) | optional: playing pronunciations. The play control only appears when qamus's answer lists a recording. Recordings are downloaded from Wikimedia Commons on first play and cached by qamus; each file's licence is on its Commons page |
| `tesseract` with `tesseract-data-eng` (add `tesseract-data-fra` for French text), `slurp`, `grim` | the OCR key (already on a stock Omarchy except possibly the French data: install the `tesseract-data-fra` package with your package manager) |
| Omarchy 4.6 or newer | the shell |

## Install

```bash
omarchy plugin add https://github.com/korex-f/qamus-shell --enable
```

Restart the shell once after installing or updating (`omarchy restart shell`), because a running shell can keep using the old files. Update later with `omarchy plugin update io.github.korex-f.qamus`.

Open it once to try: `omarchy-shell shell toggle io.github.korex-f.qamus`.

## Keybindings

### Setup step (recommended)

The first time you open the overlay, a **Keyboard shortcuts** view asks which keys to use. You can also open it any time with `Ctrl+K` in the overlay, from the bar widget's right-click card ("Keyboard shortcuts…"), or with `omarchy-shell shell summon io.github.korex-f.qamus '{"keys":"setup"}'`.

| Action | Default keys |
|---|---|
| Open the dictionary | `SUPER` + `CTRL` + `Q` |
| Look up text on screen (OCR) | `SUPER` + `ALT` + `Q` |
| Look up highlighted text (primary selection) | `SUPER` + `SHIFT` + `CTRL` + `Q` |
| Copy lookup on or off | `SUPER` + `CTRL` + `ALT` + `Q` |

In the view: `Up`/`Down` move, `Enter` (or a click) on a row then "Press the keys…" captures the next combination (it needs `SUPER`, `CTRL` or `ALT`; `Esc` cancels, `Backspace` unbinds), `R` restores a row's default. Keys that `hyprctl binds -j` shows as used by something else, and two rows with the same keys, are marked and block **Save** until you pick another key. **Not now** closes the view and it is not shown again by itself. **Remove keys** appears when keys are already written. A key that Hyprland already binds is never delivered to the overlay, so to re-pick one of qamus's own current keys use `R` or type a different one first.

What it writes, and when:

- Only when you press **Save** (or **Remove keys**). Nothing is written when you open the view, skip it, or close it.
- Only one marked block of `~/.config/hypr/bindings.lua` (or `$XDG_CONFIG_HOME/hypr/bindings.lua`), between `-- qamus: begin` and `-- qamus: end`; the block is replaced if it exists, else appended. No other line is touched. A symlinked `bindings.lua` is followed and edited in place.
- The lines come from fixed templates in `bin/qamus-keys` (`o.bind("COMBO", "Dictionary ...", command)`); the commands cannot be changed from the view. Each command is an `omarchy-shell shell toggle|summon io.github.korex-f.qamus '<fixed JSON>'` line (`{"selection":"primary"}`, `{"ocr":"start"}`, `{"popup":"toggle"}`); no script path and no text from your screen or clipboard is ever in a key command.
- Before writing, a backup `bindings.lua.qamus-bak.<epoch>` is made next to the file (the newest 3 are kept). The write goes through a temporary file and a rename, then `hyprctl reload` and `hyprctl -j configerrors` run. Any failure to verify counts as a failed save: `hyprctl reload` failing, `configerrors` failing or answering something that is not a JSON list, or a new config error. The original file is then restored from the backup (and compared byte for byte), Hyprland is reloaded again, and the view shows what failed and whether the restore and the second reload worked (a failure to restore is reported loudly, with the backup's path).
- It needs a running Hyprland session (`HYPRLAND_INSTANCE_SIGNATURE` set and `hyprctl` on `PATH`), because that is the only way to check the keys. Outside one (a TTY, ssh, a script run by hand) it refuses with a message and writes nothing. It also refuses when `hyprctl configerrors` cannot be read before the write.
- If `bindings.lua` has older, unmarked qamus lines (the manual method below), the view warns about them and does not delete them. Remove them by hand, or the keys are bound twice.

The writer is a plain script you can run yourself: `bin/qamus-keys status`, `bin/qamus-keys write --json '{"binds":{"open":"SUPER + CTRL + Q","ocr":null}}'`, `bin/qamus-keys remove`. It needs `jq`, needs no elevated privileges, uses no network, and runs nothing but `hyprctl`.

### Manual method

`hypr/qamus.lua` holds the same four `o.bind` lines for people who prefer to manage keys by hand. Add this block at the end of `~/.config/hypr/bindings.lua` (use either this or the setup step, not both, since both use the `-- qamus: begin` markers):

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

Or copy the `o.bind` lines from `hypr/qamus.lua` and change the keys. Check that keys are free with `omarchy menu keybindings --print`. What the keys do:

| Keys | Action |
|---|---|
| `SUPER` + `CTRL` + `Q` | toggle the dictionary |
| `SUPER` + `ALT` + `Q` | OCR lookup: drag a box around text anywhere on screen and a card appears under it (see below) |
| `SUPER` + `SHIFT` + `CTRL` + `Q` | open it with the highlighted text (primary selection) as the query, only when it looks like a word or short phrase (same filter as the copy lookup) and the selection was plain data (not marked sensitive); otherwise it opens empty. The same highlight is used once: later presses open a clean overlay until you highlight something new |
| `SUPER` + `CTRL` + `ALT` + `Q` | copy lookup on or off |

Inside the overlay:

| Key | Action |
|---|---|
| typing | search (debounced, stale answers are dropped) |
| `Down` / `Tab`, `Up` / `Shift+Tab` (also `Ctrl+N` / `Ctrl+P`) | move the selection |
| `Enter` | open the full entry in a floating terminal and close |
| `Ctrl+C` or `Ctrl+Y` | copy the first translation with `wl-copy`, then close |
| `Ctrl+L` | listen: play the selected word's pronunciation (only when the preview shows a ♪ next to the headword; one playback at a time, "No recording" or the first line of qamus's error in the footer otherwise). `Ctrl+P` is already "up" and `Ctrl+Space` is commonly the input-method switch, so `L` ("listen") is used |
| `Ctrl+S` | save the selected word to the vocabulary; again on a saved word (marked with a star) removes it |
| `Ctrl+Delete` | forget the selected recent word (empty query only) |
| `Ctrl+Shift+Delete` | clear the whole history (empty query only) |
| `Ctrl+K` | the Keyboard shortcuts view |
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

Copy a word in any app (double-click it first, then `Ctrl+C` or Omarchy's `SUPER` + `C`; a terminal that copies on select needs nothing more) and a small card appears just below the mouse pointer: headword, IPA, the first translations and, when it adds something, one short definition. It is looked up offline.

- The card does not take keyboard focus, so your app keeps it. It goes away after about 12 seconds (the timer waits while the pointer is on the card), when the pointer moves away from both the word and the card, on the next copy, or on click. Clicking it opens the overlay with the word filled in. The star in its corner saves the word to the vocabulary (and removes it again) without opening anything. When the word has a recording, a ♪ button next to the star plays it (it does not open the overlay; a failure shows a short notification).
- Wayland does not tell the shell where a word is, so the card goes at the pointer.
- It is on by default. Turn it off with `"copyLookup": false` in this plugin's entry of `~/.config/omarchy/shell.json`, or toggle it from a keybinding (this also shows a short notification):

  ```lua
  o.bind("SUPER + CTRL + ALT + Q", "Copy lookup on/off (qamus)", [[omarchy-shell shell summon io.github.korex-f.qamus '{"popup":"toggle"}']])
  ```

  `"on"` and `"off"` work in place of `"toggle"`. Use `summon`, not `toggle`, which would close the overlay when it is open. While the setting is off, no clipboard watcher runs.

Privacy rules, because the clipboard can hold passwords:

- One long-running `wl-paste --type text --watch bin/qamus-clip-read` process. For each clipboard change `wl-paste` starts the script with that offer's content on its standard input and `CLIPBOARD_STATE` set for that same offer, so the privacy check and the read cannot refer to different selections (there is no separate "list the types, then read" step, and no second `wl-paste` call).
- The script prints nothing unless `CLIPBOARD_STATE` is exactly `data`. `sensitive` (wl-clipboard sets it when the offer carries `x-kde-passwordManagerHint`, which password managers use), `nil`, `clear`, an unknown value and an unset variable (an older `wl-paste`, or a different clipboard tool) are all skipped, and in those cases stdin is not even read. It fails closed.
- Otherwise it reads at most 256 bytes, turns tabs and newlines into spaces, drops other control characters and prints one JSON line (`{"clip":"..."}`, built by `jq`). The plugin waits for a 250 ms debounce, then ignores the text unless, after trimming whitespace and punctuation, it is at most 48 characters and 3 words, made of letters of any script, spaces, apostrophes and hyphens. Digits, newlines, URLs, paths, identifiers such as `foo_bar` or `fooBar()`, and anything with symbols are skipped silently.
- Only then does `qamus suggest --stdin` run, and the card shows only for a real word (an exact match or an inflection), not for a prefix.
- The text goes to qamus on its standard input. It is never part of any command line or shell string (not in `qamus`'s arguments, not in the shell's), never logged and never written to disk.
- The primary-selection key works the same way: the key only sends `{"selection":"primary"}`; the plugin runs a one-shot `wl-paste --primary --type text --watch bin/qamus-clip-read --always`, takes its first line (the offer as it is right now) and stops it. Same rules, same filter.

## OCR lookup

For text you cannot copy (an image, a PDF, a video, a stubborn app): press `SUPER` + `ALT` + `Q`, drag a box around the word, and the same small card as the copy lookup appears just under the box (above it when there is no room below). `Esc` cancels the selection.

- The key sends the fixed payload `{"ocr":"start"}`; the plugin runs `bin/qamus-ocr-lookup` itself, which prints one bounded JSON line (`{"text": "...", "region": {x, y, w, h}}`) on stdout. The recognised text is never a command argument. `{"ocr":"overlay"}` (`summon io.github.korex-f.qamus '{"ocr":"overlay"}'` by hand) opens the overlay with the recognised word instead of the card.
- `bin/qamus-ocr-lookup` freezes the screen with `hyprpicker` when it is installed (as `omarchy capture text` does), asks `slurp` for the region, captures it with `grim` and reads it with `tesseract` (`--psm 7`, one line; a region with several lines falls back to `--psm 6`). Languages are `eng+fra` when both `tesseract-data-eng` and `tesseract-data-fra` are installed, else `eng`; set `QAMUS_OCR_LANGS` (for example `fra`) to force others.
- The recognised text goes through the same strict filter as the copy lookup (at most 48 characters and 3 words, letters only), then `qamus suggest --stdin` and an offline lookup. When nothing passes you get a notification "No word recognised"; for text that is not a dictionary word, "Not found: X", with a "Did you mean" suggestion when qamus has one.
- It is an explicit action, so it works whatever the copy lookup setting is. Like the copy card it records nothing in the history unless you act on it (click to open the entry, or the star).
- Small text reads poorly: select a little margin around the word and zoom the page in if recognition fails.

Privacy: the screenshot is written to a private (mode 0600) temporary file under `$XDG_RUNTIME_DIR`, deleted as soon as tesseract has read it (and on any exit path), and never leaves the machine. The recognised text is cut at 512 bytes, stripped of control characters, handed to the plugin only as a JSON string built by `jq` on the script's stdout, and never logged or written to disk.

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

## Vocabulary (Anki)

`Ctrl+S` in the overlay saves the selected word (a suggestion, a recent word or the one being previewed); press it again to remove it. Saved words show a star in the list and the preview, and a short message in the footer ("Saved maison"). The copy-lookup card has a star in its corner that does the same without opening the overlay. The bar card shows "Vocabulary: N words" and an "Open" row (`xdg-open` on the file).

What is saved comes from the `qamus lookup --stdin -l <lang> --offline --json` answer the preview shows (fetched on demand when the word was not previewed yet): the word, the first translation group ("nf — house, home m"), the language and the date. The example pair (`text — translation`) comes from one more offline call, `qamus lookup --stdin -l <lang> --to <other> --offline --json`, made only when you save: the first example of the first sense that has one, else the first of the more-examples list. If that call fails or has none, the word is saved without an example.

The file is `$XDG_DATA_HOME/qamus/vocabulary.tsv` (default `~/.local/share/qamus/vocabulary.tsv`). It is user data, not state, so it lives under the data directory. It is an Anki text file (2.1.55 or newer), plain tab-separated text:

```
#separator:tab
#html:false
#columns:Front	Back	Example	Lang	Added
maison	nf — house, home m	Ma maison est grande. — My house is big.	fr	2026-12-09
```

Import into Anki: `File > Import`, pick `vocabulary.tsv`. The `#separator` and `#columns` header lines set the separator and the column names, so Anki should already have them. Choose the **Basic** note type: map `Front` to Front and `Back` to Back. `Example`, `Lang` and `Added` can be mapped to extra fields of your own note type, or left unmapped (ignored). If your Anki version does not read the `#columns` line, map the columns by position (1 Front, 2 Back, 3 Example, 4 Lang, 5 Added). The format was written from Anki's documented text-file headers; it has not been imported into a real Anki here, so tell us if a version objects. Because it is plain TSV, any spreadsheet or script can read it too.

Rules:

- Fields are cleaned on write: tabs, line breaks and control characters become a space, and fields are capped (word 64, back 300, example 400 characters). A word that starts with `#` is not saved, since Anki would read the line as a comment.
- One note per (word, language); saving a saved word removes it (all its lines).
- Read with limits: a file over 1 MB is not touched at all (saving is refused with a message), and entries past the 5000th are not counted or added to.
- **Your edits are safe.** Lines the plugin does not understand (comments, other headers, malformed lines, entries with extra columns, entries past the cap) are kept exactly as they are when it rewrites the file; only lines of notes it adds or removes change. Line endings are written as `\n`. If the file has no `#separator` header, the plugin adds the header block at the top on its next write.
- If the vocabulary file (or the history file) exists but cannot be read, nothing is written: saving shows "Couldn't read vocabulary file; not saved" and the file is left alone. Only a missing file counts as empty.
- Writes are atomic (a temporary file, then a rename). Edits you make while the overlay is open are picked up the next time it opens or a card appears; a save made in between would be based on the older copy, so close the file in your editor first.

## Network and privacy

- The plugin always calls qamus with `suggest` or `--offline`, so those never reach the network. qamus's online fallback (`qamus lookup` without `--offline`) is never used here.
- Playing a pronunciation (`Ctrl+L` or the ♪ button) runs `qamus lookup --stdin -l <lang> --say`, which contacts `upload.wikimedia.org` the first time a recording is played (it is then cached in `~/.cache/qamus/audio`). It happens only when you press play, never in the background. The process is stopped after 20 seconds.
- Text the plugin reads by itself (clipboard, primary selection, OCR) is only ever passed to qamus on its standard input, never in a command line. The only place a word reaches a command line is when you press `Enter` on a dictionary entry: the headword qamus returned is passed to the floating terminal that shows the full entry.
- The clipboard is only read for copy lookup and the selection key, under the rules above, and is never logged or saved.
- History is local only (see above) and can be switched off.
- The vocabulary file is local only. It is written only when you save a word, never sent anywhere, and never created before your first save beyond its folder.
- All text from qamus is treated as untrusted: output over 256 KB is ignored, lists and strings are capped, control characters are removed, and everything is shown as plain text.

## Remove

```bash
omarchy plugin remove io.github.korex-f.qamus
```

Before that, remove the keys with **Remove keys** in the Keyboard shortcuts view (or `bin/qamus-keys remove`), or delete the block between `-- qamus: begin` and `-- qamus: end` from `~/.config/hypr/bindings.lua` yourself, and any qamus lines you added by hand. Run `hyprctl reload`. The `bindings.lua.qamus-bak.*` backups next to the file are yours to delete.

Optional cleanup:

- the history: `rm ~/.local/state/qamus/shell-history.json`
- your vocabulary (kept on removal on purpose): `~/.local/share/qamus/vocabulary.tsv`
- the dictionary data: `qamus data remove en-fr`
- qamus itself: uninstall it with the package manager you installed it with.

## Development

```bash
bin/test
```

runs the logic tests (`tests/tst_logic.qml`, with `qmltestrunner`, offscreen), the script tests (`tests/test-scripts`: `bin/qamus-clip-read` for every `CLIPBOARD_STATE` value and for oversized or control-character input, `bin/qamus-ocr-lookup` with stub `slurp`, `grim` and `tesseract`), the keybinding writer tests (`tests/test-keys`: `bin/qamus-keys` against scratch copies of `bindings.lua` with a stub `hyprctl` that can fail to reload, fail or garble `configerrors`, or make the restore impossible; your real config is never touched), checks that every UI string exists in both catalogs and that every `Text` is `Text.PlainText`, and runs `omarchy plugin validate`. The parsing, bounding, history and request-guard logic lives in `src/Logic.js`.

To try a local qamus build, link it as `~/.local/bin/qamus` (the shell's `PATH` has `~/.local/bin` before `/usr/bin`) and remove the link afterwards. The `QAMUS_BIN` environment variable of the shell process also overrides the binary.

Strings are in `i18n/` (`en.json`, `fr.json`). Add a file per language code to translate.

## Licence

Dual-licensed: you may use this plugin under either the MIT licence ([LICENSE](LICENSE)) or the Apache licence 2.0 ([LICENSE-APACHE](LICENSE-APACHE)), at your option.

The qamus data pack has its own licences (CC BY-SA 4.0 and CC BY 2.0 FR); see `qamus --about`.
