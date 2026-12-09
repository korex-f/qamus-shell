import Quickshell
import Quickshell.Io
import QtQuick
import "Logic.js" as Logic

// This plugin's settings from shell.json (the copy-lookup and history
// switches), shared by the overlay and the bar widget. It reads the file once
// and again when it changes (an inotify watch, no timer, no process), and
// saves through the shell's updateEntryInline, which writes to the bar layout
// entry when the widget is on the bar and to the plugins[] entry otherwise.
// The parsing lives in Logic.js.
Item {
  id: root

  property var shell: null
  property string pluginId: ""

  // The settings as stored (without the id).
  property var entry: ({})
  readonly property bool copyLookup: Logic.copyLookupEnabled(entry)
  readonly property bool history: Logic.historyEnabled(entry)

  readonly property string shellJson: Quickshell.env("HOME") + "/.config/omarchy/shell.json"

  function set(key, value) {
    root.entry = Logic.withSetting(root.entry, key, value)
    if (!(root.shell && typeof root.shell.updateEntryInline === "function"
          && root.shell.updateEntryInline(root.pluginId, root.entry)))
      console.warn("qamus: could not save the " + key + " setting")
  }

  function parse() {
    var raw = ""
    try { raw = String(file.text() || "") } catch (e) { raw = "" }
    if (raw.length === 0) return
    root.entry = Logic.pluginEntry(raw, root.pluginId)
  }

  FileView {
    id: file
    path: root.shellJson
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.parse()
  }
}
