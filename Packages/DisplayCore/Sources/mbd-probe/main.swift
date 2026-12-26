import DisplayCore
import Foundation

let version = "0.1.0"

func printHelp() {
    print("""
    mbd-probe \(version) — display debugging utility for MacBetterDisplay

    Usage: mbd-probe <command> [arguments]

    Commands:
      displays                              Table of all displays
      ports                                 Video port hot-plug states (HPD)
      modes <id> [--json]                   All modes of a display
      ddc services                          DCPAVServiceProxy services and matching
      ddc get <id> <vcp>                    Read a VCP feature (hex 0x10 or decimal)
      ddc set <id> <vcp> <value>            Write a VCP feature
      power off <id> --revert-after <sec>   Disable a display via SkyLight, then restore
      power on <id>                         Enable a display
      mirror off <id>                       Remove mirroring from a display
      mirror <id> <source>                  Mirror a display onto source
      brightness get <id>                   DisplayServices brightness (built-in/Apple)
      brightness set <id> <0…1>             Set DisplayServices brightness
      gamma get <id>                        Transfer table stats (software dim check)
      gamma reset                           Restore factory transfer tables
      events                                Print reconfiguration/lid/power events (Ctrl-C)
      keys                                  Print media key events (Ctrl-C, needs Accessibility)

    <id> accepts decimal or hex display ids (0x2).
    """)
}

let arguments = Array(CommandLine.arguments.dropFirst())

guard let command = arguments.first else {
    printHelp()
    exit(2)
}

let rest = Array(arguments.dropFirst())

// Top-level state is MainActor-isolated, so the non-Sendable MainActor services live here.
let system = CGDisplaySystem()
let registry = IORegistryReader()

let status: Int32
switch command {
case "help", "-h", "--help":
    printHelp()
    status = 0
case "displays":
    status = displaysCommand(system: system, registry: registry)
case "ports":
    status = portsCommand(registry: registry)
case "modes":
    status = modesCommand(system: system, arguments: rest)
case "ddc":
    status = ddcCommand(system: system, registry: registry, arguments: rest)
case "power":
    status = powerCommand(system: system, arguments: rest)
case "mirror":
    status = mirrorCommand(system: system, arguments: rest)
case "brightness":
    status = brightnessCommand(arguments: rest)
case "gamma":
    status = gammaCommand(arguments: rest)
case "events":
    status = eventsCommand(registry: registry)
case "keys":
    status = keysCommand()
default:
    FileHandle.standardError.write(Data("mbd-probe: unknown command '\(command)'\n\n".utf8))
    printHelp()
    status = 2
}
exit(status)
