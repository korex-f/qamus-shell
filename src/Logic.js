.pragma library

// Pure logic of the qamus overlay: payloads, qamus JSON documents, view
// models, request guarding. No QML types here, so it runs under qmltestrunner
// without a shell. Everything that comes from qamus or from the payload is
// untrusted: it is bounded and stripped of control characters here, and the
// QML only ever shows it with Text.PlainText.

var MAX_OUTPUT = 262144   // characters of qamus output we are willing to parse
var MAX_QUERY = 100
var MAX_WORD = 80
var MAX_TEXT = 160
var MAX_SUGGESTIONS = 8
var MAX_TRANSLATION_SENSES = 3
var MAX_TRANSLATIONS = 6
var MAX_DEFINITIONS = 3
var MAX_SYNONYMS = 8
var MAX_MESSAGE = 240

var LANG_RE = /^[a-z]{2,3}(-[A-Za-z0-9]{1,8})?$/
var MATCHES = { exact: true, inflection: true, prefix: true, fuzzy: true }
var POPUP_COMMANDS = { toggle: true, on: true, off: true }
var HISTORY_COMMANDS = { clear: true }
var GENDERS = { "m": true, "f": true, "pl": true, "m/f": true, "n": true, "m pl": true, "f pl": true, "m/f pl": true, "n pl": true }

// Single-line, printable, bounded text.
function clean(value, max) {
  if (value === null || value === undefined) return ""
  var s = String(value).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim()
  var limit = max || MAX_TEXT
  if (s.length > limit) s = s.slice(0, limit - 1) + "…"
  return s
}

function parsePayload(raw) {
  var out = { query: "", popup: "", history: "", keys: "", ocr: "", selection: "" }
  if (typeof raw !== "string" || raw.length === 0 || raw.length > 4096) return out
  try {
    var data = JSON.parse(raw)
    if (data && typeof data === "object") {
      // {"query": text} comes from the bar widget and the plugin itself.
      if (typeof data.query === "string") out.query = clean(data.query, MAX_QUERY)
      // {"selection": "primary"} comes from the selection key. The key never carries
      // the text: the plugin reads the primary selection itself (see parseClipLine).
      else if (data.selection === "primary") out.selection = "primary"
      // {"ocr": "start"|"overlay"} comes from the OCR key. The plugin runs
      // bin/qamus-ocr-lookup itself and gets the text from its stdout
      // (parseOcrLine); "overlay" opens the overlay with the word instead of a card.
      if (data.ocr === "start" || data.ocr === "overlay") out.ocr = data.ocr
      // {"popup": "toggle"|"on"|"off"} switches the copy lookup; it never opens the overlay.
      if (typeof data.popup === "string" && POPUP_COMMANDS.hasOwnProperty(data.popup)) out.popup = data.popup
      // {"history": "clear"} forgets every recent word; it never opens the overlay.
      if (typeof data.history === "string" && HISTORY_COMMANDS.hasOwnProperty(data.history)) out.history = data.history
      // {"keys": "setup"} opens the overlay on the Keys view.
      if (data.keys === "setup") out.keys = "setup"
    }
  } catch (e) {}
  return out
}

// qamus 0.1.6 added `suggest --stdin` and `lookup --stdin`: the text being
// looked up is written to the process's stdin and never put in argv.
var MIN_QAMUS = [0, 1, 6]
var MAX_VERSION_TEXT = 200

// `qamus --version` ("qamus 0.1.6", maybe with a suffix) -> [major, minor, patch] or null.
function parseVersion(text) {
  if (typeof text !== "string" || text.length === 0 || text.length > MAX_VERSION_TEXT) return null
  var m = /^qamus ([0-9]{1,4})\.([0-9]{1,4})\.([0-9]{1,4})(?:[-+][0-9A-Za-z.+-]*)?\s*$/.exec(text)
  return m ? [parseInt(m[1], 10), parseInt(m[2], 10), parseInt(m[3], 10)] : null
}

// -1, 0 or 1.
function compareVersions(a, b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1
  }
  return 0
}

// Result of the one-time binary check: "ok", "old" (found, but older than
// MIN_QAMUS or not a qamus we can read the version of) or "missing" (did not run).
function binaryState(output, exitCode) {
  if (exitCode !== 0) return "missing"
  var v = parseVersion(String(output).replace(/\s+$/, ""))
  return v && compareVersions(v, MIN_QAMUS) >= 0 ? "ok" : "old"
}

// One line of bin/qamus-clip-read: {"clip": "text"} -> the text ("" when the
// line is not exactly that, too long, or empty). The text still goes through
// copyCandidate before anything is looked up.
var CLIP_LINE_MAX = 2048
function parseClipLine(line) {
  if (typeof line !== "string" || line.length === 0 || line.length > CLIP_LINE_MAX) return ""
  try {
    var data = JSON.parse(line)
    if (data && typeof data === "object" && !Array.isArray(data) && typeof data.clip === "string"
        && Object.keys(data).length === 1)
      return data.clip.length <= 4 * COPY_MAX_CHARS ? data.clip : ""
  } catch (e) {}
  return ""
}

// The whole stdout of bin/qamus-ocr-lookup: {"text", "region"} -> {text, region}
// with the text cleaned and a sane region, or null (cancelled, or not that shape).
function parseOcrLine(output) {
  if (typeof output !== "string" || output.length === 0 || output.length > CLIP_LINE_MAX) return null
  try {
    var data = JSON.parse(output)
    if (!data || typeof data !== "object" || typeof data.text !== "string") return null
    var region = parseRegion(data.region)
    return region ? { text: ocrText(data.text), region: region } : null
  } catch (e) {
    return null
  }
}

var OCR_MAX_CHARS = 512
var REGION_LIMIT = 100000

// Recognised text: control characters and newlines become spaces, runs of
// whitespace collapse, bounded. The result still goes through copyCandidate.
function ocrText(raw) {
  if (typeof raw !== "string") return ""
  var s = raw.slice(0, OCR_MAX_CHARS).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim()
  return s
}

// The word to look up for OCR text, or "" ("No word recognised"): the same
// strict filter as the copy lookup.
function ocrCandidate(raw) {
  return copyCandidate(ocrText(raw))
}

// {x, y, w, h} in logical global pixels, all finite numbers within sane bounds
// and a positive size; null otherwise.
function parseRegion(r) {
  if (!r || typeof r !== "object") return null
  var out = { x: r.x, y: r.y, w: r.w, h: r.h }
  for (var k in out) {
    if (typeof out[k] !== "number" || !isFinite(out[k]) || Math.abs(out[k]) > REGION_LIMIT) return null
  }
  if (out.w <= 0 || out.h <= 0) return null
  return out
}

function normalizeQuery(value) {
  return clean(value, MAX_QUERY)
}

// A query starting with "-" would be read as an option by qamus.
function canLookup(query) {
  return query.length > 0 && query.charAt(0) !== "-"
}

function targetLang(lang) {
  return lang === "fr" ? "en" : "fr"
}

function parseJson(text) {
  if (typeof text !== "string" || text.length === 0) return null
  if (text.length > MAX_OUTPUT) return null
  try {
    var data = JSON.parse(text)
    return data && typeof data === "object" && !Array.isArray(data) ? data : null
  } catch (e) {
    return null
  }
}

