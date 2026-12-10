import Quickshell
import Quickshell.Io
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Logic.js" as Logic

// qamus in the bar: a dictionary glyph, dimmed while copy lookup is off.
// Left click toggles the overlay (the same one the keybinding opens). Right
// click opens a card with the copy-lookup and history switches, "Clear
// history" and the last few looked-up words (a click opens the overlay on that
// word). The widget has no lookup logic and starts no timer or process of its
// own: the switches go through PluginSettings (shared with the overlay), the
// overlay is reached through the shell's toggle/summon, and the history file
// is read only after the card has been opened.
BarWidget {
  id: root
  moduleName: "io.github.korex-f.qamus"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string pluginId: "io.github.korex-f.qamus"
  property bool copyLookup: settings.copyLookup
  property bool historyOn: settings.history

  property bool popupOpen: false
  // [{word, lang, at}], newest first, as read from the history file.
  property var recent: []

  readonly property string historyDir: Logic.historyDir(Quickshell.env("XDG_STATE_HOME"), Quickshell.env("HOME"))
  // Saved words (vocabulary.tsv), counted when the card opens.
  property int vocabCount: 0
  property bool vocabExists: false
  readonly property string vocabPath: Logic.vocabularyDir(Quickshell.env("XDG_DATA_HOME"), Quickshell.env("HOME"))
    ? Logic.vocabularyDir(Quickshell.env("XDG_DATA_HOME"), Quickshell.env("HOME")) + "/vocabulary.tsv" : ""
  readonly property color textColor: Commons.Color.popups.text
  readonly property color dimColor: Qt.rgba(textColor.r, textColor.g, textColor.b, textColor.a * 0.6)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  PluginSettings {
    id: settings
    shell: root.bar ? root.bar.shell : null
    pluginId: root.pluginId
  }

  function close() { popupOpen = false }

  function summon(payload) {
    var shell = root.bar ? root.bar.shell : null
    if (shell && typeof shell.summon === "function" && shell.summon(root.pluginId, payload)) return
    if (root.bar) root.bar.run("omarchy-shell shell summon " + root.pluginId + " '" + payload.replace(/'/g, "'\\''") + "'")
  }

  function toggleOverlay() {
    var shell = root.bar ? root.bar.shell : null
    if (shell && typeof shell.toggle === "function" && shell.toggle(root.pluginId, "{}")) return
    if (root.bar) root.bar.run("omarchy-shell shell toggle " + root.pluginId)
  }

  function openWord(word) {
    root.close()
    root.summon(Logic.openPayload(word))
  }

  function clearHistory() {
    root.recent = []
    root.summon(JSON.stringify({ history: "clear" }))
  }

  function openKeys() {
    root.close()
    root.summon(JSON.stringify({ keys: "setup" }))
  }

  function openVocabulary() {
    if (!root.vocabPath) return
    root.close()
    Quickshell.execDetached(["xdg-open", root.vocabPath])
  }

  onPopupOpenChanged: {
    if (popupOpen && root.vocabPath) {
      if (vocabFile.path === "") vocabFile.path = root.vocabPath
      else vocabFile.reload()
    }
    if (!popupOpen || !root.historyDir) return
    if (historyFile.path === "") historyFile.path = root.historyDir + "/shell-history.json"
    else historyFile.reload()
  }

  FileView {
    id: historyFile
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.recent = Logic.recentWords(Logic.parseHistory(String(text() || "")), Logic.RECENT_SHOWN)
    onLoadFailed: root.recent = []
  }

  FileView {
    id: vocabFile
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      root.vocabCount = Logic.parseVocabulary(String(text() || "")).count
      root.vocabExists = true
    }
    onLoadFailed: {
      root.vocabCount = 0
      root.vocabExists = false
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F061D}"
    dimmed: !root.copyLookup
    tooltipText: root.copyLookup ? strings.t("bar.tooltip") : strings.t("bar.tooltipOff")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.popupOpen = !root.popupOpen
      else if (mouseButton === Qt.LeftButton) {
        root.close()
        root.toggleOverlay()
      }
    }
  }

  component MenuRow: Rectangle {
    id: row
    property string label: ""
    property bool dim: false
    signal triggered()
    width: parent ? parent.width : 0
    height: Style.spacing.popupRowHeight
    radius: Style.cornerRadius
    color: rowMouse.containsMouse ? Style.hoverFill : "transparent"

    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.spacing.controlPaddingX
      anchors.rightMargin: Style.spacing.controlPaddingX
      textFormat: Text.PlainText
      text: row.label
      elide: Text.ElideRight
      color: row.dim ? root.dimColor : root.textColor
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: row.triggered()
    }
  }

  component SwitchRow: Item {
    id: sw
    property string label: ""
    property bool checked: false
    signal toggled()
    width: parent ? parent.width : 0
    height: Style.spacing.popupRowHeight + Style.space(4)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: toggle.left
      anchors.leftMargin: Style.spacing.controlPaddingX
      anchors.rightMargin: Style.spacing.controlPaddingX
      textFormat: Text.PlainText
      text: sw.label
      elide: Text.ElideRight
      color: root.textColor
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }

    ToggleSwitch {
      id: toggle
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      anchors.rightMargin: Style.spacing.controlPaddingX
      cursorRing: false
      checked: sw.checked
      onToggled: sw.toggled()
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(240))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(2)

      SwitchRow {
        label: strings.t("bar.copyLookup")
        checked: root.copyLookup
        onToggled: settings.set("copyLookup", !root.copyLookup)
      }

      SwitchRow {
        label: strings.t("bar.history")
        checked: root.historyOn
        onToggled: settings.set("history", !root.historyOn)
      }

      Text {
        visible: root.vocabExists
        height: visible ? implicitHeight + Style.space(6) : 0
        verticalAlignment: Text.AlignVCenter
        leftPadding: Style.spacing.controlPaddingX
        textFormat: Text.PlainText
        text: strings.tn("bar.vocabulary", root.vocabCount).arg(Commons.I18n.formatNumber(root.vocabCount))
        color: root.dimColor
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }

      MenuRow {
        visible: root.vocabExists
        height: visible ? Style.spacing.popupRowHeight : 0
        label: strings.t("bar.vocabularyOpen")
        onTriggered: root.openVocabulary()
      }

      MenuRow {
        label: strings.t("bar.keys")
        onTriggered: root.openKeys()
      }

      MenuRow {
        visible: root.recent.length > 0
        height: visible ? Style.spacing.popupRowHeight : 0
        label: strings.t("bar.clearHistory")
        onTriggered: root.clearHistory()
      }

      Item {
        visible: root.historyOn && root.recent.length > 0
        width: parent.width
        height: visible ? heading.implicitHeight + Style.space(8) : 0

        Text {
          id: heading
          anchors.bottom: parent.bottom
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.controlPaddingX
          textFormat: Text.PlainText
          text: strings.t("history.recent")
          color: root.dimColor
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Repeater {
        model: root.historyOn ? root.recent : []
        delegate: MenuRow {
          required property var modelData
          label: modelData.word
          onTriggered: root.openWord(modelData.word)
        }
      }
    }
  }
}
