<p align="center">
  <img src="assets/icon-1024.png" width="160" alt="LidAwake icon">
</p>

<h1 align="center">LidAwake for macOS</h1>

<p align="center">
  <b>Keep your MacBook awake with the lid closed.</b>
</p>

<p align="center">
  An open-source clamshell utility with automatic heat protection for Claude Code, Codex, builds, and remote work.
</p>

<p align="center">
  <a href="https://github.com/sombolian/lidawake-mac/releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/sombolian/lidawake-mac?label=download&color=f08a4b"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-3d3f9e">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-native-1a1c45">
  <a href="LICENSE"><img alt="MIT" src="https://img.shields.io/badge/license-MIT-lightgrey"></a>
</p>

<p align="center">
  <img src="assets/menu.png" width="720" alt="LidAwake menu bar icon with its menu open, showing CPU and battery temperatures">
</p>

---

LidAwake is a macOS menu bar app that lets you close your MacBook and keep local tasks running. Click the menu bar icon before you close the lid to keep an AI coding session, terminal command, download, render, or SSH session going. Click it again to restore normal sleep.

LidAwake monitors your Mac’s temperature and pauses when it gets too hot, even if the lid is already shut. After the Mac wakes and stays cool, LidAwake can turn itself back on.

## Menu bar icon

<p align="center">
  <img src="assets/states.png" width="620" alt="Three icon states: a laptop with a sun means stays awake, with a moon means sleeps normally, with a flame means paused for heat">
</p>

- **Click** the icon to switch between staying awake and sleeping normally.
- **Right-click** (or <kbd>Control</kbd>-click) to see temperatures and change settings: Heat Protection, Heat Limit, Keep Screen On While Awake and Open at Login.

## Features

**One-click switch.** Turn lid-closed sleep on or off from the menu bar. After a one-time setup, it never asks for your password again.

**Prevents idle sleep too.** While LidAwake is on, your Mac also won't sleep from inactivity, the same as running `caffeinate`. The screen stays on as well, unless you turn off *Keep Screen On While Awake*.

**Heat Protection.** On by default and can be turned off from the menu. LidAwake pauses when any of these happens:

- The CPU stays above your Heat Limit: Strict (80 °C), Cautious (90 °C), Recommended (100 °C) or Maximum (110 °C).
- The battery reaches 45 °C, the main risk in a closed bag.
- macOS reports a high system temperature.

**Sleeps with the lid closed.** If the lid is already shut when LidAwake pauses, it puts your Mac to sleep right away. You don't need to open and close the lid.

**Turns back on automatically.** After your Mac has stayed cool for a minute, LidAwake turns itself back on. If it overheats more than three times in an hour, it stays off until you turn it on yourself.

**No false alarms.** Heat has to stay above the limit for 30 seconds, so short bursts of heavy work don't trigger it.

**Notifications and a log.** You're notified when LidAwake pauses and when it comes back on. Each event is also written to `~/Library/Logs/LidAwake.log`.

**Lightweight.** A single Swift file with no dependencies, no network access and no analytics.

## Install

### One line (recommended)

Paste this into Terminal. It downloads the latest release into `/Applications` and opens it:

```bash
curl -fsSL https://raw.githubusercontent.com/sombolian/lidawake-mac/main/install.sh | bash
```

### Download manually

