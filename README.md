# MacBetterDisplay

A macOS menu bar utility for external displays: modes, arrangement, profiles with
auto-applying, turning off the built-in display, DDC/CI brightness and volume.
A hobby project aiming to replace the part of BetterDisplay you actually need.

![Status: beta](https://img.shields.io/badge/status-beta-blue) macOS 15+ · Apple Silicon

## Features

- **Profiles** — save the display set, modes, power state and brightness; apply from
  the menu or the settings window.
- **Auto-apply** — profiles switch themselves when you plug displays in (exact
  display-set match only, so nothing applies to the wrong dock); rules fire on lid,
  power-source, wake and app-launch events.
- **Arrangement** — drag display rectangles like in System Settings, with edge
  snapping and overlap protection; apply runs through one configuration transaction.
- **Modes** — resolution × refresh pickers with a Keep/Revert panel: a bad mode
  reverts itself after the timeout.
- **Built-in display off** — one switch (private SkyLight API with a mirror-and-dim
  fallback). A watchdog guarantees you never sit in the dark: at least one display
  always stays lit, including after sleep/wake surprises.
- **DDC/CI** — brightness, contrast and volume for external displays; the built-in
  uses system controls; software gamma as the last resort.
- **Settings window** — General / Displays / Arrangement / Profiles / Rules / About,
  launch at login, display aliases, JSON diagnostics export (without serial numbers).
- **Safety** — emergency reset (launch while holding Option), re-enable on quit,
  gamma restored on quit.

No global hotkeys yet, and no LG input switching — deliberately cut from 0.1.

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

Builds are ad-hoc signed and not notarized. On macOS 15+ right-click → Open no
longer bypasses Gatekeeper: try opening the app once, then allow it in
**System Settings → Privacy & Security → Open Anyway**. Building it yourself is
the recommended path.

To use launch at login, run the installed copy: `scripts/install.sh` puts the app
into `/Applications` (login items register by path), then enable the toggle in
Settings → General.

## Known limitations

- DDC/CI through some docks and DisplayLink adapters is unreachable; software
  gamma dimming is the fallback. Gamma changes conflict with Night Shift / f.lux
  — the last writer wins, and the original tables are restored on quit (after a
  crash they survive until the next display reconfiguration).
- Main-display promotion is skipped: `CGDisplaySetDisplayMain` does not exist on
  macOS 27. Use the Arrangement tab picker; the menu-bar drag stays where the
  system puts it.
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
- [BetterDisplay](https://github.com/waydabber/BetterDisplay) for the idea of
  how good display management can feel.

## License

MIT — see [`LICENSE`](LICENSE).
