# MacBetterDisplay

A macOS menu bar app for working with external displays. Its main job is turning off
the built-in MacBook screen while external monitors are connected. It also switches
modes, arranges displays, saves profiles and controls monitor brightness and volume.

![Status: beta](https://img.shields.io/badge/status-beta-blue) macOS 15+ · Apple Silicon · MIT

![Menu bar panel: two external monitors on, the built-in display off](docs/images/menu.png)

## About

This is a small analog of [BetterDisplay](https://betterdisplay.pro/), built for my own
needs as an experiment. I use it myself. The problem I wanted to solve: when I work
with external monitors, I need the built-in display to be off.

It is also a pet project to find out what it takes to build an app this way from start
to finish:

- **Design:** Opus 5.5. The decisions and architecture are in
  [`docs/PLAN.md`](docs/PLAN.md), with one document per phase in
  [`docs/phases/`](docs/phases/).
- **Implementation:** Qwen-3.8-Flash running on a Strix Halo machine.
- **Time:** 2.5 weeks including tests, working on it whenever I had a spare minute.

MacBetterDisplay is not affiliated with BetterDisplay and covers only a small part of
what it does. If you need a complete, supported product, use BetterDisplay.

## Features

### Turning displays off

- Turn off the built-in display, or any other one, from the menu, and turn it back on
  there. If you do not confirm within 15 seconds, the display comes back.
- The last lit display cannot be turned off. If you unplug the external monitors while
  the built-in screen is off, it comes back on by itself, including after sleep.
- Two methods: a private macOS call that really disconnects the display, and a fallback
  that mirrors it and dims it to zero. The app picks one automatically, or you choose.
- Displays you turned off stay off after wake and come back when you quit the app. Both
  behaviors can be changed in the settings.

### Resolution and refresh rate

- Pick a resolution and refresh rate for each display. HiDPI, native and recommended
  modes are marked; rarely used modes are behind "Show All Modes".
- Every change asks "Keep" or "Revert" and reverts by itself after 15 seconds, so a mode
  the monitor cannot show does not leave you stuck.

### Brightness and volume

- A brightness slider for each display, plus one for all displays at once.
- Volume and mute for monitors that support them over DDC/CI.
- External monitors are controlled over DDC/CI, the built-in display through macOS, and
  displays without DDC by software dimming. You can override the method per display and
  test the DDC connection.
- External displays can follow the built-in brightness, each keeping its own offset.

![Displays tab: name, brightness control method and details of a monitor](docs/images/displays.png)

### Arrangement

- Drag displays on a canvas, as in System Settings. Edges snap, and displays cannot
  overlap.
- Apply the layout right away or save it as a profile.

![Arrangement tab with two external monitors side by side](docs/images/arrangement.png)

### Profiles

- A profile stores which displays are on, their modes, positions, mirroring, brightness
  and volume. Anything you leave at "Don't change" is not touched.
- Save the current state as a profile, then apply it from the menu or the settings.
  Changes to the displays wait for "Keep" and otherwise revert; the timeout is adjustable.
- Profiles marked "Auto" apply when you connect or disconnect displays, but only if the
  connected set matches the profile exactly.

### Rules

- Apply a profile on an event: the display set changed, lid opened or closed, switched
  to power or battery, wake, app launch.
- A rule can depend on which displays are connected or absent.

### Everything else

- **Emergency reset:** turns all displays back on and moves a display stuck on an
  unusable mode to its default one. Use the menu, or hold Option while launching the app.
- **Display names:** give each monitor your own name.
- **Launch at login.**
- **Diagnostics:** export a JSON report without serial numbers.
- **Languages:** English and Russian.

![General tab: startup, brightness sync and confirmation settings](docs/images/general.png)

### Not implemented

- Global hotkeys and brightness or volume keys for external monitors.
- Switching monitor inputs.
- Virtual displays, custom HiDPI scaling, XDR/HDR upscaling, screen rotation and
  Intel Macs are out of scope.

## Requirements

- Apple Silicon, macOS 15 or newer (developed and tested on 26/27).
- Xcode (current development version: 27.3) — Command Line Tools alone cannot
  build the app.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

## Build and run

```bash
git clone https://github.com/KirylKovaliov/mac-better-display
cd mac-better-display
scripts/run.sh                 # generates the project, builds Debug, launches
```

Other entry points:

```bash
scripts/generate.sh            # (re)generate MacBetterDisplay.xcodeproj
scripts/build.sh [Debug|Release]
scripts/test.sh                # DisplayCore unit tests
scripts/install.sh             # Release build → /Applications (needed for login item)
scripts/release.sh             # Release build → dist/MacBetterDisplay-<version>.zip
```

Signing defaults to ad-hoc. For Personal Team signing, copy
`Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your Team ID.

If `xcode-select` points at the Command Line Tools, the scripts still work — they
set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` themselves.

## Running a downloaded build

Download the ZIP from [Releases](https://github.com/KirylKovaliov/mac-better-display/releases),
unzip it and move the app to `/Applications`.

Builds are ad-hoc signed and not notarized. On macOS 15+ right-click → Open no
longer bypasses Gatekeeper: try opening the app once, then allow it in
**System Settings → Privacy & Security → Open Anyway**. Building it yourself is
the recommended path.

Launch at login works only from `/Applications`, because login items register by path.
If you build from source, `scripts/install.sh` puts the app there. Then enable the
toggle in Settings → General.

## Known limitations

- DDC/CI through some docks and DisplayLink adapters is unreachable; software
  gamma dimming is the fallback. Gamma changes conflict with Night Shift / f.lux
  — the last writer wins, and the original tables are restored on quit (after a
  crash they survive until the next display reconfiguration).
- Choosing another main display has no effect on macOS 27: the system call for it no
  longer exists, so the app skips that step.
- Private APIs (SkyLight, DisplayServices, CoreDisplay, IOAVService) are loaded
  at runtime; a missing symbol disables the feature instead of crashing, but an
  OS update can change behavior. See [`docs/reference/private-apis.md`](docs/reference/private-apis.md).
- Two displays of the same model without serial numbers are told apart by the
  port only.

## Documentation

- [`docs/PLAN.md`](docs/PLAN.md) — decisions, architecture, phase order.
- [`docs/reference/`](docs/reference/) — hardware notes, private APIs, data model.
- [`CHANGELOG.md`](CHANGELOG.md).

## Acknowledgments

- [MonitorControl](https://github.com/MonitorControl/MonitorControl) and
  [m1ddc](https://github.com/waydabber/m1ddc) (both MIT) mapped the private
  display APIs this project builds on — no source is copied, see
  [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
- [BetterDisplay](https://github.com/waydabber/BetterDisplay), the app that inspired
  this one.

## License

MIT — see [`LICENSE`](LICENSE).
