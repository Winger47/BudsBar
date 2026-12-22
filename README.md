# BudsBar

Control Motorola Moto Buds from your Mac's menu bar. Motorola has apps for Android and
iPhone, but not for the Mac.

Unofficial project, not affiliated with or endorsed by Motorola.

<img src="docs/panel.png" width="320" alt="BudsBar panel showing battery levels, listening time left, noise control and sound settings">

## What it does

- Battery level for each bud and the case, with low-battery alerts
- Noise control: off, noise cancelling, transparency, also with Control + Option + N in any app
- Sound: 10-band equalizer, ready-made presets, and the presets built into the buds
- Volume boost, game mode, in-ear detection
- Battery saver that turns off the costly settings and restores them later
- Listening time left, learned from how fast your own buds drain
- Battery health per bud, to spot one that is wearing out
- Setting suggestions from the AI model built into macOS, which runs on your Mac

The menu bar icon appears when the earbuds connect and disappears when they disconnect.

## Which earbuds work

| Model | Status |
|---|---|
| Moto Buds+ | Tested: battery, noise control, equalizer. Other switches are less tested. |
| Moto Buds, Moto Buds 2 | Untested here. Other projects report the same protocol. |
| Other Motorola models | Unknown. Run the read-only check below. |
| Other brands | Not supported. Each brand uses its own commands. |

## Install

You need macOS 13 or later and Apple's command line tools (`xcode-select --install`).
Full Xcode is not needed.

    git clone https://github.com/Winger47/BudsBar.git
    cd BudsBar

Connect the earbuds in Bluetooth settings, then check that they are supported.
This only reads and changes nothing:

    swift run budsctl probe

If you see battery levels, build and install the app:

    ./scripts/make-app.sh
    ditto BudsBar.app /Applications/BudsBar.app
    open /Applications/BudsBar.app

To have it ready after every restart, open **Settings** in the panel and turn on
**Start BudsBar at login**. It stays in the background until your earbuds connect.

Allow Bluetooth when macOS asks. AI suggestions need macOS 26 with Apple Intelligence
turned on; without it, BudsBar uses simple keyword rules.

## Command line

    swift run budsctl status
    swift run budsctl noise on
    swift run budsctl eq bass
    swift run budsctl selftest     # checks the protocol code, no earbuds needed

## How it works

The buds offer a Bluetooth serial channel (RFCOMM) that accepts small binary messages.

| Folder | Job |
|---|---|
| `Sources/BudsCore` | Messages, parsing, state, battery analysis. No Bluetooth or UI. |
| `Sources/BudsLink` | Bluetooth connection and audio activity. |
| `Sources/budsctl` | Command-line tool and self-test. |
| `Sources/BudsBar` | The menu bar app. |

Two problems that took real work:

- **macOS can stall the first attempt to open a channel** without reporting an error.
  Retrying works, but closing the stalled attempt can break the retry, so it is left open.
- **Saving an equalizer is not the same as using it.** The buds store the new values
  silently until the custom preset is selected with a separate command.

## Limits

- Battery health is worked out from drain, not read from the battery. Loud volume or
  many calls can look like wear, and listening on your phone is not counted.
- Firmware updates are left out on purpose, because a bad write could break the earbuds.
- You use this at your own risk.

## Reporting a problem

Please include your model, your macOS version and the output of `swift run budsctl probe`.
The tool hides serial numbers and addresses, but look through the output before posting it.

## Credits

- [MotoBudsDesktopUtility](https://github.com/ThisWasAryan/MotoBudsDesktopUtility) by
  ThisWasAryan worked out the protocol (GPL-3.0).
- [mxskeen's fork](https://github.com/mxskeen/MotoBudsDesktopUtility) documented the
  Moto Buds 2 channel.

BudsBar is a separate implementation in Swift.

## Licence

[GPL-3.0](LICENSE)