function errorOf(doc) {
  if (doc && doc.error && typeof doc.error === "object") {
    return { kind: clean(doc.error.kind, 24) || "other", message: clean(doc.error.message, MAX_MESSAGE) }
  }
  return null
}

function unreadable() {
  return { kind: "unreadable", message: "" }
}

// qamus suggest <prefix> --json
// state: "ok" | "empty" | "error"
function parseSuggestions(text, exitCode) {
  var doc = parseJson(text)
  if (!doc) return { state: "error", suggestions: [], error: unreadable() }
  var err = errorOf(doc)
  if (err) return { state: "error", suggestions: [], error: err }
  if (exitCode !== 0 || !Array.isArray(doc.suggestions)) return { state: "error", suggestions: [], error: unreadable() }
  var out = []
  var seen = {}
  for (var i = 0; i < doc.suggestions.length && out.length < MAX_SUGGESTIONS; i++) {
    var s = doc.suggestions[i]
    if (!s || typeof s.word !== "string" || typeof s.lang !== "string") continue
    var word = clean(s.word, MAX_WORD)
    if (!canLookup(word) || !LANG_RE.test(s.lang)) continue
    var key = s.lang + "\u0000" + word
    if (seen[key]) continue
    seen[key] = true
    out.push({ word: word, lang: s.lang, matched: MATCHES[s.matched] ? s.matched : "prefix" })
  }
  return { state: out.length ? "ok" : "empty", suggestions: out, error: null }
}

function strings(list, max, maxLen) {
  var out = []
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && out.length < max; i++) {
    if (typeof list[i] !== "string") continue
    var s = clean(list[i], maxLen || MAX_WORD)
    if (s) out.push(s)
  }
  return out
}

// Pronunciation audio (qamus 0.1.8): a definition card or entry may carry
// audio: [{file, accents[], ogg_url, mp3_url, credit_url}]. Only the presence
// of a usable recording matters here; qamus --say picks and fetches it, so no
// URL from the data is ever used by the plugin.
function hasAudio(item) {
  if (!item || !Array.isArray(item.audio)) return false
  for (var i = 0; i < item.audio.length; i++) {
    var a = item.audio[i]
    if (a && typeof a === "object" && typeof a.file === "string" && a.file.trim() !== "") return true
  }
  return false
}

// True when the definition card of `lang` (any card when `lang` is empty)
// has a recording.
function audioCard(cards, lang) {
  if (!Array.isArray(cards)) return false
  for (var i = 0; i < cards.length; i++) {
    var c = cards[i]
    if (!c || c.kind !== "definition" || !hasAudio(c)) continue
    if (!lang || !c.lang || c.lang === lang) return true
  }
  return false
}

var MAX_AUDIO_ERROR = 120
var PLAY_TIMEOUT_MS = 20000

// First non-empty line of qamus's stderr: no control characters, bounded.
function audioError(text) {
  if (typeof text !== "string") return ""
  var lines = text.slice(0, 4096).split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    var line = clean(lines[i], MAX_AUDIO_ERROR)
    if (line) return line
  }
  return ""
}

// qamus lookup --stdin -l <lang> --say: 0 played, 1 no recording / not found,
// 2 (or anything else, including a killed process) an error.
// state: "ok" | "none" | "error"
function playResult(code, stderrText) {
  if (code === 0) return { state: "ok", message: "" }
  if (code === 1) return { state: "none", message: "" }
  return { state: "error", message: audioError(stderrText) }
}

// What to play for the selected suggestion: {word, lang}, or null when the
// preview shows no recording (or the item is not a valid word/language).
function playTarget(view, item) {
  if (!view || view.audio !== true || !item) return null
  if (typeof item.word !== "string" || !canLookup(item.word) || item.word.length > MAX_QUERY) return null
  if (typeof item.lang !== "string" || !LANG_RE.test(item.lang)) return null
  return { word: item.word, lang: item.lang }
}

function playCommand(bin, lang) {
  return [bin, "lookup", "--stdin", "-l", lang, "--say"]
}

function firstCard(cards, kind) {
  for (var i = 0; i < cards.length; i++)
    if (cards[i] && cards[i].kind === kind) return cards[i]
  return null
}

function pronunciation(list) {
  if (!Array.isArray(list)) return ""
  var parts = []
  for (var i = 0; i < list.length && parts.length < 2; i++) {
    var p = list[i]
    if (!p || typeof p.ipa !== "string") continue
    var ipa = clean(p.ipa, 48)
    if (!ipa) continue
    var accents = strings(p.accents, 3, 8)
    parts.push(accents.length ? accents.join("/") + " " + ipa : ipa)
  }
  return parts.join("   ")
}

// qamus <word> -l <lang> --offline --json  (the Overview document)
// state: "ok" | "notfound" | "error"
function parsePreview(text, exitCode) {
  var doc = parseJson(text)
  if (!doc) return { state: "error", view: null, error: unreadable() }
  var err = errorOf(doc)
  if (err) return { state: "error", view: null, error: err }
  if (doc.found === false) return { state: "notfound", view: null, error: null }
  if (exitCode !== 0 || !Array.isArray(doc.cards)) return { state: "error", view: null, error: unreadable() }
  return { state: "ok", view: buildView(doc), error: null }
}

// True when `gloss` equals (trimmed, case-insensitive) a shown translation
// word of the same part of speech (an empty pos matches any).
function repeatsTranslation(translations, pos, gloss) {
  var g = gloss.trim().toLowerCase()
  for (var i = 0; i < translations.length; i++) {
    var t = translations[i]
    if (pos && t.pos && t.pos !== pos) continue
    for (var k = 0; k < t.items.length; k++)
      if (t.items[k].word.trim().toLowerCase() === g) return true
  }
  return false
}

function exampleLine(list) {
  if (!Array.isArray(list)) return ""
  for (var i = 0; i < list.length; i++) {
    var e = list[i]
    if (!e || typeof e.text !== "string" || typeof e.translation !== "string") continue
    var text = clean(e.text, 190)
    var tr = clean(e.translation, 190)
    if (text && tr) return text + " \u2014 " + tr
  }
  return ""
}

function buildView(doc) {
  var cards = doc.cards
  var view = { headword: "", lang: "", ipa: "", targetLang: "", translations: [], example: "", definitions: [], synonyms: [], notice: clean(doc.notice, MAX_MESSAGE), audio: false }

  var def = firstCard(cards, "definition")
  if (def) {
    view.headword = clean(def.headword, MAX_WORD)
    view.lang = LANG_RE.test(def.lang) ? def.lang : ""
    view.ipa = pronunciation(def.pronunciations)
  }

  view.audio = audioCard(cards, view.lang)

  var tr = firstCard(cards, "translation")
  if (tr) {
    view.targetLang = LANG_RE.test(tr.target_lang) ? tr.target_lang : ""
    if (!view.lang && LANG_RE.test(tr.source_lang)) view.lang = tr.source_lang
    var groups = Array.isArray(tr.senses) ? tr.senses : []
    for (var g = 0; g < groups.length && view.translations.length < MAX_TRANSLATION_SENSES; g++) {
      var grp = groups[g]
      if (!grp || !Array.isArray(grp.translations)) continue
      var items = []
      for (var k = 0; k < grp.translations.length && items.length < MAX_TRANSLATIONS; k++) {
        var t = grp.translations[k]
        if (!t || typeof t.word !== "string") continue
        var word = clean(t.word, MAX_WORD)
        if (!word) continue
        var gender = typeof t.gender === "string" && GENDERS[t.gender] ? t.gender : ""
        items.push({ word: word, gender: gender })
      }
      // Optional (additive) examples on a group: [{text, translation}].
      if (!view.example && Array.isArray(grp.examples)) view.example = exampleLine(grp.examples)
      if (items.length)
        view.translations.push({ pos: clean(grp.pos_label, 32), indicator: clean(grp.indicator, 60), items: items })
    }
  }

  // Definitions come last: a French sense whose gloss is the translation
  // already shown for the same part of speech would only repeat it.
  if (def) {
    var senses = Array.isArray(def.senses) ? def.senses : []
    for (var i = 0; i < senses.length && view.definitions.length < MAX_DEFINITIONS; i++) {
      var d = senses[i]
      if (!d || typeof d.gloss !== "string") continue
      var gloss = clean(d.gloss, MAX_TEXT)
      var pos = clean(d.pos_label, 32)
      if (gloss && !repeatsTranslation(view.translations, pos, gloss)) view.definitions.push({ pos: pos, gloss: gloss })
    }
  }

  var syn = firstCard(cards, "synonyms")
  if (syn) view.synonyms = strings(syn.words, MAX_SYNONYMS, MAX_WORD)

  if (!view.headword && doc.query) view.headword = clean(doc.query, MAX_WORD)
  return view
}

