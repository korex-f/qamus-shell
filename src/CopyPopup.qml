import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Logic.js" as Logic

// Copy lookup: copy a word anywhere and a small card appears under the mouse
// pointer. One `wl-paste --type text --watch bash bin/qamus-clip-read` process
// (running only while the setting is on): wl-paste hands the script each offer's
// content on stdin together with CLIPBOARD_STATE for that same offer, and the
// script prints one bounded JSON line only when the state is "data" (sensitive,
// empty, unknown or missing state is skipped). The line is filtered in
// Logic.js and the word is looked up offline through qamus's stdin (never argv).
// Nothing the clipboard held is ever logged or written anywhere.
// OCR lookup (ocrLookup) reuses the same card: the plugin runs bin/qamus-ocr-lookup,
// whose JSON line passes the same filter, and the card sits under
// the selected region instead of the pointer. It does not depend on the setting.
// The card is a layer-shell surface with no keyboard focus, so the app you
// copied from keeps it. Every command is an argv array.
Item {
  id: root

  property var shell: null
  property string bin: "qamus"
  property string pluginId: ""
  // The full overlay is open: do not pop up over it.
  property bool suspended: false

  // The setting (shell.json entry: "copyLookup": false turns it off).
  readonly property bool lookupEnabled: settings.copyLookup
  readonly property alias entry: settings.entry

  // Card state.
  property bool showing: false
  property bool revealed: false
  property var model: null
  property var origin: ({ x: 0, y: 0 })
  property var monitor: null
  property var pendingPointer: null
  property var lookTarget: null
  // Set while the card belongs to an OCR lookup: the selected region {x, y, w, h}.
  property var ocrRegion: null
  property string ocrWord: ""

  // The user acted on the card for this word (the overlay records it in its history).
  // A card that merely appears records nothing.
  signal looked(string word, string lang)
  // The card appeared (the overlay refreshes the saved words), and the user
  // clicked the star: toggle this note in the vocabulary (no overlay).
  signal shown()
  signal saveRequested(var entry)

  // Saved words as {lang\0word: true}, from the overlay; the note of the shown card.
  property var saved: ({})
  property var cardEntry: null
  readonly property bool cardSaved: cardEntry !== null && saved[Logic.vocabKey(cardEntry.word, cardEntry.lang)] === true

  property string lastWord: ""
  property real lastAt: 0
  property real watchStartedAt: 0

  // bin/qamus-clip-read is wl-paste's per-change command: it gets the offer's
  // content on stdin and CLIPBOARD_STATE for the same offer, skips anything but
  // "data", and prints one bounded JSON line. Fixed script: no clipboard text in argv.
  readonly property string clipScript: Logic.fileUrlPath(Qt.resolvedUrl("../bin/qamus-clip-read"))
  readonly property string ocrScript: Logic.fileUrlPath(Qt.resolvedUrl("../bin/qamus-ocr-lookup"))

  Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  property var readTracker: Logic.createTracker()
  property var lookupTracker: Logic.createTracker()
  property var lookupProc: null
  property var ocrProc: null
  property string ocrMode: "start"
  property string pendingClip: ""
  // The OCR key asked for the overlay with the word instead of a card.
  signal overlayRequested(string query)

  // ------------------------------------------------------------ setting

  // {"popup": "toggle"|"on"|"off"} from a keybind: flip the setting, say so.
  function command(name) {
    var next = Logic.nextCopyLookup(root.lookupEnabled, name)
    root.applySetting(next)
    Quickshell.execDetached(["omarchy-notification-send", "--transient", "-t", "1500", "qamus",
      next ? strings.t("copyLookup.on") : strings.t("copyLookup.off")])
  }

  // Any other setting of this plugin (the Keys view stores keysPrompted).
  function setSetting(key, value) {
    settings.set(key, value)
  }

  function applySetting(on) {
    if (!on) root.reset()
    settings.set("copyLookup", on)
  }

  PluginSettings {
    id: settings
    shell: root.shell
    pluginId: root.pluginId
  }

  // ------------------------------------------------------------ watcher

  Process {
    id: watcher
    // The initial marker (the clipboard as it already is) fires right after start.
    running: root.lookupEnabled
    command: ["setpriv", "--pdeathsig", "TERM", "wl-paste", "--type", "text", "--watch", "bash", root.clipScript]
    onStarted: root.watchStartedAt = Date.now()
    stdout: SplitParser {
      onRead: function(data) { root.clipped(data) }
    }
    onExited: if (root.lookupEnabled) watchRestart.restart()
  }

  Timer {
    id: watchRestart
    interval: 3000
    onTriggered: if (root.lookupEnabled && !watcher.running) watcher.running = true
  }

  // One line per change, only for an offer that wl-paste marked as plain data.
  function clipped(line) {
    if (!root.lookupEnabled || root.suspended) return
    if (Date.now() - root.watchStartedAt < 800) return
    var text = Logic.parseClipLine(line)
    if (!text) return
    root.pendingClip = text
    debounce.restart()
  }

  Timer {
    id: debounce
    interval: Logic.COPY_DEBOUNCE_MS
    onTriggered: root.startLookup()
  }

  // ------------------------------------------------------------ lookup

  function startLookup() {
    var word = Logic.copyCandidate(root.pendingClip)
    root.pendingClip = ""
    if (!root.lookupEnabled || root.suspended) return
    root.ocrRegion = null
    root.killProc(root.lookupProc)
    lookupTracker.cancel()
    if (!word) return
    var now = Date.now()
    if (Logic.isRepeatCopy(root.lastWord, root.lastAt, word, now)) return
    root.lastWord = word
    root.lastAt = now
    var id = readTracker.begin()
    root.pendingPointer = null
    // The pointer is where the word is right now.
    root.spawn("cursor", id, ["hyprctl", "cursorpos", "-j"])
    var lid = lookupTracker.begin()
    root.lookupProc = root.spawn("suggest", lid, [root.bin, "suggest", "--stdin", "--limit", "1", "--json"], word)
  }

  // OCR key: run bin/qamus-ocr-lookup (drag a box; prints one JSON line) and
  // show the card. The script gets no arguments and the text is never in argv.
  function startOcr(mode) {
    if (root.ocrProc && root.ocrProc.running) return
    root.ocrMode = mode
    root.ocrProc = root.spawn("ocr", 0, ["bash", root.ocrScript])
  }

  // OCR key: text recognised in a region (global logical pixels). An explicit
  // action, so it ignores the copy-lookup setting. Nothing is recorded.
  function ocrLookup(text, region) {
    if (!region) return
    root.reset()
    var word = Logic.ocrCandidate(text)
    if (!word) {
      root.notify(strings.t("ocr.none"))
      return
    }
    root.ocrRegion = region
    root.ocrWord = word
    root.pendingPointer = { x: region.x + region.w / 2, y: region.y + region.h / 2 }
    var id = lookupTracker.begin()
    root.lookupProc = root.spawn("suggest", id, [root.bin, "suggest", "--stdin", "--limit", "1", "--json"], word)
  }

  // Not a dictionary word: say so, with the first fuzzy suggestion when qamus has one.
  function ocrMiss(parsed) {
    var near = ""
    if (parsed && parsed.state === "ok" && parsed.suggestions.length && parsed.suggestions[0].matched === "fuzzy")
      near = parsed.suggestions[0].word
    var word = root.ocrWord
    root.ocrRegion = null
    root.notify(near ? strings.t("ocr.didYouMean").arg(word).arg(near) : strings.t("ocr.notFound").arg(word))
  }

  function notify(message) {
    Quickshell.execDetached(["omarchy-notification-send", "--transient", "-t", "2500", "qamus", message])
  }

  function killProc(proc) {
    if (proc && proc.running) proc.running = false
  }

  // stdin: text written to the process's stdin (then closed), never put in argv.
  function spawn(kind, id, argv, stdin) {
    var proc = procComponent.createObject(root, { kind: kind, reqId: id, command: argv, stdinText: stdin || "" })
    proc.running = true
    return proc
  }

  function finished(kind, id, code, output) {
    if (kind === "poll") {
      pollBusy = false
      if (!root.showing || root.ocrRegion) return
      var now = Logic.parseCursor(output)
      if (now && !root.cardHovered && Logic.pointerLeft(root.origin, now, root.placement, root.monitor)) root.hide()
      return
    }
    if (kind === "cursor") {
      if (readTracker.isCurrent(id)) root.pendingPointer = Logic.parseCursor(output)
      return
    }
    if (kind === "ocr") {
      var shot = code === 0 ? Logic.parseOcrLine(output) : null
      if (!shot) return
      if (root.ocrMode === "overlay") {
        var query = Logic.ocrCandidate(shot.text)
        if (query) root.overlayRequested(query)
        else root.notify(strings.t("ocr.none"))
        return
      }
      root.ocrLookup(shot.text, shot.region)
      return
    }
    if (!lookupTracker.isCurrent(id)) return
    if (kind === "suggest") {
      var parsedSuggestions = Logic.parseSuggestions(output, code)
      var target = Logic.copyTarget(parsedSuggestions)
      if (!target) {
        if (root.ocrRegion) root.ocrMiss(parsedSuggestions)
        return
      }
      root.lookTarget = target
      root.lookupProc = root.spawn("preview", id, [root.bin, "lookup", "--stdin", "-l", target.lang, "--offline", "--json"], target.word)
    } else if (kind === "preview") {
      var parsed = Logic.parsePreview(output, code)
      var card = parsed.state === "ok" ? Logic.popupModel(parsed.view) : null
      if (!card || !root.pendingPointer) {
        if (root.ocrRegion) root.ocrMiss(null)
        return
      }
      root.model = card
      root.cardEntry = root.lookTarget ? Logic.vocabEntry(parsed.view, root.lookTarget.word, root.lookTarget.lang) : null
      root.origin = root.pendingPointer
      root.spawn("monitors", id, ["hyprctl", "monitors", "-j"])
    } else if (kind === "monitors") {
      var mon = Logic.monitorAt(Logic.parseMonitors(output), root.origin)
      if (mon && root.model) root.show(mon)
    }
  }

  // ------------------------------------------------------------ card

  property bool pollBusy: false

  function show(mon) {
    root.monitor = mon
    root.revealed = false
    root.showing = true
    hideTimer.restart()
    root.shown()
    Qt.callLater(function() { root.revealed = root.showing })
  }

  function hide() {
    root.showing = false
    root.revealed = false
    hideTimer.stop()
  }

  // Disabled or reset: no card, nothing in flight.
  function reset() {
    debounce.stop()
    readTracker.cancel()
    lookupTracker.cancel()
    root.pendingClip = ""
    root.killProc(root.lookupProc)
    root.ocrRegion = null
    root.hide()
  }

  onSuspendedChanged: if (suspended) root.reset()

  // The star: record the word (the user acted on it) and toggle it in the vocabulary.
  function toggleSaved() {
    if (!root.cardEntry) return
    root.looked(root.cardEntry.word, root.cardEntry.lang)
    root.saveRequested(root.cardEntry)
    hideTimer.restart()
  }

  function openFull() {
    var word = root.model ? root.model.headword : ""
    root.hide()
    if (word && root.shell && typeof root.shell.summon === "function")
      root.shell.summon(root.pluginId, JSON.stringify({ query: word }))
  }

  // The note button: play the word's recording (qamus 0.1.8 --say). It does
  // not open the overlay; the card stays while the sound plays.
  readonly property bool canPlay: root.model !== null && root.model.audio === true && root.lookTarget !== null

  Player {
    id: player
    bin: root.bin
    onFinished: function(state, message) {
      if (state === "none") root.notify(strings.t("play.none"))
      else if (state === "error") root.notify(message ? strings.t("play.failed").arg(message) : strings.t("play.error"))
    }
  }

  function playWord() {
    if (!root.canPlay || player.playing) return
    hideTimer.restart()
    player.play(root.lookTarget.word, root.lookTarget.lang)
  }

  Timer {
    id: hideTimer
    interval: Logic.POPUP_SHOW_MS
    onTriggered: root.hide()
  }

  // Only while the card shows.
  Timer {
    id: pollTimer
    interval: 250
    repeat: true
    running: root.showing && !root.ocrRegion
    onTriggered: {
      if (root.pollBusy) return
      root.pollBusy = true
      root.spawn("poll", 0, ["hyprctl", "cursorpos", "-j"])
    }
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

  readonly property var targetScreen: {
    if (!monitor) return null
    for (var i = 0; i < Quickshell.screens.length; i++)
      if (Quickshell.screens[i].name === monitor.name) return Quickshell.screens[i]
    return null
  }

  // The pointer is on the card (or one of its buttons): the card stays open
  // and its timer waits until the pointer leaves.
  readonly property bool cardHovered: cardMouse.containsMouse || starMouse.containsMouse || playMouse.containsMouse
  onCardHoveredChanged: if (root.showing) { if (cardHovered) hideTimer.stop(); else hideTimer.restart() }

  readonly property int cardWidth: Style.space(Logic.POPUP_WIDTH)
  readonly property int cardHeight: content.implicitHeight + Style.spacing.panelPadding * 2
  readonly property var placement: monitor
    ? (ocrRegion ? Logic.placeBelowRect(ocrRegion, monitor, { width: cardWidth, height: cardHeight })
                 : Logic.placePopup(origin, monitor, { width: cardWidth, height: cardHeight }))
    : { x: 0, y: 0, width: cardWidth, height: cardHeight }

  PanelWindow {
    id: popup
    visible: root.showing && root.targetScreen !== null
    screen: root.targetScreen
    anchors { top: true; left: true }
    margins { left: root.placement.x; top: root.placement.y }
    implicitWidth: root.placement.width
    implicitHeight: root.placement.height
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-qamus-popup"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    BorderSurface {
      id: card
      anchors.fill: parent
      radius: Style.cornerRadius
      color: Commons.Color.menu.background
      borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(2)))
      padding: Style.spacing.panelPadding
      opacity: root.revealed ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(150); easing.type: Easing.OutCubic } }

      MouseArea {
        id: cardMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.openFull()
      }

      Item {
        id: starTarget
        z: 1
        visible: root.cardEntry !== null
        width: Style.space(26)
        height: Style.space(26)
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: card.contentRightInset
        anchors.topMargin: card.contentTopInset

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: root.cardSaved ? "\u2605" : "\u2606"
          color: Commons.Color.menu.text
          opacity: root.cardSaved || starMouse.containsMouse ? 1 : 0.6
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.heading
        }
        MouseArea {
          id: starMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.toggleSaved()
        }
      }

      Item {
        id: playTarget
        z: 1
        visible: root.canPlay
        width: playLabel.implicitWidth + Style.space(10)
        height: Style.space(26)
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: card.contentRightInset + (starTarget.visible ? starTarget.width : 0)
        anchors.topMargin: card.contentTopInset

        Text {
          id: playLabel
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: player.playing ? "\u266a " + strings.t("play.playing") : "\u266a"
          color: Commons.Color.menu.text
          opacity: player.playing || playMouse.containsMouse ? 1 : 0.6
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.heading
        }
        MouseArea {
          id: playMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.playWord()
        }
      }

      Column {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: card.contentLeftInset
        anchors.rightMargin: card.contentRightInset + Style.space(26) + (playTarget.visible ? playTarget.width : 0)
        anchors.topMargin: card.contentTopInset
        spacing: Style.space(4)

        Row {
          width: parent.width
          spacing: Style.space(8)
          Text {
            id: headword
            textFormat: Text.PlainText
            text: root.model ? root.model.headword : ""
            color: Commons.Color.menu.text
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.heading
            font.bold: true
            elide: Text.ElideRight
            width: Math.min(implicitWidth, content.width)
          }
          Text {
            textFormat: Text.PlainText
            visible: text !== ""
            text: root.model ? root.model.ipa : ""
            color: Commons.Color.menu.text
            opacity: 0.6
            anchors.verticalCenter: headword.verticalCenter
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
            width: Math.max(0, content.width - headword.width - Style.space(8))
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          visible: text !== ""
          text: root.model ? root.model.pos + (root.model.indicator ? "  (" + root.model.indicator + ")" : "") : ""
          color: Commons.Color.menu.text
          opacity: 0.55
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }

        Flow {
          width: parent.width
          spacing: Style.space(6)
          Repeater {
            model: root.model ? root.model.items : []
            delegate: Row {
              required property var modelData
              spacing: Style.space(3)
              Text {
                textFormat: Text.PlainText
                text: parent.modelData.word
                color: Commons.Color.menu.text
                font.family: Style.font.menuFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }
              Text {
                textFormat: Text.PlainText
                visible: parent.modelData.gender !== ""
                text: parent.modelData.gender
                color: Commons.Color.menu.text
                opacity: 0.55
                font.family: Style.font.menuFamily
                font.pixelSize: Style.font.bodySmall
                font.italic: true
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          visible: text !== ""
          text: root.model ? root.model.definition : ""
          color: Commons.Color.menu.text
          opacity: 0.8
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
