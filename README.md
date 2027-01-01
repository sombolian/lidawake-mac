<p align="center">
  <img src="assets/icon-1024.png" width="112" alt="LidAwake icon">
</p>

<h1 align="center">LidAwake for macOS</h1>

<p align="center">
  <b>Keep your MacBook awake with the lid closed.</b>
</p>

<p align="center">
  Keep builds, downloads, and SSH sessions running. Let LidAwake start automatically when Codex or Claude Code gets to work.
</p>

<p align="center">
  <a href="https://github.com/sombolian/lidawake-mac/releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/sombolian/lidawake-mac?label=download&color=f08a4b"></a>
  <a href="https://github.com/sombolian/lidawake-mac/releases/tag/v2.0.1-beta.1"><img alt="Download LidAwake 2.0 beta" src="https://img.shields.io/badge/preview-2.0_beta-5140C8"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-3d3f9e">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-native-1a1c45">
  <a href="LICENSE"><img alt="MIT" src="https://img.shields.io/badge/license-MIT-lightgrey"></a>
</p>

<p align="center">
  <img src="assets/menu.png" width="800" alt="The idle panel shows Sleep allowed and a play button. The active panel shows Staying awake with Codex running and Claude Code idle.">
</p>

<p align="center">
  <sub>Liquid Glass on macOS 26 with sample activity. <a href="#build-from-source">Build from source</a> for the interface and auto-arm fixes shown here.</sub>
</p>

## Menu bar controls

Click the laptop icon to open LidAwake. Click it again or press <kbd>Esc</kbd> to close the panel without ending your session. Right-click the icon for quick actions and **Quit LidAwake**.

<p align="center">
  <img src="assets/states.png" width="800" alt="A moon means sleep is allowed, a sun means the Mac is staying awake, and a flame means LidAwake paused for heat.">
</p>

- **Start a session** by choosing a mode and clicking the blue play button. Click **End session** to allow sleep again.
- **Tools** (sliders) opens the sleep timer, open-lid controls, cleaning lock, and system details.
- **Settings** (gear) lets you choose when to stay awake and set battery and heat limits.

Heat protection pauses a session if the Mac gets too hot, even with the lid closed. After the Mac wakes and stays cool, LidAwake can resume the session.

<details>
<summary>See the Tools panel</summary>

<p align="center">
  <img src="assets/tools.png" width="800" alt="The sliders button opens Tools, with Sleep timer, Keep awake with lid open, Cleaning lock, and System details.">
</p>

</details>

On macOS 26 and later, the panel and Settings use Liquid Glass. The panel opens with a short spring animation. With Reduce Motion enabled, it fades in instead.

## Automatic arming

Open **Settings → Agents** and turn on **Arm automatically during agent work**. LidAwake keeps your Mac awake while Codex or Claude Code is working. When the last agent stops, it lets your Mac sleep unless another rule or manual session is still active.

The panel shows **Running** or **Not running** for each open agent. Each row disappears when you close that agent. You can turn off **Show open agents in the menu bar panel** and leave automatic arming on.

<details>
<summary>See both switches in Settings → Agents</summary>

<p align="center">
  <img src="assets/agents-settings.png" width="740" alt="Agents settings with Show open agents in the menu bar panel and Arm automatically during agent work both enabled.">
</p>

</details>

### Why is auto-arm paused?

When your Mac is unplugged, auto-arm pauses at **15% battery or less**. If an agent is still working, auto-arm resumes when you plug in or the charge rises above 15%.

Here, Codex is running at 14% in both panels. Connecting the charger changes **Auto-arm paused** to **Staying awake**.

<p align="center">
  <img src="assets/auto-arm.png" width="800" alt="At 14% on battery, LidAwake says Auto-arm paused and asks you to plug in. At 14% on the charger, it says Staying awake.">
</p>

Waiting for input, hitting a usage limit, or leaving an old session incomplete won’t keep auto-arm on. If you end a session manually, reach a battery budget, or finish a sleep timer, LidAwake waits for the current trigger to end before arming again. You can still start a session manually.

## Sleep after Claude Code and Codex finish

For a one-off session, select **Until agents finish**, click the blue play button, and close your MacBook. LidAwake reads the local activity files already written by Claude Code and Codex. It tracks overlapping chats, subagents, and background work when their completion is observable. No hooks or changes to your agent settings are needed.

After the last tracked job finishes, LidAwake waits 60 seconds before requesting sleep. New activity cancels the countdown. This manually selected mode keeps the Mac awake when a tracked job has no completion signal. Set your preferred mode under **Settings → General**.

## More ways to keep awake and sleep

- Hold <kbd>Option</kbd> when you close the lid to arm a one-close session. Start a session from the panel once to complete the initial sleep permission setup.
- Use **Tools** for a sleep timer or to keep the Mac awake with the lid open. Choose **Until idle** or **Until jobs finish** from the session mode picker.
- Configure a battery budget, AC-only arming, remote login holds, or a rule for an app, Wi-Fi network, time window, or mounted drive in **Settings**.
- Configure close sounds, muting, cleaning lock, Bluetooth before sleep, drive ejection, and lid Shortcuts under **Power**, **Devices**, and **Automation**. Some controls request macOS permissions the first time you use them.
- **Agent Screen** can use an existing second display or try to create a virtual one. Use **Check Agent Screen** to verify capture. Agent Screen and Password After Close are available as separate modes.
- **Sleep Until Reset** needs AC power and a recorded reset time. Codex retry also requires a running local Codex server that supports resuming the identified chat. Home Server rearms after login. Automatic restart after power loss depends on hardware support.
- Fan Boost is unavailable in this build. LidAwake continues to monitor heat and pause closed-lid sessions when needed.