function firstTranslation(view) {
  if (!view || !view.translations.length) return ""
  return view.translations[0].items[0].word
}

// The command line run inside the floating terminal. The presentation wrapper
// pastes its arguments into a bash -c string, so every dynamic piece is
// quoted; the word is a validated suggestion (no leading "-").
function shellQuote(value) {
  return "'" + String(value === null || value === undefined ? "" : value).replace(/'/g, "'\\''") + "'"
}

function terminalCommand(bin, word, lang) {
  if (!canLookup(word) || !LANG_RE.test(lang)) return ""
  return shellQuote(bin) + " " + shellQuote(word) + " -l " + shellQuote(lang) + " --to " + shellQuote(targetLang(lang))
}

// Request guard: an id per request, only the latest one counts.
function createTracker() {
  var latest = 0
  return {
    begin: function() { latest += 1; return latest },
    cancel: function() { latest += 1 },
    isCurrent: function(id) { return id === latest }
  }
}

// Selection index after moving by delta in a list of count (wraps).
function moveIndex(current, delta, count) {
  if (count <= 0) return 0
  return ((current + delta) % count + count) % count
}

// ---------------------------------------------------------------------------
// Copy lookup: a small popup under the pointer after a word is copied.
// The clipboard can hold anything (passwords included), so the text is
// filtered here before it goes anywhere, and nothing in this file logs it.

var COPY_MAX_CHARS = 48
var COPY_MAX_WORDS = 3
var COPY_DEBOUNCE_MS = 250
var COPY_REPEAT_MS = 2000
var POPUP_SHOW_MS = 12000
var POPUP_CARD_MARGIN = 40
var POPUP_WIDTH = 360
var POPUP_GAP = 14
var POPUP_EDGE = 8
var POPUP_FAR_PX = 150
var POPUP_DEFINITION_MAX = 90

// Qt's JS engine has no \p{L}, so characters are classified by code point.
// A letter is a cased character (Latin, Greek, Cyrillic, ...) or a code point
// in a letter-bearing block of an uncased script; a mark is a combining mark.
// Everything else (ASCII symbols, digits, emoji, punctuation blocks, private
// use, surrogates, fullwidth forms) is neither.
// Punctuation that may wrap a copied word: quotes, brackets, sentence marks.
var TRIM_CHARS = " '‘’“”«»\"()[].,;:!?…–—*-"

function isDigitCode(c) {
  return (c >= 0x30 && c <= 0x39) || (c >= 0x660 && c <= 0x669) || (c >= 0x6f0 && c <= 0x6f9)
    || (c >= 0x966 && c <= 0x96f) || (c >= 0xff10 && c <= 0xff19)
}

function isMarkCode(c) {
  return (c >= 0x300 && c <= 0x36f) || (c >= 0x483 && c <= 0x489) || (c >= 0x591 && c <= 0x5bd)
    || (c >= 0x610 && c <= 0x61a) || (c >= 0x64b && c <= 0x65f) || (c >= 0x900 && c <= 0x903)
    || (c >= 0x93a && c <= 0x94f) || (c >= 0x1ab0 && c <= 0x1aff) || (c >= 0x1dc0 && c <= 0x1dff)
    || (c >= 0x20d0 && c <= 0x20ff)
}

function isLetterChar(ch) {
  var c = ch.charCodeAt(0)
  if (c < 0x80) return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
  if (c < 0xc0) return false              // Latin-1 punctuation, symbols, ª º µ
  if (c === 0xd7 || c === 0xf7) return false
  if (isMarkCode(c) || isDigitCode(c)) return false
  if (ch.toLowerCase() !== ch.toUpperCase() || c === 0xdf) return true
  return (c >= 0x5d0 && c <= 0x5ea) || (c >= 0x620 && c <= 0x64a) || (c >= 0x671 && c <= 0x6d3)
    || (c >= 0x904 && c <= 0x939) || (c >= 0xe01 && c <= 0xe30) || (c >= 0x3041 && c <= 0x30ff)
    || (c >= 0x3400 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7a3)
}

function isLowerChar(ch) {
  return isLetterChar(ch) && ch === ch.toLowerCase() && ch !== ch.toUpperCase()
}

function isUpperChar(ch) {
  return isLetterChar(ch) && ch === ch.toUpperCase() && ch !== ch.toLowerCase()
}

// The word to look up for copied text, or "" when it must be ignored.
// Rejected: more than 48 characters, a newline or tab or control character, a
// leading "-", digits or any symbol (URLs, paths, identifiers, code, passwords
// with punctuation), more than 3 words, camelCase. Surrounding whitespace and
// punctuation are trimmed first.
// The selection key prefills the search only with a highlight qamus has not
// used yet: the same text on a later press opens a clean overlay.
function freshSelection(candidate, lastUsed) {
  if (typeof candidate !== "string" || candidate === "") return ""
  return candidate === lastUsed ? "" : candidate
}

function copyCandidate(raw) {
  if (typeof raw !== "string" || raw.length === 0 || raw.length > 4 * COPY_MAX_CHARS) return ""
  var s = raw.replace(/^\s+|\s+$/g, "")
  if (s.length === 0 || s.charAt(0) === "-" || s.indexOf("()") >= 0) return ""
  var chars = s.split("")
  var start = 0
  var end = chars.length
  while (start < end && TRIM_CHARS.indexOf(chars[start]) >= 0) start++
  while (end > start && TRIM_CHARS.indexOf(chars[end - 1]) >= 0) end--
  chars = chars.slice(start, end)
  if (chars.length === 0 || chars.length > COPY_MAX_CHARS) return ""

  var words = 1
  var wordHasLetter = false
  var prev = ""
  for (var i = 0; i < chars.length; i++) {
    var ch = chars[i]
    var c = ch.charCodeAt(0)
    if (ch === " ") {
      if (!wordHasLetter) return ""      // "  ", "- -", leading or doubled space
      words++
      wordHasLetter = false
    } else if (isLetterChar(ch)) {
      if (isLowerChar(prev) && isUpperChar(ch)) return ""   // fooBar
      wordHasLetter = true
    } else if (!(isMarkCode(c) || ch === "'" || c === 0x2019 || ch === "-")) {
      return ""
    }
    prev = ch
  }
  if (!wordHasLetter || words > COPY_MAX_WORDS) return ""
  var out = chars.join("")
  return canLookup(out) ? out : ""
}

// The same text again within the window is a repeat (a double Ctrl+C), not news.
function isRepeatCopy(lastText, lastAt, text, now, windowMs) {
  if (!lastText || lastText !== text) return false
  return now - lastAt < (windowMs === undefined ? COPY_REPEAT_MS : windowMs)
}

// Only a real dictionary word counts, never a prefix of one: the top
// suggestion of `qamus suggest <text> --limit 1 --json`, or null.
function copyTarget(parsed) {
  if (!parsed || parsed.state !== "ok" || !parsed.suggestions.length) return null
  var top = parsed.suggestions[0]
  return top.matched === "exact" || top.matched === "inflection" ? top : null
}

// The copy-lookup switch lives in this plugin's shell.json entry; absent means on.
function copyLookupEnabled(entry) {
  return !(entry && typeof entry === "object" && entry.copyLookup === false)
}

// This plugin's settings out of shell.json (text). The shell writes them
// (updateEntryInline) to the bar layout entry when the widget is on the bar,
// else to the top-level plugins[] entry, so read both: plugins[] first, the
// layout entry's keys on top. Returns {} when there is none or the text is bad.
function pluginEntry(text, id) {
  var out = {}
  if (typeof text !== "string" || text.length === 0 || text.length > 4194304) return out
  var doc = null
  try { doc = JSON.parse(text) } catch (e) { return out }
  if (!doc || typeof doc !== "object") return out
  var i, key
  var list = Array.isArray(doc.plugins) ? doc.plugins : []
  for (i = 0; i < list.length; i++) {
    if (list[i] && typeof list[i] === "object" && String(list[i].id || "") === id)
      for (key in list[i]) out[key] = list[i][key]
  }
  var layout = doc.bar && typeof doc.bar === "object" && doc.bar.layout && typeof doc.bar.layout === "object" ? doc.bar.layout : {}
  for (var section in layout) {
    var arr = Array.isArray(layout[section]) ? layout[section] : []
    for (i = 0; i < arr.length; i++) {
      if (arr[i] && typeof arr[i] === "object" && String(arr[i].id || "") === id)
        for (key in arr[i]) out[key] = arr[i][key]
    }
  }
  return out
}

// The entry to store after changing one setting (never carries the id).
function withSetting(entry, key, value) {
  var out = {}
  if (entry && typeof entry === "object") for (var k in entry) if (k !== "id") out[k] = entry[k]
  out[key] = value
  return out
}

// New state for a {"popup": ...} command.
function nextCopyLookup(current, command) {
  if (command === "on") return true
  if (command === "off") return false
  return !current
}

// The card: headword + IPA, the first translation group, and one short
// definition line when it says something the translations do not. `view` is
// a buildView() result.
function popupModel(view) {
  if (!view || !view.headword || !view.translations.length) return null
  var group = view.translations[0]
  var definition = ""
  for (var i = 0; i < view.definitions.length; i++) {
    var gloss = view.definitions[i].gloss
    if (gloss.toLowerCase() === view.headword.toLowerCase()) continue
    if (repeatsTranslation([group], "", gloss)) continue
    definition = clean(gloss, POPUP_DEFINITION_MAX)
    break
  }
  return {
    headword: view.headword,
    lang: view.lang,
    ipa: view.ipa,
    pos: group.pos,
    indicator: group.indicator,
    items: group.items,
    definition: definition,
    audio: view.audio === true
  }
}

// `hyprctl cursorpos -j` -> {x, y} (logical global coordinates) or null.
function parseCursor(text) {
  var doc = parseJson(text)
  if (!doc || typeof doc.x !== "number" || typeof doc.y !== "number") return null
  if (!isFinite(doc.x) || !isFinite(doc.y)) return null
  return { x: doc.x, y: doc.y }
}

// `hyprctl monitors -j` -> monitors with their logical rectangle.
function parseMonitors(text) {
  var out = []
  if (typeof text !== "string" || text.length === 0 || text.length > MAX_OUTPUT) return out
  var list
  try { list = JSON.parse(text) } catch (e) { return out }
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && out.length < 16; i++) {
    var m = list[i]
    if (!m || typeof m.name !== "string" || typeof m.x !== "number" || typeof m.y !== "number") continue
    var scale = typeof m.scale === "number" && m.scale > 0 ? m.scale : 1
    var w = Number(m.width), h = Number(m.height)
    if (!(w > 0) || !(h > 0)) continue
    // Rotated by 90 or 270 degrees: the logical width is the physical height.
    if (m.transform === 1 || m.transform === 3 || m.transform === 5 || m.transform === 7) { var t = w; w = h; h = t }
    out.push({ name: clean(m.name, 40), x: m.x, y: m.y, width: w / scale, height: h / scale })
  }
  return out
}

