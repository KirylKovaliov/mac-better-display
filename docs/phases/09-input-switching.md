# Phase 9. Input switching (low priority)

**Goal:** switch the monitor input (USB-C, HDMI, DisplayPort) from the menu and via a hotkey.
The user does not need this right now; we do it last.

**Prerequisites:** stages 4 and 6.

## What is known

- Standard MCCS: VCP `0x60`, values `0x0F` DP1, `0x10` DP2, `0x11` HDMI1, `0x12` HDMI2,
  sometimes `0x1B` USB-C. Many LGs do not respond to writing `0x60`, or reading returns
  garbage.
- LG uses the vendor code `0xF4`, and, according to community data, with source address
  `0x50` instead of `0x51` (in m1ddc this is the command for LG — check against the sources). Reported
  values: `0x90` HDMI1, `0x91` HDMI2, `0xD0` DisplayPort, `0xD1` USB-C. Not confirmed
  on the user's monitors.
- After switching, the monitor disappears for this Mac (this is normal): the inventory
  will fire and, possibly, an auto-profile. The input cannot be switched back from this
  Mac (the monitor shows a different source and over DDC often does not respond via this port).

## Tasks

1. Recon via `mbd-probe ddc get <id> 0x60` and the experimental command
   `mbd-probe ddc set-raw <id> --source 0x50 0xF4 <value>`; find working values for
   both LGs and record them in `hardware.md`.
2. `InputSource` in DisplayCore: the list of a monitor's inputs, the method (`standard0x60` / `lgF4`),
   values. A table of known models (vendor:product → method and values) + manual
   configuration in the "Displays" tab.
3. Menu: an "Input" submenu in the display section (only if inputs are configured), with a warning
   when choosing an input other than the current one: "the monitor will switch to another source".
4. Hotkeys: `KeyboardShortcuts.Name.input(identity.key, input)` — dynamic, created for
   configured inputs.
5. Extend `DDCPacket` with building a packet with an arbitrary source address (`0x50`) and
   its matching checksum.

## Tests

- `0xF4` packets with address `0x50`: the checksum.
- Method selection from the model table and manual configuration.

## Acceptance criteria

- [ ] **[user]** The selected input is activated on the monitor from the menu and via a hotkey.
- [ ] For monitors without configured inputs the item is not shown.