### Terminal jobs and custom rules

The bundled command exposes local status and manual arming. A local process can be registered by PID so LidAwake waits for it along with reported agent work, Time Machine, and supported command-line downloads. Replace `12345` with the process's actual PID.

```bash
/Applications/LidAwake.app/Contents/Resources/lidawake status
/Applications/LidAwake.app/Contents/Resources/lidawake arm
/Applications/LidAwake.app/Contents/Resources/lidawake register-job 12345
/Applications/LidAwake.app/Contents/Resources/lidawake disarm
```

Under **Settings → Automation**, import a JSON rule, preview it, and enable it. This rule holds the Mac awake while backup or download jobs are observed on AC power.

```json
{
  "version": 1,
  "displayName": "Finish jobs on power",
  "trigger": { "type": "jobsActive" },
  "conditions": ["onAC"],
  "actions": ["holdAwake"]
}
```

## Core features

**Menu bar controls.** Start and end lid-closed sessions from the panel. A one-time setup gives LidAwake permission to control lid sleep.

**Prevents idle sleep too.** While LidAwake is on, it adds an idle sleep assertion similar to `caffeinate -i`. *Keep display on while awake* also prevents idle display sleep, including during lid-closed sessions. The optional lid lock setting takes priority when the lid is closed.

**Heat Protection.** On by default and can be turned off from the menu. LidAwake pauses when any of these happens:

- The CPU stays above your Heat Limit: Strict (80 °C), Cautious (90 °C), Recommended (100 °C) or Maximum (110 °C).
- The battery reaches 45 °C, the main risk in a closed bag.
- macOS reports a high system temperature.

**Sleeps with the lid closed.** If the lid is already shut when LidAwake pauses, it puts your Mac to sleep right away. You don't need to open and close the lid.

**Turns back on automatically.** When macOS is awake and the Mac has stayed cool for a minute, LidAwake can restore the active session. After repeated overheating it stays off until you turn it on yourself.

**No false alarms.** Heat has to stay above the limit for 30 seconds, so short bursts of heavy work don't trigger it.

**Notifications and a log.** You're notified when LidAwake pauses and when it comes back on. Each event is also written to `~/Library/Logs/LidAwake.log`.

**Light.** macOS reports when the lid, apps and agent files change, so LidAwake doesn’t search for them again and again. On a Mac with 23,500 agent files it uses about 0.4% of one processor core.

**Local.** The app runs in the menu bar with no analytics or external dependencies. Agent monitoring uses local files.

## Install

The installer uses the [latest release](https://github.com/sombolian/lidawake-mac/releases/latest). The [Apple Silicon 2.0 beta](https://github.com/sombolian/lidawake-mac/releases/tag/v2.0.1-beta.1) includes **Until agents finish** and everything shown in the screenshots. You can also [build from source](#build-from-source).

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

`build.sh` draws the icon, compiles the app, signs it locally, installs it to `/Applications/LidAwake.app` and launches it. Use `./build.sh --build-only` to package the app without replacing the installed copy, and `./scripts/test` to run the test suites.

## First run: the one-time password

Changing lid-close sleep (`pmset disablesleep`) needs admin rights. The first time you start a session, LidAwake explains this and shows the normal macOS password prompt **once**. It then installs this single rule at `/etc/sudoers.d/lidawake`:

```
<you> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

That allows exactly those two commands without a password, and nothing else. It's what lets the toggle feel instant and lets the heat cutoff act while you're away. The rule is checked with `visudo` before it's installed.

LidAwake also adds itself to **Open at Login** on first launch, because the heat cutoff only protects you while the app is running. You can turn that off in **Settings → General**.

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

1. Open **Settings → General**, turn off **Open at login**, then right-click the menu bar icon and choose **Quit LidAwake**.
2. Then run:

```bash
sudo pmset -a disablesleep 0
sudo rm /etc/sudoers.d/lidawake
sudo rm -f /etc/sudoers.d/lidawake-modules
rm -rf /Applications/LidAwake.app
```

## How it's built

LidAwake uses Swift, SwiftUI, and AppKit. The build script compiles the app with `swiftc`. There is no Xcode project and no third-party dependency.

- **`LidAwake.swift`** is the menu bar app, the thermal checks and the `pmset` handling.
- **`AwakePolicy.swift`** decides whether a session should stay awake, from agent and job activity, power state, timers and manual controls.
- **`AgentActivity.swift`** reads the local Claude Code and Codex activity files.
- **`JournalIndex.swift`** knows which of those files there are and when they change.
- **`LidSessions.swift`**, **`PowerModules.swift`**, **`DeviceModules.swift`**, **`Automation.swift`** and **`ModuleSettings.swift`** hold the session modes, the power and device options and the JSON rules.
- **`LidAwakePanel.swift`** and **`PanelState.swift`** define the menu bar panel and its state. **`GlassPanel.swift`** handles opening and closing, and **`GlassStyle.swift`** provides shared controls.
- **`VirtualDisplay.m`** is the small Objective-C piece behind Agent Screen.
- **`MakeIcon.swift`** draws the app icon in code, so there are no design files to maintain.
- **`scripts/lidawake`** is the command-line helper bundled into the app.
- **`tests/`** holds the test suites that `./scripts/test` runs.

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
- Quitting LidAwake releases its idle assertion and restores lid sleep when LidAwake owns the active session. Before uninstalling, turn off any optional startup preferences you enabled.

## License

[MIT](LICENSE)