// The monitor whose logical rectangle holds the pointer (else the nearest).
function monitorAt(monitors, pointer) {
  var best = null
  var bestDistance = Infinity
  for (var i = 0; i < monitors.length; i++) {
    var m = monitors[i]
    var dx = pointer.x < m.x ? m.x - pointer.x : (pointer.x > m.x + m.width ? pointer.x - m.x - m.width : 0)
    var dy = pointer.y < m.y ? m.y - pointer.y : (pointer.y > m.y + m.height ? pointer.y - m.y - m.height : 0)
    var d = dx * dx + dy * dy
    if (d < bestDistance) { best = m; bestDistance = d }
  }
  return best
}

// Top-left of the popup in monitor-local logical pixels: a few pixels below
// the pointer and centred on it, kept fully on the monitor, flipped above the
// pointer when it does not fit below.
function placePopup(pointer, monitor, size) {
  var gap = POPUP_GAP
  var edge = POPUP_EDGE
  var px = pointer.x - monitor.x
  var py = pointer.y - monitor.y
  var w = Math.min(size.width, Math.max(0, monitor.width - 2 * edge))
  var h = Math.min(size.height, Math.max(0, monitor.height - 2 * edge))
  var x = Math.round(px - w / 2)
  x = Math.max(edge, Math.min(x, monitor.width - w - edge))
  var above = py + gap + h + edge > monitor.height
  var y = above ? py - gap - h : py + gap
  y = Math.round(Math.max(edge, Math.min(y, monitor.height - h - edge)))
  return { x: x, y: y, width: w, height: h, above: above }
}

// Like placePopup, for a selected rectangle {x, y, w, h} in global logical
// pixels: centred on the rectangle, top just below its bottom edge, flipped
// above its top edge when it does not fit below, kept on the monitor.
function placeBelowRect(rect, monitor, size) {
  var gap = POPUP_GAP / 2
  var edge = POPUP_EDGE
  var w = Math.min(size.width, Math.max(0, monitor.width - 2 * edge))
  var h = Math.min(size.height, Math.max(0, monitor.height - 2 * edge))
  var cx = rect.x + rect.w / 2 - monitor.x
  var top = rect.y - monitor.y
  var bottom = top + rect.h
  var x = Math.round(cx - w / 2)
  x = Math.max(edge, Math.min(x, monitor.width - w - edge))
  var above = bottom + gap + h + edge > monitor.height
  var y = above ? top - gap - h : bottom + gap
  y = Math.round(Math.max(edge, Math.min(y, monitor.height - h - edge)))
  return { x: x, y: y, width: w, height: h, above: above }
}