1. Grab **LidAwake.zip** from the [latest release](https://github.com/sombolian/lidawake-mac/releases/latest) and unzip it.
2. Drag **LidAwake.app** into **Applications**.
3. Open it. LidAwake is signed locally but not notarized by Apple, which requires a paid developer account, so macOS shows **"LidAwake" Not Opened**. Click **Done**, then either:
   - open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the LidAwake message, or
   - run this once in Terminal:

     ```bash
     xattr -dr com.apple.quarantine /Applications/LidAwake.app
     ```

### Build from source

You need macOS 14 or newer and Apple's Command Line Tools (`xcode-select --install`). Full Xcode is **not** required.

```bash
git clone https://github.com/sombolian/lidawake-mac.git
cd lidawake-mac
./build.sh
```

`build.sh` draws the icon, compiles the app, signs it locally, installs it to `/Applications/LidAwake.app` and launches it.

## First run: the one-time password

Changing lid-close sleep (`pmset disablesleep`) needs admin rights. The first time you flip the switch, LidAwake explains this and shows the normal macOS password prompt **once**. It then installs this single rule at `/etc/sudoers.d/lidawake`:

```
<you> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

That allows exactly those two commands without a password, and nothing else. It's what lets the toggle feel instant and lets the heat cutoff act while you're away. The rule is checked with `visudo` before it's installed.

LidAwake also adds itself to **Open at Login** on first launch, because the heat cutoff only protects you while the app is running. You can turn that off in the right-click menu.

## How the heat check works

Every 5 seconds LidAwake reads the Mac's own temperature sensors (the same ones tools like *Stats* use, no root needed) and checks:

| Check | Default limit | Configurable |
| --- | --- | --- |
| Hottest CPU sensor | Recommended, 250% of normal (100 °C) | Strict 200%, Cautious 225%, Recommended 250%, Maximum 275% |
| Battery | 45 °C | In code (`batteryLimit`) |
| macOS thermal state | High or Critical | No |

"Normal" (100%) means 40 °C, where an Apple Silicon CPU sits at rest. For reference, measured on an M5 MacBook:

| Situation | Hottest CPU sensor | % of normal |
| --- | --- | --- |
| Resting | ~38 °C | ~95% |
| Everyday apps (browser, chat, editor) | ~60 °C | ~150% |
| 15 s of heavy work on 4 cores, fans still off | ~73 °C and rising | ~180% |
| Apple Silicon's own throttling point | ~100–110 °C | 250–275% |

That's why 250% is the recommended limit. Apple Silicon is designed to run at that temperature, so LidAwake only pauses for heat your Mac can't get rid of on its own, such as a closed laptop working hard in a bag. Choose Strict if you'd rather be cautious and don't mind it pausing during heavy work.

If any check stays over its limit for 30 seconds while LidAwake is on, LidAwake:

1. Pauses and stops preventing sleep.
2. Sends a notification and shows the flame icon in the menu bar.
3. Puts your Mac to sleep if the lid is closed.
4. Turns back on after your Mac has been cool for a minute, and lets you know. To prevent this, choose *Keep LidAwake Off* in the menu.

## Uninstall

1. Right-click the icon → turn off **Open at Login** → **Quit LidAwake**.
2. Then run:

```bash
sudo pmset -a disablesleep 0
sudo rm /etc/sudoers.d/lidawake
rm -rf /Applications/LidAwake.app
```

## How it's built

- **`LidAwake.swift`** is the whole app, under 400 lines of AppKit. `NSStatusItem` for the icon, `pmset` for the switch, the private-but-stable `IOHIDEventSystemClient` API (loaded with `dlsym`) for temperatures, `ProcessInfo.thermalState` for the system's own heat level, `IOPMAssertion` for the caffeinate-style idle/screen hold, `SMAppService` for the login item.
- **`MakeIcon.swift`** draws the app icon in code, so there are no design files to maintain.
- **`build.sh`** builds both, packages the `.app` and installs it.

## Frequently asked questions

### Can I close my MacBook while Claude Code or Codex is running?

Yes. Turn on LidAwake before closing the lid to keep local Claude Code or Codex sessions running. The same switch works for terminal builds, downloads, and SSH sessions.

### Does LidAwake work without an external monitor or charger?

Yes. LidAwake can keep the MacBook awake with the lid closed and no external display connected. It works while plugged in and on battery.

### Is LidAwake the same as `caffeinate`?

`caffeinate -i` prevents idle sleep. LidAwake also uses macOS’s `pmset disablesleep` setting to prevent sleep when you close the lid.

## Good to know

- Temperature sensors are read on **Apple Silicon**. On Intel Macs the toggle works, but the cutoff falls back to macOS's thermal state only.
- A closed laptop sheds heat less well than an open one. Keep it on a hard surface where you can, and don't rely on any app as your only protection in a sealed bag.
- The caffeinate-style hold lasts only while LidAwake is running; quitting the app releases it. The lid setting itself stays as you left it.

## License

[MIT](LICENSE)
