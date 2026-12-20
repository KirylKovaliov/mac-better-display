import Foundation

let version = "0.1.0"

func printHelp() {
    print("""
    mbd-probe \(version) — display debugging utility for MacBetterDisplay

    Usage: mbd-probe <command>

    Commands:
      help    Show this help

    Debug commands (displays, modes, ddc, power, brightness, events, keys)
    arrive with phase 1, see docs/phases/01-inventory-and-spikes.md.
    """)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case nil, "help", "-h", "--help":
    printHelp()
default:
    FileHandle.standardError.write(Data("mbd-probe: unknown command '\(arguments[0])'\n\n".utf8))
    printHelp()
    exit(2)
}