// The pointer moved far enough from where the popup appeared to dismiss it.
function pointerFar(origin, now, maxDistance) {
  var dx = now.x - origin.x
  var dy = now.y - origin.y
  return Math.sqrt(dx * dx + dy * dy) > (maxDistance === undefined ? POPUP_FAR_PX : maxDistance)
}

// Whether the copy card should close because the pointer left: it is far from
// where the word was copied AND not over the card (or within POPUP_CARD_MARGIN
// of it), so reaching for the card's buttons never closes it. `place` is the
// card's placement relative to `monitor` ({x, y, width, height}); `now` and
// `origin` are global.
function pointerLeft(origin, now, place, monitor) {
  if (!pointerFar(origin, now)) return false
  if (!place || !monitor) return true
  var x = now.x - monitor.x
  var y = now.y - monitor.y
  var m = POPUP_CARD_MARGIN
  var over = x >= place.x - m && x <= place.x + place.width + m &&
             y >= place.y - m && y <= place.y + place.height + m
  return !over
}

// ---------------------------------------------------------------------------
// History: the words looked up before, most recent first, shown when the
// query is empty. Stored locally only ($XDG_STATE_HOME/qamus/shell-history.json),
// never sent anywhere. The file is untrusted on read: size, entry count, word
// length and language code are all checked, and bad entries are dropped.

var HISTORY_MAX = 100
var HISTORY_MAX_BYTES = 65536
var HISTORY_MAX_WORD = 64
var HISTORY_LANG_RE = /^[a-z]{2,3}$/
var HISTORY_DWELL_MS = 1000

// The switch lives in this plugin's shell.json entry; absent means on.
function historyEnabled(entry) {
  return !(entry && typeof entry === "object" && entry.history === false)
}

// $XDG_STATE_HOME must be absolute (XDG spec); otherwise ~/.local/state.
function historyDir(stateHome, home) {
  var base = ""
  if (typeof stateHome === "string" && stateHome.charAt(0) === "/") base = stateHome.replace(/\/+$/, "")
  else if (typeof home === "string" && home.charAt(0) === "/") base = home.replace(/\/+$/, "") + "/.local/state"
  return base ? base + "/qamus" : ""
}

function historyEntry(word, lang, at) {
  if (typeof word !== "string" || typeof lang !== "string") return null
  var w = clean(word, HISTORY_MAX_WORD + 1)
  if (!canLookup(w) || w.length > HISTORY_MAX_WORD || w !== word.trim()) return null
  if (!HISTORY_LANG_RE.test(lang)) return null
  var t = typeof at === "number" && isFinite(at) && at >= 0 ? Math.floor(at) : 0
  return { word: w, lang: lang, at: t }
}

function historyKey(entry) {
  return entry.lang + "\u0000" + entry.word
}

// File text -> list (valid, deduplicated by (word, lang), at most 100).
function parseHistory(text) {
  if (typeof text !== "string" || text.length === 0 || text.length > HISTORY_MAX_BYTES) return []
  var doc
  try { doc = JSON.parse(text) } catch (e) { return [] }
  var list = doc && typeof doc === "object" && !Array.isArray(doc) ? doc.entries : null
  if (!Array.isArray(list)) return []
  var out = []
  var seen = {}
  for (var i = 0; i < list.length && out.length < HISTORY_MAX; i++) {
    var item = list[i]
    if (!item || typeof item !== "object") continue
    var entry = historyEntry(item.word, item.lang, item.at)
    if (!entry) continue
    var key = historyKey(entry)
    if (seen[key]) continue
    seen[key] = true
    out.push(entry)
  }
  return out
}

// A new list with (word, lang) at the top (a repeat moves up), capped at 100.
// An invalid word or language returns the list unchanged.
function recordHistory(list, word, lang, now) {
  var entry = historyEntry(word, lang, now)
  if (!entry) return list
  var out = [entry]
  var key = historyKey(entry)
  for (var i = 0; i < list.length && out.length < HISTORY_MAX; i++)
    if (historyKey(list[i]) !== key) out.push(list[i])
  return out
}

function removeHistory(list, word, lang) {
  var out = []
  for (var i = 0; i < list.length; i++)
    if (!(list[i].word === word && list[i].lang === lang)) out.push(list[i])
  return out
}

// List -> file text (always under the read limit, oldest entries go first).
function serializeHistory(list) {
  var entries = []
  for (var i = 0; i < list.length && entries.length < HISTORY_MAX; i++) {
    var e = historyEntry(list[i].word, list[i].lang, list[i].at)
    if (e) entries.push(e)
  }
  var text = JSON.stringify({ version: 1, entries: entries })
  while (text.length > HISTORY_MAX_BYTES && entries.length > 0) {
    entries.pop()
    text = JSON.stringify({ version: 1, entries: entries })
  }
  return text
}

// History as the list the overlay shows for an empty query.
function historySuggestions(list) {
  var out = []
  for (var i = 0; i < list.length; i++)
    out.push({ word: list[i].word, lang: list[i].lang, matched: "history" })
  return out
}

// One queued history change: {op: "record"|"remove"|"clear", word, lang, at}.
function applyHistoryOp(list, op) {
  if (!op || typeof op !== "object") return list
  if (op.op === "record") return recordHistory(list, op.word, op.lang, op.at)
  if (op.op === "remove") return removeHistory(list, op.word, op.lang)
  if (op.op === "clear") return []
  return list
}

// ------------------------------------------------------------ bar widget

var RECENT_SHOWN = 5

// The newest words of a parsed history (it is already newest first).
function recentWords(list, count) {
  var n = typeof count === "number" && count > 0 ? Math.floor(count) : RECENT_SHOWN
  var out = []
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && out.length < n; i++) {
    var e = historyEntry(list[i] && list[i].word, list[i] && list[i].lang, list[i] && list[i].at)
    if (e) out.push(e)
  }
  return out
}

// Payload that opens the overlay on a word, or "{}" for an unusable word.
function openPayload(word) {
  var w = clean(word, MAX_QUERY)
  return canLookup(w) ? JSON.stringify({ query: w }) : "{}"
}

// ------------------------------------------------------- fuzzy suggestions

// qamus 0.1.5 returns matched "fuzzy" items when nothing else matches. The
// overlay shows a "Did you mean" header above the first one of a run.
function fuzzyHeaderAt(list, index) {
  if (!Array.isArray(list) || index < 0 || index >= list.length) return false
  if (!list[index] || list[index].matched !== "fuzzy") return false
  return index === 0 || !list[index - 1] || list[index - 1].matched !== "fuzzy"
}

// ------------------------------------------------------------ vocabulary
//
// Saved words, an Anki text file: $XDG_DATA_HOME/qamus/vocabulary.tsv (user
// data, not state). Header lines, then one tab-separated note per line:
// Front (word), Back (translation line), Example, Lang, Added (YYYY-MM-DD).
// The file is untrusted on read and the user may edit it by hand, so a parsed
// document keeps every line it does not understand (comments, other headers,
// malformed lines, entries past the cap, extra columns) exactly as it was and
// writes them back untouched; only lines of entries we add or remove change.

