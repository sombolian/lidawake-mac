<p align="center">
  <img src="assets/icon-1024.png" width="160" alt="LidAwake icon">
</p>

<h1 align="center">LidAwake</h1>

<p align="center">
  Close your MacBook lid. Keep it running. <b>Without cooking it.</b>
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

LidAwake is a tiny menu bar app with one job: a **one-click switch** for whether your Mac goes to sleep when you close the lid. It's handy for downloads, renders, builds, music or a remote session that should keep going while the laptop is shut.

The catch with keeping a closed laptop awake is heat, especially in a bag. So LidAwake also watches the temperature, and if the Mac gets too hot it **switches itself off and puts the Mac to sleep**, even with the lid already closed.

## The icon tells you what closing the lid will do

<p align="center">
  <img src="assets/states.png" width="620" alt="Three icon states: laptop with sun = stays awake, laptop with moon = sleeps normally, laptop with flame = heat cutoff tripped">
</p>

- **Left-click** the icon to flip between *stays awake* and *sleeps normally*.
- **Right-click** (or <kbd>Ctrl</kbd>-click) for live temperatures, the heat cutoff setting, *Keep Screen On*, *Open at Login* and *Quit*.

## Features

- ☀️ **One-click toggle** in the menu bar, with no password prompt after the first setup
- ☕ **Built-in caffeinate.** While it's on, the Mac also won't idle-sleep, and the screen stays on too (turn *Keep Screen On While Awake* off in the menu if you'd rather let it dim)
- 🌡️ **Heat safety cutoff.** It turns lid-awake off when any of these is true:
  - the CPU goes above your chosen limit: **150%, 200% (default) or 250%** of a normal resting temperature (60 / 80 / 100 °C)
  - the **battery passes 45 °C**, the real risk inside a closed bag
  - macOS itself reports **serious** thermal pressure
- 😴 **Actually goes to sleep.** If the lid is already closed when the cutoff trips, LidAwake sleeps the Mac right away (and retries for a few minutes if something holds it awake), so you never have to open and shut the lid
- 🧘 **No false alarms.** The heat has to stay over the limit for ~15 seconds; a short spike won't trip it
- 🔒 **Won't switch back on while hot.** It refuses until the Mac has cooled down
- 🔔 **Notification** telling you when and why it switched off, also shown in the menu
- 🪶 **One Swift file**, no dependencies, no network, no analytics

## Install

### One line (recommended)

Paste this into Terminal. It downloads the latest release into `/Applications` and opens it:

```bash
curl -fsSL https://raw.githubusercontent.com/sombolian/lidawake-mac/main/install.sh | bash
```

### Download manually

1. Grab **LidAwake.zip** from the [latest release](https://github.com/sombolian/lidawake-mac/releases/latest) and unzip it.
2. Drag **LidAwake.app** into **Applications**.
3. Open it. LidAwake is free and signed locally but not notarized by Apple (that needs a paid developer account), so macOS shows **"LidAwake" Not Opened**. Click **Done**, then either:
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
| Hottest CPU/SoC die sensor | 200% of normal (≈ 80 °C) | 150% / 200% / 250% |
| Battery | 45 °C | in code (`batteryLimit`) |
| macOS thermal state | *Serious* or *Critical* | – |

"Normal" means 40 °C, roughly where an Apple Silicon Mac's CPU sits at rest. If your machine idles noticeably hotter or cooler, adjust `normalCPU` at the top of `LidAwake.swift`.

If any check stays over the limit for 3 readings in a row while lid-awake is on, LidAwake:

1. switches lid-awake **off**
2. sends a notification and shows 💻🔥 in the menu bar
3. puts the Mac to **sleep** if the lid is closed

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

## Good to know

- Temperature sensors are read on **Apple Silicon**. On Intel Macs the toggle works, but the cutoff falls back to macOS's thermal state only.
- A closed laptop sheds heat less well than an open one. Keep it on a hard surface where you can, and don't rely on any app as your only protection in a sealed bag.
- The caffeinate-style hold lasts only while LidAwake is running; quitting the app releases it. The lid setting itself stays as you left it.

## License

[MIT](LICENSE)
