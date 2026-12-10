import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Logic.js" as Logic

// qamus dictionary overlay. Type a word, see suggestions and a compact
// offline preview; Enter opens the full entry in a floating terminal,
// Ctrl+C copies the first translation. All lookups are argv arrays run
// through Process (no shell), every answer is bounded and parsed in Logic.js,
// and everything shown is plain text.
Item {
  id: root

  property var shell: null
  property var manifest: null

  // Normally "qamus" from PATH; QAMUS_BIN overrides it (development only).
  // To test a local build, link it as ~/.local/bin/qamus (ahead of /usr/bin).
  readonly property string bin: Quickshell.env("QAMUS_BIN") || "qamus"
  readonly property string pluginId: (manifest && manifest.id) || "io.github.korex-f.qamus"

  property bool opened: false
  property string query: ""

  // "unknown" | "ok" | "missing" | "old" (older than qamus 0.1.6, which has --stdin)
  property string binState: "unknown"
  readonly property bool binBlocked: binState === "missing" || binState === "old"

  // Suggestions: state "idle" | "loading" | "ok" | "empty" | "error"
  property string suggestState: "idle"
  property var suggestions: []
  property var suggestError: null
  property int selectedIndex: 0

  // Preview: state "idle" | "loading" | "ok" | "notfound" | "error"
  property string previewState: "idle"
  property var preview: null
  property var previewError: null

  property string toast: ""

  // History: the "Recent" list shown while the query is empty (see Logic.js).
  // Stored locally only; read when the overlay opens, written atomically.
  readonly property bool historyEnabled: Logic.historyEnabled(copyPopup.entry)
  property bool historyMode: false
  property var history: []
  property bool historyReady: false
  property var historyPending: []
  readonly property string historyDir: Logic.historyDir(Quickshell.env("XDG_STATE_HOME"), Quickshell.env("HOME"))

  // Vocabulary (saved words, an Anki text file): $XDG_DATA_HOME/qamus/vocabulary.tsv.
  // User data, written only on an explicit save; read when the overlay opens
  // or a copy-lookup card appears. Unknown lines are kept as they are.
  readonly property string vocabDir: Logic.vocabularyDir(Quickshell.env("XDG_DATA_HOME"), Quickshell.env("HOME"))
  property var vocabDoc: null
  property var vocabSaved: ({})
  property bool vocabReady: false
  property var vocabPending: []
  property var vocabFetch: null
  // Notes waiting for their example fetch: request id -> entry.
  property var exampleCtx: ({})
  property int exampleSeq: 0
  property bool historyBlocked: false
  property bool historyWarned: false

  // Keys view: choose the keybindings, written by bin/qamus-keys (see Logic.js).
  property bool keysMode: false
  property var keysDraft: Logic.defaultDraft()
  property bool keysDirty: false
  property var keysStatus: null
  property var keysBinds: []
  property bool keysBindsOk: true
  property int keysIndex: 0
  property bool keysCapture: false
  property bool keysBusy: false
  property string keysMessage: ""
  readonly property var keysChecks: Logic.keysChecks(keysDraft, keysBinds)
  readonly property bool keysHasBlock: keysStatus !== null && keysStatus.block === true
  readonly property int keysItemCount: Logic.KEY_ACTIONS.length + 2 + (keysHasBlock ? 1 : 0)
  readonly property string keysScript: Logic.fileUrlPath(Qt.resolvedUrl("../bin/qamus-keys"))

  readonly property var selected: selectedIndex >= 0 && selectedIndex < suggestions.length ? suggestions[selectedIndex] : null

  // Shares the [menu] surface tokens, as Emojis does.
  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color border: Commons.Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Commons.Color.menu.scrim
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  readonly property int cornerRadius: Style.cornerRadius
  property string fontFamily: Style.font.menuFamily
  property int contentMargin: Style.spacing.panelPadding
  property int contentSpacing: Style.spacing.md
  property int headerHeight: Math.max(Style.space(34), Style.font.title + Style.spacing.controlPaddingY * 2)
  property int cardWidth: Math.min(Style.space(680), panel.width - Style.gapsOut * 2)
  // The card is sized to its content: the body is a fixed number of list rows
  // while there are results to show (so it does not jump while typing, and the
  // preview scrolls inside it), and a short strip for hints and messages.
  readonly property int rowHeight: Math.max(Style.space(30), Style.font.title + Style.spacing.controlPaddingY * 2)
  readonly property int listRows: 8
  readonly property int messageRows: 3
  readonly property bool showResults: (root.query !== "" || root.historyMode) && !root.binBlocked && root.suggestState !== "error" && root.suggestState !== "empty"
  readonly property int bodyHeight: rowHeight * (keysMode ? 11 : showResults ? listRows : messageRows)
  property int cardHeight: Math.min(
    bodyHeight + headerHeight + footer.height + contentSpacing * 3 + 1 + card.contentTopInset + card.contentBottomInset,
    panel.height - Style.gapsOut * 2)
  property int listWidth: Math.round((cardWidth - contentMargin * 2) * 0.36)

  Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  // Copy a word anywhere, get a small card under the pointer (see CopyPopup.qml).
  CopyPopup {
    id: copyPopup
    shell: root.shell
    bin: root.bin
    pluginId: root.pluginId
    suspended: root.opened
    saved: root.vocabSaved
    onLooked: function(word, lang) { root.record(word, lang) }
    onOverlayRequested: function(query) { root.openOverlay(query, "") }
    onShown: root.loadVocabulary()
    onSaveRequested: function(entry) { root.addVocabulary(entry) }
  }

  // Pronunciation (qamus 0.1.8 --say): the play key and the note button.
  Player {
    id: player
    bin: root.bin
    onFinished: function(state, message) { root.played(state, message) }
  }

  property var suggestTracker: Logic.createTracker()
  property var previewTracker: Logic.createTracker()
  property var vocabTracker: Logic.createTracker()
  property var suggestProc: null
  property var previewProc: null

  function open(payloadJson) {
    var payload = Logic.parsePayload(payloadJson)
    // {"popup": ...} only switches the copy lookup; the overlay stays closed.
    if (payload.popup) {
      copyPopup.command(payload.popup)
      return
    }
    // {"ocr": "start"|"overlay"}: the plugin runs the OCR script itself and shows the
    // card under the region ("overlay": opens the overlay with the word instead).
    if (payload.ocr) {
      copyPopup.startOcr(payload.ocr)
      return
    }
    // {"history": "clear"} forgets the recent words; the overlay stays closed.
    if (payload.history) {
      root.clearHistory()
      Quickshell.execDetached(["omarchy-notification-send", "--transient", "-t", "1500", "qamus", strings.t("history.cleared")])
      return
    }
    // {"selection": "primary"}: the plugin reads the primary selection itself
    // (content and privacy state from the same offer), then opens the overlay.
    if (payload.selection) {
      root.readPrimary()
      return
    }
    root.openOverlay(payload.query, payload.keys)
  }

  // ------------------------------------------------------------ selection key

  property bool primaryActive: false
  // The last highlighted text the selection key put in the search (memory only).
  property string lastPrimary: ""

  function readPrimary() {
    if (root.primaryActive) return
    root.primaryActive = true
    primaryTimer.restart()
    primaryProc.running = true
  }

  // A line of bin/qamus-clip-read --always, or "" on timeout: the highlighted
  // text becomes the query only if it passes the copy-lookup filter.
  function primaryDone(line) {
    if (!root.primaryActive) return
    root.primaryActive = false
    primaryTimer.stop()
    primaryProc.running = false
    var candidate = Logic.copyCandidate(Logic.parseClipLine(line))
    var query = Logic.freshSelection(candidate, root.lastPrimary)
    if (query) root.lastPrimary = query
    root.openOverlay(query, "")
  }

  // One-shot watch: the first event fires at once for the current offer, with
  // its content on stdin and CLIPBOARD_STATE for that same offer.
  Process {
    id: primaryProc
    command: ["setpriv", "--pdeathsig", "TERM", "wl-paste", "--primary", "--type", "text",
      "--watch", "bash", copyPopup.clipScript, "--always"]
    stdout: SplitParser {
      onRead: function(data) { root.primaryDone(data) }
    }
    onExited: root.primaryDone("")
  }

  Timer {
    id: primaryTimer
    interval: 1500
    onTriggered: root.primaryDone("")
  }

  function openOverlay(query, keys) {
    root.opened = true
    root.keysMode = false
    root.keysCapture = false
    root.toast = ""
    root.checkBinary()
    root.loadVocabulary()
    input.text = query
    root.query = query
    root.resetResults()
    if (root.query) root.runSuggest()
    else root.openHistory()
    Qt.callLater(function() {
      input.forceActiveFocus()
      input.selectAll()
    })
    if (keys) root.openKeys()
    else if (copyPopup.entry.keysPrompted !== true && root.keysScript && !query)
      root.spawn("keysAuto", 0, ["bash", root.keysScript, "status"])
  }

  // ------------------------------------------------------------ keys view

  function openKeys() {
    root.keysMode = true
    root.keysCapture = false
    root.keysIndex = 0
    root.keysMessage = ""
    root.keysDirty = false
    root.keysDraft = Logic.defaultDraft()
    root.keysStatus = null
    root.keysBinds = []
    root.keysBindsOk = true
    cancelAll()
    root.spawn("keysStatus", 0, ["bash", root.keysScript, "status"])
    root.spawn("keysBinds", 0, ["hyprctl", "binds", "-j"])
    Qt.callLater(function() { keysScope.forceActiveFocus() })
  }

  function closeKeys() {
    root.keysMode = false
    root.keysCapture = false
    Qt.callLater(function() { input.forceActiveFocus() })
  }

  function setKey(id, combo) {
    var d = {}
    for (var k in root.keysDraft) d[k] = root.keysDraft[k]
    d[id] = combo
    root.keysDraft = d
    root.keysDirty = true
    root.keysMessage = ""
  }

  function keysSave() {
    if (root.keysBusy || root.keysScript === "") return
    if (Logic.keysBlocked(root.keysChecks)) { root.keysMessage = strings.t("keys.blocked"); return }
    root.keysBusy = true
    root.keysMessage = strings.t("keys.busy")
    root.spawn("keysWrite", 0, ["bash", root.keysScript, "write", "--json", Logic.writerPayload(root.keysDraft)])
  }

  function keysRemove() {
    if (root.keysBusy || root.keysScript === "") return
    root.keysBusy = true
    root.keysMessage = strings.t("keys.busy")
    root.spawn("keysRemove", 0, ["bash", root.keysScript, "remove"])
  }

  function keysSkip() {
    copyPopup.setSetting("keysPrompted", true)
    root.closeKeys()
  }

  function keysActivate(index) {
    root.keysIndex = index
    var n = Logic.KEY_ACTIONS.length
    if (index < n) { root.keysCapture = true; root.keysMessage = ""; return }
    if (index === n) root.keysSave()
    else if (index === n + 1) root.keysSkip()
    else root.keysRemove()
  }

  function keysCaptured(event) {
    var r = Logic.captureKey(event.key, event.modifiers)
    var id = Logic.KEY_ACTIONS[root.keysIndex].id
    if (r.status === "wait") return
    if (r.status === "cancel") root.keysCapture = false
    else if (r.status === "clear") { root.setKey(id, ""); root.keysCapture = false }
    else if (r.status === "ok") { root.setKey(id, r.combo); root.keysCapture = false }
    else if (r.status === "nomod") root.keysMessage = strings.t("keys.needMod")
    else root.keysMessage = strings.t("keys.unsupported")
  }

  function keysPressed(event) {
    event.accepted = true
    if (event.isAutoRepeat) return
    if (root.keysCapture) { root.keysCaptured(event); return }
    var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
    var n = Logic.KEY_ACTIONS.length
    var count = root.keysItemCount
    if (event.key === Qt.Key_Escape) root.closeKeys()
    else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && event.key === Qt.Key_N))
      root.keysIndex = (root.keysIndex + 1) % count
    else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && event.key === Qt.Key_P))
      root.keysIndex = (root.keysIndex + count - 1) % count
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space)
      root.keysActivate(root.keysIndex)
    else if ((event.key === Qt.Key_Backspace || event.key === Qt.Key_Delete) && root.keysIndex < n)
      root.setKey(Logic.KEY_ACTIONS[root.keysIndex].id, "")
    else if (event.key === Qt.Key_R && !ctrl && root.keysIndex < n)
      root.setKey(Logic.KEY_ACTIONS[root.keysIndex].id, Logic.KEY_ACTIONS[root.keysIndex].defaultCombo)
    else event.accepted = false
  }

  // What the notice area under the rows says.
  readonly property string keysNotice: {
    if (root.keysCapture && root.keysMessage === "") return strings.t("keys.captureHint")
    if (root.keysMessage !== "") return root.keysMessage
    var n = Logic.KEY_ACTIONS.length
    if (root.keysIndex < n) {
      var c = root.keysChecks[Logic.KEY_ACTIONS[root.keysIndex].id]
      if (c.conflict !== "") return strings.t("keys.conflict").arg(c.combo).arg(c.conflict)
      if (c.duplicate !== "") return strings.t("keys.duplicate")
    }
    if (Logic.keysBlocked(root.keysChecks)) return strings.t("keys.blocked")
    if (root.keysStatus !== null && root.keysStatus.legacy.length > 0) return strings.t("keys.legacy")
    if (!root.keysBindsOk) return strings.t("keys.bindsUnavailable")
    return strings.t("keys.intro")
  }

  function close() {
    root.keysMode = false
    root.keysCapture = false
    root.opened = false
    root.cancelAll()
  }

  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide(root.pluginId)
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  function cancelAll() {
    suggestDebounce.stop()
    previewDebounce.stop()
    suggestTracker.cancel()
    previewTracker.cancel()
    root.killProc(root.suggestProc)
    root.killProc(root.previewProc)
    root.suggestProc = null
    root.previewProc = null
    vocabTracker.cancel()
    root.vocabFetch = null
  }

  function killProc(proc) {
    if (proc && proc.running) proc.running = false
  }

  function resetResults() {
    root.historyMode = false
    root.suggestions = []
    root.selectedIndex = 0
    root.suggestState = "idle"
    root.suggestError = null
    root.clearPreview()
  }

  function clearPreview() {
    dwellTimer.stop()
    previewDebounce.stop()
    previewTracker.cancel()
    root.killProc(root.previewProc)
    root.previewProc = null
    root.preview = null
    root.previewError = null
    root.previewState = "idle"
  }

  // The query was edited by the user.
  function queryEdited(text) {
    root.query = Logic.normalizeQuery(text)
    root.toast = ""
    if (!Logic.canLookup(root.query)) {
      suggestDebounce.stop()
      suggestTracker.cancel()
      root.killProc(root.suggestProc)
      root.suggestProc = null
      root.resetResults()
      if (root.query) root.suggestState = "empty"
      else root.showHistory()
      return
    }
    root.suggestState = "loading"
    suggestDebounce.restart()
  }

  function runSuggest() {
    if (root.binBlocked || !Logic.canLookup(root.query)) return
    var id = suggestTracker.begin()
    root.killProc(root.suggestProc)
    root.suggestState = "loading"
    root.suggestProc = root.spawn("suggest", id, [root.bin, "suggest", "--stdin", "--limit", "8", "--json"], root.query)
  }

  function runPreview() {
    var item = root.selected
    if (!item || root.binBlocked) return
    var id = previewTracker.begin()
    root.killProc(root.previewProc)
    root.previewState = "loading"
    root.previewProc = root.spawn("preview", id, [root.bin, "lookup", "--stdin", "-l", item.lang, "--offline", "--json"], item.word)
  }

  function checkBinary() {
    // Once per open: found, and new enough for --stdin (qamus 0.1.6).
    root.spawn("check", 0, ["sh", "-c", 'exec "$1" --version 2>/dev/null', "sh", root.bin])
  }

  // stdin: text written to the process's stdin (then closed), never put in argv.
  function spawn(kind, id, argv, stdin) {
    var proc = procComponent.createObject(root, { kind: kind, reqId: id, command: argv, stdinText: stdin || "" })
    proc.running = true
    return proc
  }

  // A process finished (never a killed or superseded one: the tracker says so).
  function finished(kind, id, code, output) {
    if (kind === "keysAuto") {
      var auto = Logic.parseKeysStatus(output)
      if (code === 0 && root.opened && !root.keysMode && root.query === ""
          && Logic.needsKeysPrompt(auto, copyPopup.entry)) {
        copyPopup.setSetting("keysPrompted", true)
        root.openKeys()
      }
      return
    }
    if (kind === "keysStatus") {
      if (!root.keysMode) return
      var st = Logic.parseKeysStatus(output)
      root.keysStatus = st.ok ? st : { ok: false, block: false, binds: {}, legacy: [] }
      if (st.ok && !root.keysDirty) root.keysDraft = Logic.draftFromStatus(st)
      return
    }
    if (kind === "keysBinds") {
      var list = Logic.parseBinds(output)
      root.keysBindsOk = code === 0 && list.length > 0
      root.keysBinds = list
      return
    }
    if (kind === "keysWrite" || kind === "keysRemove") {
      root.keysBusy = false
      var res = Logic.parseKeysResult(output, code)
      if (res.ok) {
        root.keysMessage = kind === "keysRemove" ? strings.t("keys.removed")
          : res.reloaded ? strings.t("keys.saved") : strings.t("keys.savedNoReload")
        if (kind === "keysWrite") copyPopup.setSetting("keysPrompted", true)
        root.keysDirty = kind === "keysWrite"
        root.spawn("keysStatus", 0, ["bash", root.keysScript, "status"])
      } else {
        root.keysMessage = strings.t("keys.failed").arg(res.error || strings.t("errorFallback"))
      }
      return
    }
    if (kind === "check") {
      root.binState = Logic.binaryState(output, code)
      if (root.binState === "ok" && root.opened && root.query && root.suggestState === "idle") root.runSuggest()
      return
    }
    if (kind === "vocab") {
      var f = root.vocabFetch
      if (!f || !vocabTracker.isCurrent(id)) return
      root.vocabFetch = null
      var v = Logic.parsePreview(output, code)
      var entry = v.state === "ok" ? Logic.vocabEntry(v.view, f.word, f.lang) : null
      if (entry) root.addVocabulary(entry)
      else root.toast = strings.t("vocab.unavailable")
      return
    }
    if (kind === "example") {
      var pending = root.exampleCtx[id]
      if (!pending) return
      var ctx = root.exampleCtx
      delete ctx[id]
      root.exampleCtx = ctx
      var line = Logic.entryExample(output, code)
      if (line) pending.example = line
      root.toggleVocabulary(pending.word, pending.lang, pending)
      return
    }
    if (kind === "suggest") {
      if (!suggestTracker.isCurrent(id) || !root.opened) return
      var s = Logic.parseSuggestions(output, code)
      root.suggestError = s.error
      root.suggestions = s.suggestions
      root.suggestState = s.state
      root.selectedIndex = 0
      if (s.state === "ok") {
        previewDebounce.restart()
      } else {
        root.clearPreview()
      }
    } else if (kind === "preview") {
      if (!previewTracker.isCurrent(id) || !root.opened) return
      var p = Logic.parsePreview(output, code)
      root.previewError = p.error
      root.preview = p.view
      root.previewState = p.state
      if (p.state === "ok" && root.historyEnabled) dwellTimer.restart()
    }
  }

  // ------------------------------------------------------------ history

  // Overlay opened with an empty query: read the file, then show the list.
  function openHistory() {
    if (!root.historyEnabled || !root.historyDir) return
    if (root.historyReady) historyFile.reload()
    else root.loadHistory()
  }

  function showHistory() {
    if (!root.historyEnabled || !root.opened || root.binBlocked) return
    if (root.history.length === 0) return
    root.suggestions = Logic.historySuggestions(root.history)
    root.suggestState = "ok"
    root.historyMode = true
    root.selectedIndex = 0
    previewDebounce.restart()
  }

  // First use: create the directory (fixed argv), then point the FileView at it.
  function loadHistory() {
    if (mkdirProc.running || !root.historyDir) return
    mkdirProc.running = true
  }

  function record(word, lang) {
    if (!root.historyEnabled) return
    root.applyHistory({ op: "record", word: word, lang: lang, at: Date.now() })
  }

  function forget(word, lang) {
    root.applyHistory({ op: "remove", word: word, lang: lang })
  }

  function clearHistory() {
    root.applyHistory({ op: "clear" })
    root.history = []
    if (root.historyMode) {
      root.historyMode = false
      root.resetResults()
    }
  }

  // Not read yet: queue the change, read the file, apply the queue on load.
  function applyHistory(op) {
    if (!root.historyReady) {
      var queue = root.historyPending.slice()
      queue.push(op)
      root.historyPending = queue.slice(-200)
      root.loadHistory()
      return
    }
    root.history = Logic.applyHistoryOp(root.history, op)
    root.saveHistory()
  }

  function saveHistory() {
    if (!root.historyDir) return
    if (root.historyBlocked) {
      // The file exists but could not be read: never replace it.
      if (!root.historyWarned) {
        root.historyWarned = true
        root.say(strings.t("history.unreadable"))
      }
      return
    }
    historyFile.setText(Logic.serializeHistory(root.history))
  }

  // The file was read (or does not exist yet).
  function historyLoaded(text, state) {
    root.historyBlocked = state === "unreadable"
    root.historyWarned = false
    var list = Logic.parseHistory(text)
    var pending = root.historyPending
    root.historyPending = []
    for (var i = 0; i < pending.length; i++) list = Logic.applyHistoryOp(list, pending[i])
    root.history = list
    root.historyReady = true
    if (pending.length > 0) root.saveHistory()
    if (root.opened && root.query === "" && !root.historyMode) root.showHistory()
    else if (root.historyMode) {
      root.suggestions = Logic.historySuggestions(root.history)
      root.selectedIndex = Math.min(root.selectedIndex, Math.max(0, root.suggestions.length - 1))
    }
  }

  // Ctrl+Delete: forget the selected recent word.
  function forgetSelected() {
    var item = root.selected
    if (!root.historyMode || !item) return
    root.forget(item.word, item.lang)
    var keep = root.selectedIndex
    root.suggestions = Logic.historySuggestions(root.history)
    if (root.suggestions.length === 0) {
      root.historyMode = false
      root.resetResults()
      return
    }
    root.selectedIndex = Math.min(keep, root.suggestions.length - 1)
    root.clearPreview()
    root.previewState = "loading"
    previewDebounce.restart()
  }

  Process {
    id: mkdirProc
    command: ["mkdir", "-p", "--", root.historyDir]
    onExited: {
      historyFile.path = root.historyDir + "/shell-history.json"
      historyFile.reload()
    }
  }

  FileView {
    id: historyFile
    atomicWrites: true
    printErrors: false
    onLoaded: root.historyLoaded(String(text() || ""), "ok")
    onLoadFailed: function(error) {
      root.historyLoaded("", Logic.loadState(true, error === FileViewError.FileNotFound))
    }
  }

  // The previewed word stayed up for a moment: count it as looked up.
  Timer {
    id: dwellTimer
    interval: Logic.HISTORY_DWELL_MS
    onTriggered: {
      var item = root.selected
      if (item && root.opened && root.previewState === "ok") root.record(item.word, item.lang)
    }
  }

  // ------------------------------------------------------------ vocabulary

  function loadVocabulary() {
    if (!root.vocabDir) return
    if (vocabFile.path === "") {
      if (!vocabMkdir.running) vocabMkdir.running = true
    } else {
      vocabFile.reload()
    }
  }

  // The file was read (or does not exist yet): apply what was queued meanwhile.
  function vocabLoaded(text, state) {
    var doc = state === "unreadable" ? Logic.unreadableVocabulary() : Logic.parseVocabulary(text)
    var pending = root.vocabPending
    root.vocabPending = []
    root.vocabDoc = doc
    root.vocabReady = true
    root.vocabSaved = Logic.vocabSaved(doc)
    for (var i = 0; i < pending.length; i++) root.toggleVocabulary(pending[i].word, pending[i].lang, pending[i].entry)
  }

  function notify(text) {
    Quickshell.execDetached(["omarchy-notification-send", "--transient", "-t", "1500", "qamus", text])
  }

  // Save the word, or remove it when it is saved already.
  function toggleVocabulary(word, lang, entry) {
    if (!root.vocabDir) { root.say(strings.t("vocab.unavailable")); return }
    if (!root.vocabReady) {
      var queue = root.vocabPending.slice()
      queue.push({ word: word, lang: lang, entry: entry })
      root.vocabPending = queue.slice(-20)
      root.loadVocabulary()
      return
    }
    var r = Logic.toggleVocabulary(root.vocabDoc, { word: word, lang: lang, entry: entry, at: Date.now() })
    if (r.result === "added" || r.result === "removed") {
      root.vocabDoc = r.doc
      root.vocabSaved = Logic.vocabSaved(r.doc)
      vocabFile.setText(Logic.serializeVocabulary(r.doc))
    }
    var key = { added: "vocab.savedWord", removed: "vocab.removedWord", full: "vocab.full", toolarge: "vocab.tooLarge", unreadable: "vocab.unreadable" }[r.result]
    root.say(key ? strings.t(key).arg(word) : strings.t("vocab.unavailable"))
  }

  // Save a note: a saved word is removed at once; a new one first gets its
  // example from the full entry (fetched only now, never for the preview).
  // A failed or empty fetch saves the note without an example.
  function addVocabulary(entry) {
    if (!entry) return
    if (root.vocabSaved[Logic.vocabKey(entry.word, entry.lang)] === true || root.binBlocked) {
      root.toggleVocabulary(entry.word, entry.lang, entry)
      return
    }
    var id = ++root.exampleSeq
    var ctx = root.exampleCtx
    ctx[id] = entry
    root.exampleCtx = ctx
    root.spawn("example", id, [root.bin, "lookup", "--stdin", "-l", entry.lang, "--to", entry.target, "--offline", "--json"], entry.word)
  }

  // Inline in the overlay, a short notification for the card.
  function say(text) {
    if (root.opened) root.toast = text
    else root.notify(text)
  }

  // Ctrl+S: toggle the selected word. The entry comes from the preview when
  // it is the selected word's, else it is fetched with the same offline command.
  function saveSelected() {
    var item = root.selected
    if (!item) return
    if (root.vocabSaved[Logic.vocabKey(item.word, item.lang)] === true) {
      root.toggleVocabulary(item.word, item.lang, null)
      return
    }
    if (root.previewState === "ok" && root.preview) {
      var entry = Logic.vocabEntry(root.preview, item.word, item.lang)
      if (entry) root.addVocabulary(entry)
      else root.toast = strings.t("vocab.unavailable")
      return
    }
    if (root.binBlocked) return
    var id = vocabTracker.begin()
    root.vocabFetch = { word: item.word, lang: item.lang }
    root.spawn("vocab", id, [root.bin, "lookup", "--stdin", "-l", item.lang, "--offline", "--json"], item.word)
  }

  Process {
    id: vocabMkdir
    command: ["mkdir", "-p", "--", root.vocabDir]
    onExited: {
      vocabFile.path = root.vocabDir + "/vocabulary.tsv"
      vocabFile.reload()
    }
  }

  FileView {
    id: vocabFile
    atomicWrites: true
    printErrors: false
    onLoaded: root.vocabLoaded(String(text() || ""), "ok")
    onLoadFailed: function(error) {
      root.vocabLoaded("", Logic.loadState(true, error === FileViewError.FileNotFound))
    }
  }

  function select(delta) {
    var count = root.suggestions.length
    if (count === 0) return
    root.selectedIndex = Logic.moveIndex(root.selectedIndex, delta, count)
    dwellTimer.stop()
    root.toast = ""
    root.preview = null
    root.previewState = "loading"
    previewDebounce.restart()
    list.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function openFull() {
    var item = root.selected
    if (!item) return
    var command = Logic.terminalCommand(root.bin, item.word, item.lang)
    if (!command) return
    root.record(item.word, item.lang)
    root.dismiss()
    Util.execArgv(["omarchy-launch-floating-terminal-with-presentation", command])
  }

  // The selected word has a recording (the preview carries `audio`).
  readonly property var playTarget: root.previewState === "ok" ? Logic.playTarget(root.preview, root.selected) : null

  // Ctrl+L: play the pronunciation. One at a time; nothing without a recording.
  function playSelected() {
    var target = root.playTarget
    if (!target || player.playing) return
    root.toast = ""
    player.play(target.word, target.lang)
  }

  function played(state, message) {
    if (!root.opened) return
    if (state === "none") root.toast = strings.t("play.none")
    else if (state === "error") root.toast = message ? strings.t("play.failed").arg(message) : strings.t("play.error")
  }

  function copyTranslation() {
    var word = root.previewState === "ok" ? Logic.firstTranslation(root.preview) : ""
    if (!word) {
      root.toast = strings.t("nothingToCopy")
      return
    }
    Quickshell.execDetached(["wl-copy", "--", word])
    if (root.selected) root.record(root.selected.word, root.selected.lang)
    root.toast = strings.t("copied").arg(word)
    toastTimer.restart()
  }

  // Message for the results area, or "" when there is a list to show.
  function errorText(error) {
    if (!error) return ""
    if (error.kind === "no_pack") return strings.t("noPack")
    if (error.kind === "unreadable") return strings.t("unreadable")
    return error.message || strings.t("errorFallback")
  }

  readonly property string statusText: {
    if (root.binState === "old") return strings.t("oldVersion")
    if (root.binBlocked) return strings.t("missing")
    if (!root.query && !root.historyMode) return strings.t("hint")
    if (root.suggestState === "error") return root.errorText(root.suggestError)
    if (root.suggestState === "empty") return strings.t("noMatch")
    if (root.suggestState === "loading" && root.suggestions.length === 0) return strings.t("loading")
    return ""
  }

  Timer {
    id: suggestDebounce
    interval: 120
    onTriggered: root.runSuggest()
  }

  Timer {
    id: previewDebounce
    interval: 120
    onTriggered: root.runPreview()
  }

  Timer {
    id: toastTimer
    interval: 700
    onTriggered: root.dismiss()
  }

  Component {
    id: procComponent
    Process {
      id: proc
      property string kind: ""
      property int reqId: 0
      property int code: -1
      property string output: ""
      property bool exited: false
      property bool collected: false
      property string stdinText: ""
      stdinEnabled: stdinText !== ""
      onStarted: {
        if (proc.stdinText !== "") {
          proc.write(proc.stdinText + "\n")
          proc.stdinEnabled = false   // closes stdin: qamus reads the first line
        }
      }

      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          proc.output = text
          proc.collected = true
          proc.maybeDone()
        }
      }
      onExited: function(exitCode, exitStatus) {
        proc.code = exitStatus === 0 ? exitCode : -1
        proc.exited = true
        proc.maybeDone()
      }
      function maybeDone() {
        if (!proc.exited || !proc.collected) return
        root.finished(proc.kind, proc.reqId, proc.code, proc.output)
        proc.destroy()
      }
    }
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: "omarchy-qamus"

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Column {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: root.contentSpacing

        Item {
          width: parent.width
          height: root.headerHeight

          Text {
            id: recentLabel
            textFormat: Text.PlainText
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.historyMode && input.text.length === 0 && !root.keysMode
            text: strings.t("history.recent")
            color: root.foreground
            opacity: 0.55
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.keysMode
            text: strings.t("keys.title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            elide: Text.ElideRight
          }

          TextInput {
            id: input
            visible: !root.keysMode
            anchors.left: parent.left
            anchors.right: recentLabel.visible ? recentLabel.left : parent.right
            anchors.rightMargin: recentLabel.visible ? Style.space(8) : 0
            anchors.verticalCenter: parent.verticalCenter
            color: root.foreground
            selectionColor: root.selectedBackground
            selectedTextColor: root.selectedText
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            clip: true
            focus: true
            maximumLength: 100
            inputMethodHints: Qt.ImhNoPredictiveText
            onTextEdited: root.queryEdited(text)

            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
              var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
              if (event.key === Qt.Key_Escape) {
                root.dismiss()
              } else if (event.key === Qt.Key_Down || (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier)) || (ctrl && event.key === Qt.Key_N)) {
                root.select(1)
              } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier)) || (ctrl && event.key === Qt.Key_P)) {
                root.select(-1)
              } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                root.openFull()
              } else if (ctrl && event.key === Qt.Key_Delete && root.historyMode) {
                if (event.modifiers & Qt.ShiftModifier) root.clearHistory()
                else root.forgetSelected()
              } else if (ctrl && event.key === Qt.Key_K) {
                root.openKeys()
              } else if (ctrl && event.key === Qt.Key_L) {
                root.playSelected()
              } else if (ctrl && event.key === Qt.Key_S) {
                root.saveSelected()
              } else if (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_Y)) {
                root.copyTranslation()
              } else {
                return
              }
              event.accepted = true
            }

            Text {
              textFormat: Text.PlainText
              anchors.fill: parent
              visible: input.text.length === 0 && input.preeditText.length === 0
              text: strings.t("search")
              color: root.foreground
              opacity: 0.58
              font: input.font
              verticalAlignment: Text.AlignVCenter
              elide: Text.ElideRight
            }
          }
        }

        Rectangle {
          width: parent.width
          height: 1
          color: root.border
          opacity: 0.5
        }

        FocusScope {
          id: keysScope
          width: parent.width
          height: root.bodyHeight
          visible: root.keysMode
          Keys.onPressed: function(event) { root.keysPressed(event) }

          Column {
            anchors.fill: parent
            spacing: Style.space(2)

            Repeater {
              model: Logic.KEY_ACTIONS
              delegate: Rectangle {
                id: keyRow
                required property int index
                required property var modelData
                readonly property bool current: index === root.keysIndex
                readonly property var check: root.keysChecks[modelData.id]
                width: parent.width
                height: root.rowHeight
                radius: root.cornerRadius
                color: current ? root.selectedBackground : "transparent"

                Text {
                  textFormat: Text.PlainText
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.right: combo.left
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("keys.action." + keyRow.modelData.id)
                  color: keyRow.current ? root.selectedText : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  elide: Text.ElideRight
                }
                Text {
                  id: combo
                  textFormat: Text.PlainText
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: keyRow.current && root.keysCapture ? strings.t("keys.press")
                    : (keyRow.check.conflict !== "" || keyRow.check.duplicate !== "" ? "! " : "")
                      + (keyRow.check.combo !== "" ? keyRow.check.combo : strings.t("keys.unset"))
                  color: keyRow.current ? root.selectedText : root.foreground
                  opacity: keyRow.check.combo === "" && !(keyRow.current && root.keysCapture) ? 0.5 : 1
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: keyRow.check.conflict !== "" || keyRow.check.duplicate !== ""
                }
                MouseArea {
                  anchors.fill: parent
                  onClicked: { root.keysActivate(keyRow.index); keysScope.forceActiveFocus() }
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              height: root.rowHeight * 2
              topPadding: Style.space(4)
              leftPadding: Style.space(8)
              rightPadding: Style.space(8)
              wrapMode: Text.Wrap
              maximumLineCount: 4
              elide: Text.ElideRight
              text: root.keysNotice
              color: root.foreground
              opacity: 0.7
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Repeater {
              model: [{ id: "save", label: "keys.save" }, { id: "skip", label: "keys.skip" }, { id: "remove", label: "keys.remove" }]
              delegate: Rectangle {
                id: keyButton
                required property int index
                required property var modelData
                readonly property int itemIndex: Logic.KEY_ACTIONS.length + index
                readonly property bool current: itemIndex === root.keysIndex
                visible: modelData.id !== "remove" || root.keysHasBlock
                width: parent.width
                height: visible ? root.rowHeight : 0
                radius: root.cornerRadius
                color: current ? root.selectedBackground : "transparent"
                opacity: root.keysBusy ? 0.5 : 1

                Text {
                  textFormat: Text.PlainText
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t(keyButton.modelData.label)
                  color: keyButton.current ? root.selectedText : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: keyButton.modelData.id === "save"
                }
                MouseArea {
                  anchors.fill: parent
                  onClicked: { root.keysActivate(keyButton.itemIndex); keysScope.forceActiveFocus() }
                }
              }
            }
          }
        }

        Item {
          id: body
          visible: !root.keysMode
          width: parent.width
          height: root.bodyHeight

          // Hint / error / empty message, centred over the whole results area.
          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            width: parent.width - 2 * root.contentMargin
            visible: root.statusText !== ""
            text: root.statusText
            color: root.foreground
            opacity: 0.7
            wrapMode: Text.Wrap
            maximumLineCount: 4
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignHCenter
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
          }

          Row {
            anchors.fill: parent
            spacing: root.contentSpacing
            visible: root.statusText === ""

            ListView {
              id: list
              width: root.listWidth
              height: parent.height
              clip: true
              model: root.suggestions
              boundsBehavior: Flickable.StopAtBounds

              delegate: Item {
                id: entryItem
                required property int index
                required property var modelData
                readonly property bool current: index === root.selectedIndex
                readonly property bool fuzzyHeader: Logic.fuzzyHeaderAt(root.suggestions, index)
                readonly property bool saved: root.vocabSaved[Logic.vocabKey(modelData.word, modelData.lang)] === true

                width: list.width
                height: root.rowHeight + (fuzzyHeader ? didYouMean.implicitHeight + Style.space(4) : 0)

                Text {
                  id: didYouMean
                  textFormat: Text.PlainText
                  visible: entryItem.fuzzyHeader
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.top: parent.top
                  anchors.topMargin: Style.space(2)
                  text: strings.t("didYouMean")
                  color: root.foreground
                  opacity: 0.55
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Rectangle {
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.bottom: parent.bottom
                  height: root.rowHeight
                  radius: root.cornerRadius
                  color: entryItem.current ? root.selectedBackground : "transparent"

                  Text {
                    textFormat: Text.PlainText
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(8)
                    anchors.right: star.visible ? star.left : tag.left
                    anchors.rightMargin: Style.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    text: entryItem.modelData.word
                    color: entryItem.current ? root.selectedText : root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    elide: Text.ElideRight
                  }
                  Text {
                    id: star
                    textFormat: Text.PlainText
                    visible: entryItem.saved
                    anchors.right: tag.left
                    anchors.rightMargin: Style.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "\u2605"
                    color: entryItem.current ? root.selectedText : root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Text {
                    id: tag
                    textFormat: Text.PlainText
                    anchors.right: parent.right
                    anchors.rightMargin: Style.space(8)
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("lang." + entryItem.modelData.lang, entryItem.modelData.lang.toUpperCase())
                    color: entryItem.current ? root.selectedText : root.foreground
                    opacity: 0.6
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  onClicked: {
                    root.selectedIndex = entryItem.index
                    root.runPreview()
                    input.forceActiveFocus()
                  }
                  onDoubleClicked: {
                    root.selectedIndex = entryItem.index
                    root.openFull()
                  }
                }
              }
            }

            Item {
              width: parent.width - root.listWidth - root.contentSpacing
              height: parent.height
              clip: true

              Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                visible: root.previewState === "notfound" || root.previewState === "loading" || root.previewState === "error"
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
                color: root.foreground
                opacity: 0.6
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                text: root.previewState === "loading" ? strings.t("previewLoading")
                  : root.previewState === "notfound" ? strings.t("previewNotFound")
                  : root.errorText(root.previewError)
              }

              Flickable {
                id: previewArea
                anchors.fill: parent
                visible: root.previewState === "ok" && root.preview !== null
                contentWidth: width
                contentHeight: previewColumn.height
                boundsBehavior: Flickable.StopAtBounds

              Column {
                id: previewColumn
                width: previewArea.width
                spacing: Style.space(6)

                Row {
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    id: previewHeadword
                    textFormat: Text.PlainText
                    width: Math.min(implicitWidth, parent.width - (savedTag.visible ? savedTag.width + Style.space(8) : 0) - (playButton.visible ? playButton.width + Style.space(8) : 0))
                    text: root.preview ? root.preview.headword : ""
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.heading
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  Text {
                    id: playButton
                    textFormat: Text.PlainText
                    visible: root.playTarget !== null
                    anchors.verticalCenter: previewHeadword.verticalCenter
                    text: player.playing ? "\u266a " + strings.t("play.playing") : "\u266a"
                    color: root.foreground
                    opacity: player.playing || playMouse.containsMouse ? 1 : 0.6
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    MouseArea {
                      id: playMouse
                      anchors.fill: parent
                      anchors.margins: -Style.space(4)
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.playSelected()
                    }
                  }
                  Text {
                    id: savedTag
                    textFormat: Text.PlainText
                    visible: root.selected !== null && root.vocabSaved[Logic.vocabKey(root.selected.word, root.selected.lang)] === true
                    anchors.verticalCenter: previewHeadword.verticalCenter
                    text: "\u2605 " + strings.t("vocab.saved")
                    color: root.foreground
                    opacity: 0.6
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  visible: text !== ""
                  text: root.preview ? root.preview.ipa : ""
                  color: root.foreground
                  opacity: 0.6
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Repeater {
                  model: root.preview ? root.preview.translations : []
                  delegate: Column {
                    required property var modelData
                    width: parent.width
                    spacing: 0

                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      text: parent.modelData.pos + (parent.modelData.indicator ? "  (" + parent.modelData.indicator + ")" : "")
                      color: root.foreground
                      opacity: 0.55
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                    }
                    Flow {
                      width: parent.width
                      spacing: Style.space(6)
                      Repeater {
                        model: parent.parent.modelData.items
                        delegate: Row {
                          required property var modelData
                          spacing: Style.space(3)
                          Text {
                            textFormat: Text.PlainText
                            text: parent.modelData.word
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.title
                            font.bold: true
                          }
                          Text {
                            textFormat: Text.PlainText
                            visible: parent.modelData.gender !== ""
                            text: parent.modelData.gender
                            color: root.foreground
                            opacity: 0.55
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            font.italic: true
                          }
                        }
                      }
                    }
                  }
                }

                Repeater {
                  model: root.preview ? root.preview.definitions : []
                  delegate: Text {
                    required property var modelData
                    textFormat: Text.PlainText
                    width: parent.width
                    text: modelData.gloss
                    color: root.foreground
                    opacity: 0.8
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  visible: root.preview !== null && root.preview.synonyms.length > 0
                  text: root.preview && root.preview.synonyms.length > 0 ? strings.t("synonyms") + ": " + root.preview.synonyms.join(", ") : ""
                  color: root.foreground
                  opacity: 0.6
                  wrapMode: Text.Wrap
                  maximumLineCount: 2
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }
              }
            }
          }
        }

        Text {
          id: footer
          textFormat: Text.PlainText
          width: parent.width
          text: root.keysMode ? (root.keysCapture ? strings.t("keys.footer.capture")
              : strings.t("keys.footer.edit") + "   " + strings.t("keys.footer.unbind") + "   " + strings.t("keys.footer.default") + "   " + strings.t("keys.footer.back"))
            : root.toast !== "" ? root.toast
            : root.historyMode ? strings.t("footer.open") + "   " + strings.t("footer.save") + "   " + strings.t("footer.forget") + "   " + strings.t("footer.clearAll") + "   " + strings.t("footer.close")
            : strings.t("footer.open") + "   " + strings.t("footer.copy") + (root.playTarget !== null ? "   " + strings.t("footer.play") : "") + "   " + strings.t("footer.save") + "   " + strings.t("footer.keys") + "   " + strings.t("footer.close")
          color: root.foreground
          opacity: root.toast !== "" ? 0.9 : 0.5
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }
      }
    }
  }
}