var VOCAB_MAX_BYTES = 1048576
var VOCAB_MAX_ENTRIES = 5000
var VOCAB_MAX_WORD = 64
var VOCAB_MAX_BACK = 300
var VOCAB_MAX_EXAMPLE = 400
var VOCAB_HEADER = ["#separator:tab", "#html:false", "#columns:Front\tBack\tExample\tLang\tAdded"]
var VOCAB_DATE_RE = /^\d{4}-\d{2}-\d{2}$/

// $XDG_DATA_HOME must be absolute (XDG spec); otherwise ~/.local/share.
function vocabularyDir(dataHome, home) {
  var base = ""
  if (typeof dataHome === "string" && dataHome.charAt(0) === "/") base = dataHome.replace(/\/+$/, "")
  else if (typeof home === "string" && home.charAt(0) === "/") base = home.replace(/\/+$/, "") + "/.local/share"
  return base ? base + "/qamus" : ""
}

function vocabKey(word, lang) {
  return lang + "\u0000" + word
}

function isoDate(ms) {
  var d = new Date(typeof ms === "number" && isFinite(ms) ? ms : 0)
  function two(n) { return (n < 10 ? "0" : "") + n }
  return d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate())
}

// A word that can be stored: sanitized, at most 64 characters, not a comment.
function vocabWord(value) {
  if (typeof value !== "string") return ""
  var w = clean(value, VOCAB_MAX_WORD + 1)
  if (!canLookup(w) || w.length > VOCAB_MAX_WORD || w.charAt(0) === "#") return ""
  return w
}

// One line of the file -> {word, lang, added} or null (not a valid note).
function parseVocabularyLine(line) {
  if (line.length === 0 || line.charAt(0) === "#") return null
  var f = line.split("\t")
  if (f.length < 5) return null
  var word = vocabWord(f[0])
  if (!word || word !== f[0] || !HISTORY_LANG_RE.test(f[3]) || !VOCAB_DATE_RE.test(f[4])) return null
  return { word: word, lang: f[3], added: f[4] }
}

// File text -> {state: "ok"|"toolarge", lines: [{raw, entry}], count}.
// A file over 1 MB is not read at all (and so never rewritten). Entries past
// 5000 stay as plain lines.
function parseVocabulary(text) {
  var doc = { state: "ok", lines: [], count: 0 }
  if (typeof text !== "string" || text.length === 0) return doc
  if (text.length > VOCAB_MAX_BYTES) { doc.state = "toolarge"; return doc }
  var raws = text.split("\n")
  if (raws[raws.length - 1] === "") raws.pop()
  for (var i = 0; i < raws.length; i++) {
    var raw = raws[i].replace(/\r$/, "")
    var entry = doc.count < VOCAB_MAX_ENTRIES ? parseVocabularyLine(raw) : null
    if (entry) doc.count++
    doc.lines.push({ raw: raw, entry: entry })
  }
  return doc
}

// Document -> file text. The Anki header is added when the file has none.
function serializeVocabulary(doc) {
  var out = []
  var hasHeader = false
  for (var i = 0; i < doc.lines.length; i++) {
    if (doc.lines[i].raw.indexOf("#separator:") === 0) hasHeader = true
    out.push(doc.lines[i].raw)
  }
  if (!hasHeader) out = VOCAB_HEADER.concat(out)
  return out.join("\n") + "\n"
}

// Map (lang, word) -> true, for saved markers.
function vocabSaved(doc) {
  var map = {}
  if (!doc || !Array.isArray(doc.lines)) return map
  for (var i = 0; i < doc.lines.length; i++) {
    var e = doc.lines[i].entry
    if (e) map[vocabKey(e.word, e.lang)] = true
  }
  return map
}

// Back: first translation group as "nf \u2014 house, home m" (the pos label
// shortened), else the first definition. Example: view.example or "".
var POS_SHORT = { "noun": "n", "masculine noun": "nm", "feminine noun": "nf", "plural noun": "npl",
  "verb": "v", "transitive verb": "vt", "intransitive verb": "vi", "adjective": "adj", "adverb": "adv",
  "preposition": "prep", "conjunction": "conj", "pronoun": "pron", "interjection": "interj" }

function backLine(view) {
  if (!view) return ""
  if (view.translations && view.translations.length) {
    var g = view.translations[0]
    var items = []
    for (var i = 0; i < g.items.length; i++) items.push(g.items[i].word + (g.items[i].gender ? " " + g.items[i].gender : ""))
    var pos = POS_SHORT.hasOwnProperty(g.pos) ? POS_SHORT[g.pos] : g.pos
    return (pos ? pos + " \u2014 " : "") + items.join(", ")
  }
  if (view.definitions && view.definitions.length) return view.definitions[0].gloss
  return ""
}

// A note to save, from a buildView() result. `word` is the word the user
// picked (a suggestion), which is also the key of the saved marker.
function vocabEntry(view, word, lang) {
  var w = vocabWord(word)
  if (!w || typeof lang !== "string" || !HISTORY_LANG_RE.test(lang)) return null
  var target = view && view.targetLang ? view.targetLang : targetLang(lang)
  return { word: w, lang: lang, target: target, back: backLine(view), example: view && view.example ? view.example : "" }
}

function vocabLine(entry, added) {
  return [clean(entry.word, VOCAB_MAX_WORD), clean(entry.back, VOCAB_MAX_BACK), clean(entry.example, VOCAB_MAX_EXAMPLE),
    entry.lang, added].join("\t")
}

// Toggle (word, lang): saved -> removed (every line of it), else appended.
// op: {word, lang, entry (for adding), at}. Returns {doc, result} with result
// "added" | "removed" | "full" | "invalid" | "toolarge".
function toggleVocabulary(doc, op) {
  if (!doc || doc.state !== "ok") return { doc: doc, result: doc && doc.state === "toolarge" ? "toolarge" : "unreadable" }
  var word = vocabWord(op && op.word)
  if (!word || !op || typeof op.lang !== "string" || !HISTORY_LANG_RE.test(op.lang)) return { doc: doc, result: "invalid" }
  var key = vocabKey(word, op.lang)
  var kept = []
  var found = false
  for (var i = 0; i < doc.lines.length; i++) {
    var e = doc.lines[i].entry
    if (e && vocabKey(e.word, e.lang) === key) found = true
    else kept.push(doc.lines[i])
  }
  if (found) return { doc: { state: "ok", lines: kept, count: doc.count - (doc.lines.length - kept.length) }, result: "removed" }
  if (!op.entry || vocabKey(op.entry.word, op.entry.lang) !== key) return { doc: doc, result: "invalid" }
  if (doc.count >= VOCAB_MAX_ENTRIES) return { doc: doc, result: "full" }
  var added = isoDate(op.at)
  var next = { state: "ok", lines: doc.lines.concat([{ raw: vocabLine(op.entry, added), entry: { word: word, lang: op.lang, added: added } }]), count: doc.count + 1 }
  if (serializeVocabulary(next).length > VOCAB_MAX_BYTES) return { doc: doc, result: "full" }
  return { doc: next, result: "added" }
}

// A file that exists but could not be read must never be written: it would be
// replaced by what we think is an empty list. Only "not found" means empty.
// -> "ok" | "missing" | "unreadable"
function loadState(failed, notFound) {
  if (!failed) return "ok"
  return notFound === true ? "missing" : "unreadable"
}

