import Quickshell.Io
import QtQuick
import "Logic.js" as Logic

// Plays a word's pronunciation: qamus lookup --stdin -l <lang> --say, with the
// word on stdin (never in argv). One playback at a time: play() is ignored
// while one runs. qamus downloads the recording from Wikimedia Commons on the
// first play, caches it and starts the player; this item only runs it, kills it
// after Logic.PLAY_TIMEOUT_MS and reports how it ended. Nothing runs until play().
Item {
  id: root

  property string bin: "qamus"
  readonly property bool playing: proc.running

  // state: "ok" | "none" | "error"; message: first stderr line (bounded, plain text).
  signal finished(string state, string message)

  function play(word, lang) {
    if (proc.running || !word || !lang) return false
    proc.stdinText = word
    proc.stdinEnabled = true
    proc.command = Logic.playCommand(root.bin, lang)
    proc.running = true
    limit.restart()
    return true
  }

  Process {
    id: proc
    property string stdinText: ""
    property int code: -1
    property string errors: ""
    property bool exited: false
    property bool collected: false
    onStarted: {
      proc.exited = false
      proc.collected = false
      proc.errors = ""
      proc.write(proc.stdinText + "\n")
      proc.stdinEnabled = false   // closes stdin: qamus reads the first line
    }
    // Audio goes to the player, not to us; stdout is unused.
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        proc.errors = text
        proc.collected = true
        proc.maybeDone()
      }
    }
    onExited: function(exitCode, exitStatus) {
      limit.stop()
      proc.code = exitStatus === 0 ? exitCode : -1
      proc.exited = true
      proc.maybeDone()
    }
    function maybeDone() {
      if (!proc.exited || !proc.collected) return
      var r = Logic.playResult(proc.code, proc.errors)
      root.finished(r.state, r.message)
    }
  }

  Timer {
    id: limit
    interval: Logic.PLAY_TIMEOUT_MS
    onTriggered: if (proc.running) proc.running = false
  }
}
