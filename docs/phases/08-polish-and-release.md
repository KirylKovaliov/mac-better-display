# Phase 8. Polish and release

**Goal:** the app is comfortable to use every day and can be published on GitHub.

**Prerequisites:** stage 7.

## Tasks

### 8.1 Launch at login

`SMAppService.mainApp.register()` / `unregister()`; status `.requiresApproval` → a button
opening "Login Items" (`SMAppService.openSystemSettingsLoginItems()`). Read the toggle's
state from `SMAppService.mainApp.status` rather than storing it separately.

`SMAppService.mainApp` registers the app by its current path. A build from DerivedData
will not do for this: `scripts/install.sh` copies the Release build to
`/Applications/MacBetterDisplay.app`, and the launch-at-login toggle is available only
when launched from there (otherwise — a hint in settings).

### 8.2 Onboarding

First launch: a short window — what the app can do, which permissions are needed and why
(Accessibility — only for media keys; notifications — for messages about profile application
errors), and an offer to save the current state as the first profile.

### 8.3 Icons

- App icon (`AppIcon`, all sizes).
- Menu bar icon: SF Symbol `display.2` or a custom template image (`isTemplate`); it changes
  when the built-in display is off (`display` with a slash) — optional.

### 8.4 Diagnostics

"Export Diagnostics" saves a ZIP or JSON: app and macOS version, a snapshot of the
displays **without serial numbers**, availability of the private symbols, DDC service
mapping, DDC capabilities, the last 2 hours of subsystem logs via
`OSLogStore(scope: .currentProcessIdentifier)`.

### 8.5 Reliability

- Audit of every path where the app could quit with a display turned off or a darkened
  gamma: `applicationWillTerminate` restores the gamma and (with `reenableOnQuit`)
  turns the disabled displays back on — rule 7 in `PLAN.md`, task 3.6. After a crash, recovery
  at the next launch remains available.
- Checking for `io_object_t` leaks (Instruments or a counter in a debug build).
- Behavior when each private symbol is missing (a stubbed loader in tests).

### 8.6 Documentation and release

- `README.md`: features with screenshots, requirements, building, known limitations
  (DDC over docks and DisplayLink, Night Shift and gamma, private APIs), acknowledgments.
- `CHANGELOG.md`.
- `scripts/release.sh`: Release build, a ZIP of the `.app` with the version in its name. No notarization.
  In the README, explain launching: on macOS 15+ "right click → Open" no longer bypasses
  Gatekeeper; you need to try opening it, then "System Settings → Privacy & Security → Open Anyway". Or build it
  yourself (the recommended path).
- GitHub Actions (`.github/workflows/ci.yml`): on `macos-latest` — `brew install xcodegen`,
  `xcodegen generate`, `xcodebuild build` without signing (`CODE_SIGNING_ALLOWED=NO`),
  `swift test --package-path Packages/DisplayCore`. If the runner has no Xcode with the
  macOS 15+ SDK, select the version via `sudo xcode-select` in CI (that is acceptable there).
  Hardware is not tested in CI.

## Acceptance criteria

- [ ] **[user]** The app starts at login.
- [ ] CI is green on a clean clone (verifies after merge to `main`).
- [x] The README allows building the project from scratch without reading the
      history (scripts verified locally: generate, test, unsigned Release build).
- [x] The diagnostics export contains no serial numbers (`DiagnosticsTests`:
      serial, alphanumeric serial, UUID and their decimal/hex forms never reach
      the JSON; the settings dump skips `key`-based dictionaries).

Note: README screenshots are pending — the agent has no screen-recording
permission; add them from a user-supplied capture before publishing.

Scope notes (2027-01-01): onboarding lists no permissions (Accessibility would
only be needed for media keys — phase 6 skipped; the app posts no notifications);
the optional menu-bar slash icon is not done (stays `display.2`).
