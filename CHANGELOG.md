# Changelog

All notable changes to MacBetterDisplay are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- The built-in display no longer disappears from the app after quitting while the
  displays are asleep: if turning it back on fails, the app now retries once and keeps
  remembering the display, so it can be turned on after the next launch.

## [0.1.0] — 2027-01-01

First public build. Everything below ships in this release.

### Added

- Menu bar app: display inventory, mode (resolution × refresh) switching with a
  Keep/Revert confirmation and automatic timeout revert.
- Arrangement: visual drag-and-drop canvas with edge snapping, overlap push-out
  and main-display selection, applied through configuration transactions.
- Built-in display off via `CGSConfigureDisplayEnabled` (SkyLight, loaded at
  runtime) with the mirror-and-dim fallback, `PowerGuard` ("never zero lit
  displays"), `PowerWatchdog` rescue including a wake safety net, emergency
  reset (launch while holding Option), re-enable on quit.
- DDC/CI brightness, contrast and volume over IOAVService, per-display method
  override (automatic / DDC / system / software gamma), brightness sync with the
  built-in display.
- Profiles: capture, manual apply, auto-apply when the display set changes
  (exact-match only), event rules (lid, power source, wake, app launch),
  import/export, JSON store with migrations and `.bak` recovery.
- Settings window: General / Displays / Arrangement / Profiles / Rules / About
  tabs, display aliases, login-item toggle (requires running from
  `/Applications`, `scripts/install.sh`).
- First-run welcome window; app icon; JSON diagnostics export without serial
  numbers (About tab).

### Known limitations

- No global hotkeys and no LG input switching (cut from this release).
- DDC through some docks and DisplayLink adapters is unreachable; software
  gamma dimming is the fallback and can fight Night Shift / f.lux.
- Main-display promotion is skipped: `CGDisplaySetDisplayMain` does not exist
  on macOS 27.
- Builds are ad-hoc signed; downloaded ZIPs need "Open Anyway" in
  Settings → Privacy & Security (see README).

[Unreleased]: https://github.com/KirylKovaliov/mac-better-display/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/KirylKovaliov/mac-better-display/releases/tag/v0.1.0