// The unreadable vocabulary document: saving is refused ("unreadable").
function unreadableVocabulary() {
  return { state: "unreadable", lines: [], count: 0 }
}

// The example pair for a saved note, from
// `qamus <word> -l <lang> --to <other> --offline --json` (a BilingualEntry):
// the first pair of the first sense that has one, else more_examples[0].
// "text \u2014 translation", bounded and single-line; "" when none.
function entryExample(text, exitCode) {
  var doc = parseJson(text)
  if (!doc || exitCode !== 0 || errorOf(doc) || doc.found === false) return ""
  var sections = Array.isArray(doc.sections) ? doc.sections : []
  for (var i = 0; i < sections.length; i++) {
    var senses = sections[i] && Array.isArray(sections[i].senses) ? sections[i].senses : []
    for (var k = 0; k < senses.length; k++) {
      var line = senses[k] ? exampleLine(senses[k].examples) : ""
      if (line) return line
    }
  }
  return exampleLine(doc.more_examples)
}


// ------------------------------------------------------------ keybindings
//
// The Keys view: capture a combination, check it against `hyprctl binds -j`,
// and hand the choice to bin/qamus-keys, which validates it again and writes
// the marked block. Nothing here touches a file or runs a command.

var KEY_ACTIONS = [
  { id: "open", defaultCombo: "SUPER + CTRL + Q" },
  { id: "ocr", defaultCombo: "SUPER + ALT + Q" },
  { id: "selection", defaultCombo: "SUPER + SHIFT + CTRL + Q" },
  { id: "copyToggle", defaultCombo: "SUPER + CTRL + ALT + Q" }
]

// Descriptions bin/qamus-keys gives its binds (how we recognise our own).
var KEY_DESCRIPTIONS = {
  "Dictionary (qamus)": "open",
  "Dictionary: look up text on screen (OCR)": "ocr",
  "Dictionary: look up selection": "selection",
  "Dictionary: copy lookup on/off": "copyToggle"
}

// Hyprland modmask bits (verified against `hyprctl binds -j`: SUPER+CTRL = 68,
// SUPER+ALT = 72, SUPER+SHIFT+CTRL = 69, SUPER+CTRL+ALT = 76).
var MOD_BITS = { SHIFT: 1, CAPS: 2, CTRL: 4, ALT: 8, MOD2: 16, MOD3: 32, SUPER: 64, MOD5: 128 }
var MOD_ORDER = ["SUPER", "SHIFT", "CTRL", "ALT"]
var MOD_MASK = 1 | 4 | 8 | 64   // the four we offer; lock bits are ignored

var QT_MOD_SHIFT = 0x02000000
var QT_MOD_CTRL = 0x04000000
var QT_MOD_ALT = 0x08000000
var QT_MOD_META = 0x10000000
var QT_MOD_KEYPAD = 0x20000000

var QT_KEY_ESCAPE = 0x01000000
var QT_KEY_BACKSPACE = 0x01000003
var QT_KEY_DELETE = 0x01000007

// Qt key -> Hyprland (xkb keysym) name, for keys that are not letters, digits
// or F-keys.
var QT_NAMED_KEYS = {
  0x20: "SPACE", 0x01000001: "TAB", 0x01000004: "RETURN", 0x01000005: "RETURN",
  0x01000006: "INSERT", 0x01000010: "HOME", 0x01000011: "END",
  0x01000012: "LEFT", 0x01000013: "UP", 0x01000014: "RIGHT", 0x01000015: "DOWN",
  0x01000016: "PRIOR", 0x01000017: "NEXT",
  0x2f: "SLASH", 0x5c: "BACKSLASH", 0x2c: "COMMA", 0x2e: "PERIOD", 0x3b: "SEMICOLON",
  0x27: "APOSTROPHE", 0x5b: "BRACKETLEFT", 0x5d: "BRACKETRIGHT", 0x2d: "MINUS",
  0x3d: "EQUAL", 0x60: "GRAVE"
}

// With Shift held Qt reports the shifted symbol (Shift+/ is Key_Question); a
// Hyprland bind names the key itself (SHIFT + SLASH). US layout assumption.
var QT_SHIFTED_KEYS = {
  0x3f: "SLASH", 0x21: "1", 0x40: "2", 0x23: "3", 0x24: "4", 0x25: "5", 0x5e: "6",
  0x26: "7", 0x2a: "8", 0x28: "9", 0x29: "0", 0x5f: "MINUS", 0x2b: "EQUAL",
  0x7b: "BRACKETLEFT", 0x7d: "BRACKETRIGHT", 0x7c: "BACKSLASH", 0x3a: "SEMICOLON",
  0x22: "APOSTROPHE", 0x3c: "COMMA", 0x3e: "PERIOD", 0x7e: "GRAVE"
}

function qtKeyName(key, shift) {
  if (key >= 0x41 && key <= 0x5a) return String.fromCharCode(key)
  if (key >= 0x61 && key <= 0x7a) return String.fromCharCode(key - 32)
  if (key >= 0x30 && key <= 0x39) return String.fromCharCode(key)
  if (key >= 0x01000030 && key <= 0x01000047) return "F" + (key - 0x01000030 + 1)   // F1..F24
  if (shift && QT_SHIFTED_KEYS.hasOwnProperty(key)) return QT_SHIFTED_KEYS[key]
  if (QT_NAMED_KEYS.hasOwnProperty(key)) return QT_NAMED_KEYS[key]
  return ""
}

// Canonical "SUPER + SHIFT + CTRL + ALT + KEY" ordering, or "" when invalid.
// Same grammar as bin/qamus-keys: at least one of SUPER/CTRL/ALT, no repeats.
function canonicalCombo(text) {
  if (typeof text !== "string") return ""
  var m = /^((?:SUPER|SHIFT|CTRL|ALT) \+ )+([A-Z0-9_]{1,24})$/.exec(text)
  if (!m) return ""
  var parts = text.split(" + ")
  var key = parts.pop()
  if (MOD_ORDER.indexOf(key) >= 0) return ""
  var seen = {}
  for (var i = 0; i < parts.length; i++) {
    if (seen[parts[i]]) return ""
    seen[parts[i]] = true
  }
  if (!seen.SUPER && !seen.CTRL && !seen.ALT) return ""
  var out = []
  for (var j = 0; j < MOD_ORDER.length; j++) if (seen[MOD_ORDER[j]]) out.push(MOD_ORDER[j])
  out.push(key)
  return out.join(" + ")
}

// One key press while capturing. status: "wait" (only a modifier so far),
// "cancel" (Esc), "clear" (Backspace/Delete alone), "nomod" (needs SUPER, CTRL
// or ALT), "unsupported" (a key with no name we trust), "ok" (combo set).
function captureKey(key, modifiers) {
  var mods = modifiers | 0
  if (key === 0x01000020 || key === 0x01000021 || key === 0x01000022 || key === 0x01000023 ||
      key === 0x01001103 || key === 0x01000024 || key === 0x01000025) return { status: "wait", combo: "" }
  var bare = (mods & (QT_MOD_SHIFT | QT_MOD_CTRL | QT_MOD_ALT | QT_MOD_META)) === 0
  if (key === QT_KEY_ESCAPE && bare) return { status: "cancel", combo: "" }
  if ((key === QT_KEY_BACKSPACE || key === QT_KEY_DELETE) && bare) return { status: "clear", combo: "" }
  if (mods & QT_MOD_KEYPAD && key !== 0x01000005) return { status: "unsupported", combo: "" }
  var name = qtKeyName(key, (mods & QT_MOD_SHIFT) !== 0)
  if (!name) return { status: "unsupported", combo: "" }
  var parts = []
  if (mods & QT_MOD_META) parts.push("SUPER")
  if (mods & QT_MOD_SHIFT) parts.push("SHIFT")
  if (mods & QT_MOD_CTRL) parts.push("CTRL")
  if (mods & QT_MOD_ALT) parts.push("ALT")
  if (!(mods & (QT_MOD_META | QT_MOD_CTRL | QT_MOD_ALT))) return { status: "nomod", combo: "" }
  parts.push(name)
  var combo = canonicalCombo(parts.join(" + "))
  return combo ? { status: "ok", combo: combo } : { status: "unsupported", combo: "" }
}

