import AppKit
import DictateCore

// One binary, several roles:
//   (no arguments)        the menu-bar agent (started at login by launchd)
//   transcribe <audio>    transcribe a file with the same engine (for testing)
//   selftest              load the engine, check it on a known sentence and its isolation
//   doctor                check the installation
//   version

private func usage() {
    print("""
    usage: macaw [doctor | selftest | transcribe <audio file> [options] | version]

    Macaw runs from ~/Applications/Macaw.app and starts at login.
    Press Control+period (or double-tap fn) to dictate, and again to paste. Change the
    shortcut from the menu bar: Change Shortcut….

      doctor        check the installation, permissions and speech engine
      selftest      load the speech engine and check it works on this Mac
                      --engine auto|metal|python
      transcribe    transcribe an audio file on this Mac and print the text
                      --engine auto|metal|python   (default: your settings)
                      --live      play the file in real time through the live-text
                                  path and print each live update
                      --speed N   with --live, play N times faster
      version       print the version
    """)
}

private var agentDelegate: Agent?

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case nil, "agent":
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = Agent()
    agentDelegate = delegate
    app.delegate = delegate
    app.run()
case "transcribe":
    exit(TranscribeCommand.run(Array(arguments.dropFirst())))
case "doctor":
    exit(Doctor.run())
case "selftest":
    exit(SelfTestCommand.run(Array(arguments.dropFirst())))
#if DEBUG
case "hud-preview":
    HUDPreview.run(Array(arguments.dropFirst()))
case "shortcut-preview":
    _ = NSApplication.shared
    ShortcutWindow(actions: .init(pick: { _ in nil }, setFnDoubleTap: { _ in nil }, closed: {}))
        .snapshot(current: .standard, fnDoubleTap: true, to: arguments.dropFirst().first ?? "shortcut.png")
#endif
case "version", "--version", "-v":
    print("\(Product.name) \(Product.version)")
case "help", "--help", "-h":
    usage()
default:
    fputs("Macaw: unknown command \(arguments[0])\n", stderr)
    usage()
    exit(64)
}