// "SUPER + CTRL + Q" -> {mask, key}; null when invalid.
function parseCombo(text) {
  var c = canonicalCombo(text)
  if (!c) return null
  var parts = c.split(" + ")
  var key = parts.pop()
  var mask = 0
  for (var i = 0; i < parts.length; i++) mask |= MOD_BITS[parts[i]]
  return { mask: mask, key: key }
}

// Modifier names in SUPER, SHIFT, CTRL, ALT order for a modmask (lock bits ignored).
function decodeModmask(mask) {
  var out = []
  for (var i = 0; i < MOD_ORDER.length; i++) if ((mask & MOD_BITS[MOD_ORDER[i]]) !== 0) out.push(MOD_ORDER[i])
  return out
}

function comboFromBind(mask, key) {
  var mods = decodeModmask(mask)
  mods.push(String(key).toUpperCase())
  return mods.join(" + ")
}

var MAX_BINDS_OUTPUT = 2097152

// `hyprctl binds -j` -> [{mask, key, description, ours}] of keyboard binds in
// the root submap. Bounded; anything malformed is skipped.
function parseBinds(text) {
  if (typeof text !== "string" || text.length === 0 || text.length > MAX_BINDS_OUTPUT) return []
  var data = null
  try { data = JSON.parse(text) } catch (e) { return [] }
  if (!Array.isArray(data)) return []
  var out = []
  for (var i = 0; i < data.length && out.length < 2000; i++) {
    var b = data[i]
    if (!b || typeof b !== "object" || b.mouse === true || (b.submap && b.submap !== "")) continue
    if (typeof b.key !== "string" || typeof b.modmask !== "number" || b.key === "" || b.key.length > 40) continue
    var desc = clean(typeof b.description === "string" ? b.description : "", 80)
    var ours = KEY_DESCRIPTIONS.hasOwnProperty(desc) || /qamus/i.test(desc)
    out.push({ mask: b.modmask & MOD_MASK, key: b.key.toUpperCase(), description: desc, ours: ours,
               arg: clean(typeof b.arg === "string" ? b.arg : "", 80) })
  }
  return out
}

// The bind (not ours) that already uses this combo, or null.
function bindConflict(combo, binds) {
  var p = parseCombo(combo)
  if (!p || !Array.isArray(binds)) return null
  for (var i = 0; i < binds.length; i++) {
    var b = binds[i]
    if (!b.ours && b.mask === p.mask && b.key === p.key) return b
  }
  return null
}

// Per action: {combo, conflict: description|"", duplicate: otherActionId|""}.
function keysChecks(draft, binds) {
  var out = {}
  var firstUse = {}
  for (var i = 0; i < KEY_ACTIONS.length; i++) {
    var id = KEY_ACTIONS[i].id
    var combo = canonicalCombo(draft && draft[id]) || ""
    var entry = { combo: combo, conflict: "", duplicate: "" }
    if (combo) {
      var hit = bindConflict(combo, binds)
      if (hit) entry.conflict = hit.description || hit.arg || hit.key
      if (firstUse[combo]) entry.duplicate = firstUse[combo]
      else firstUse[combo] = id
    }
    out[id] = entry
  }
  return out
}

function keysBlocked(checks) {
  for (var id in checks) if (checks[id].conflict !== "" || checks[id].duplicate !== "") return true
  return false
}

// The draft as the JSON the writer takes; only valid combos, null = unbound.
function writerPayload(draft) {
  var binds = {}
  for (var i = 0; i < KEY_ACTIONS.length; i++) {
    var id = KEY_ACTIONS[i].id
    var c = canonicalCombo(draft && draft[id])
    binds[id] = c ? c : null
  }
  return JSON.stringify({ binds: binds })
}

function defaultDraft() {
  var d = {}
  for (var i = 0; i < KEY_ACTIONS.length; i++) d[KEY_ACTIONS[i].id] = KEY_ACTIONS[i].defaultCombo
  return d
}

// `qamus-keys status` output -> {ok, block, binds, legacy: [line numbers]}.
function parseKeysStatus(text) {
  var out = { ok: false, block: false, binds: {}, legacy: [] }
  if (typeof text !== "string" || text.length === 0 || text.length > 16384) return out
  var doc = null
  try { doc = JSON.parse(text) } catch (e) { return out }
  if (!doc || typeof doc !== "object" || doc.ok !== true) return out
  out.ok = true
  out.block = doc.block === true
  if (doc.binds && typeof doc.binds === "object") {
    for (var i = 0; i < KEY_ACTIONS.length; i++) {
      var id = KEY_ACTIONS[i].id
      var c = canonicalCombo(doc.binds[id])
      if (c) out.binds[id] = c
    }
  }
  if (Array.isArray(doc.legacy)) {
    for (var j = 0; j < doc.legacy.length && out.legacy.length < 20; j++)
      if (typeof doc.legacy[j] === "number" && isFinite(doc.legacy[j])) out.legacy.push(doc.legacy[j])
  }
  return out
}

// The draft the view starts from: the written block, else the defaults.
function draftFromStatus(status) {
  if (status && status.block) {
    var d = {}
    for (var i = 0; i < KEY_ACTIONS.length; i++) d[KEY_ACTIONS[i].id] = status.binds[KEY_ACTIONS[i].id] || ""
    return d
  }
  return defaultDraft()
}

// Prompt on the first open only when nothing is set up: no block, no older
// hand-written lines, and the prompt was not shown before.
function needsKeysPrompt(status, entry) {
  if (entry && typeof entry === "object" && entry.keysPrompted === true) return false
  return !!(status && status.ok && !status.block && status.legacy.length === 0)
}

// `qamus-keys write|remove` output -> {ok, error, reloaded, restored}. A change counts as
// saved only when the writer says it verified it against the live Hyprland.
function parseKeysResult(text, exitCode) {
  var doc = null
  try { doc = JSON.parse(String(text)) } catch (e) {}
  if (doc && doc.ok === true && exitCode === 0 && (doc.verified === true || doc.changed === false))
    return { ok: true, error: "", reloaded: doc.reloaded === true, restored: false }
  var msg = doc && typeof doc.error === "string" ? clean(doc.error, 400) : ""
  return { ok: false, error: msg, reloaded: false, restored: !!(doc && doc.restored === true) }
}

// Plugin file path from a file:// URL (Qt.resolvedUrl).
function fileUrlPath(url) {
  var s = String(url)
  if (s.indexOf("file://") !== 0) return ""
  try { return decodeURIComponent(s.slice(7)) } catch (e) { return "" }
}
