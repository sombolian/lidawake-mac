# LidAwake modules

LidAwake should let someone close their MacBook and leave local coding agents, builds, backups, or remote sessions running. It should restore normal sleep when the selected work is finished or the session reaches a power limit. The existing Swift and AppKit app, menu bar icon, and thermal protections are the starting point. Claude Code and Codex continue to launch normally with their existing settings.

## Approach

Keep one native app with a shared policy for staying awake, finishing a session, restoring settings, and reporting why it acted. Each module supplies a trigger, an observation, or a macOS action. Where macOS requires it, an optional narrowly scoped helper handles specific privileged operations. The menu bar shows the active session and the reason the Mac is being kept awake. A settings window gives each module its own controls.

Separate scripts per module would be quick to add but would contend for the same power settings and make restoring settings after a crash unreliable. A native policy with imported rule files gives users a shared, inspectable way to automate their Mac. Use that approach and expose a small local command interface for external tools.

## Power and session behavior

- A click keeps its current toggle behavior. Holding Option through a lid close starts a session that ends on reopen. If the user enables Finish Work, Then Sleep, an ordinary click or Option-close arms that behavior for the next session. Offer an explicit Keep Awake Indefinitely command for a deliberate hold. Detect the lid independently from the display, with one event per transition. Keep awake on AC or battery, and make the built-in display dark in normal closed-lid operation. Restore display state on reopen.
- Automatic triggers register their own conditions. Several triggers can remain active at once. A completion request releases its own reason to stay awake. All remaining work and deliberate manual holds are evaluated before allowing normal sleep.
- Thermal cutoff and battery protection take priority over ordinary holds. A battery budget applies to the entire closed-lid session and counts charge actually used while on battery. A manual disarm or exhausted budget stays in effect until a new session is explicitly started or a configured rule is newly triggered. A timer explicitly chosen to end the session can override ordinary holds.
- Record which power, display, audio, radio, or fan settings LidAwake changed. Restore only changes owned by the current session and preserve changes the user makes during it. Recover interrupted changes on launch, preserve the existing thermal cooldown policy, and verify whether an explicitly requested closed-lid sleep happened. Explicit restart arming belongs to Home Server.
- The normal installation uses existing permissions. Prompt for a module's extra macOS permission when that module is enabled. System-wide settings and login behavior are opt-in and reversible through their controls. The helper exposes typed operations with bounded parameters and communicates only with the intended client. Use a signed app and helper for distributed builds that need signing. Imported rules run as the signed-in user and can use a defined set of actions.
- Prefer documented macOS interfaces. Where a feature requires model-specific functionality, keep the implementation in its own adapter, verify it on the M5 MacBook Pro, and leave the module unavailable on configurations that fail the capability check. Keep macOS security settings in effect for all modules.

## Agents

| Feature | Behavior and completion criteria |
| --- | --- |
| Agent Status | Show active, waiting for the user, finished, failed, rate-limited, and unknown states when available. Track sessions, turns, and subagents independently across projects. Track retries and resumptions using stable identifiers where available. |
| Agent Notifications | Offer local notifications for confirmed approval or input requests, completion, and failure. Deduplicate transitions and respect per-provider preferences. |
| Finish Work, Then Sleep | When armed for agent work, wait for all tracked turns, subagents, and finite local jobs. Allow a 60-second grace period and cancel it if new work starts. Treat a missing completion signal after known work as unknown and retain the hold. Display an explicit release control. |
| Sleep Until Reset | If a provider exposes a confirmed rate limit and reset timestamp and the Mac is on AC, arm a single scheduled wake and sleep after other work finishes. On wake, use a supported retry or resume path for the selected session when verified. For an unsupported path, show that the Mac woke and offer manual resume. Clean up only the wake event owned by LidAwake. |
| Agent Screen | Give screen-dependent work a usable display while the built-in panel is dark. Allow automatic activation for recognized work and an explicit display option when the user needs it for the session. Verify an actual capture and interaction on the target Mac. When enabled with lock-on-reopen, reveal the display after confirming the lock. |
| Agent Light | Map status changes to a user-selected local Shortcut or Home automation so a physical light can indicate activity, waiting, and completion. Run only when configured. |

The Claude Code adapter follows local project JSONL and subagent files. The Codex adapter follows local session events and can use a documented runtime status feed when the current installation exposes one. Parse only recognized status metadata on the Mac. Persist identifiers and minimal state rather than prompts, replies, or tool output. Resume reading safely after partial writes, file rotation, provider updates, and a LidAwake restart. Supply a provider interface for other coding tools with a supported status source. Validate Codex subagent visibility on this installation before enabling automatic sleep for those sessions.

## Power, timing, and jobs

| Feature | Behavior and completion criteria |
| --- | --- |
| Battery Budget | Let the user cap a session's battery use in percentage points, with 15 points as the initial choice. For example, a session started on battery at 90% with a 15-point budget ends at 75% or at the configured low-battery cutoff, whichever comes first. Charging pauses battery-budget accounting. |
| Always On While Plugged In | Keep the app armed on AC. On unplug, release this trigger and evaluate the remaining holds and battery policy. |
| Home Server | Support persistent closed-lid operation and rearming on startup with a user-approved startup service where supported. Detect whether the installed hardware supports automatic restart after power loss and report FileVault's pre-login unlock requirement if present. |
| Low Power While Closed | Use the Mac's supported low-power setting for a closed, battery-powered session and restore the previous setting on exit. |
| Sleep Means Sleep | While enabled on battery, suppress the supported automatic wake sources, such as Power Nap or wake for network access. Restore settings on exit. Resolve a user-requested scheduled wake explicitly when both options are enabled. |
| Stay Off When Opened | On supported Apple silicon Macs, use Apple's boot preference to suppress startup on lid open and offer a separate power-connection choice if both are wanted. Include a restore control. |
| Fan Boost | On compatible Macs with fans, allow an opt-in cooling increase during an armed closed session. Verify fan speed, thermal safety, and return to automatic control after reopen, disarm, and process interruption. Surface the capability as unavailable if there is no verified control path for the model. |
| Bluetooth Off While Closed | Allow a user to disable Bluetooth around a closed session's sleep transition and restore its previous state on wake. Detect whether a supported controller operation is available on the installed system. |
| Keep Awake | Offer timed and indefinite open-lid idle prevention, with optional keep-display-on. Time limits are visible and can be extended or ended from the menu. |
| Sleep When Idle | After a configurable closed-lid quiet period, allow sleep when known job and connection activity has ended. Evaluate known active and unknown tracked jobs even during quiet CPU periods. |
| Finish Jobs, Then Sleep | Track Time Machine backups, supported downloads, and explicitly registered local jobs. Use confirmed termination or service state. Keep download adapters scoped to sources whose completion can be observed. |
| Sleep Timer | Offer countdown presets and a custom time. Fade a supported audio output during the final interval if selected, then restore the original volume on cancellation or wake. |
| Bag Check | On reopen, check whether the Mac slept during an unarmed close. If it stayed awake, show the duration and any cause that macOS power records expose. |

## Input, privacy, and automation

| Feature | Behavior and completion criteria |
| --- | --- |
| Caps Lock | Offer Caps Lock as an arm switch and use the LED as an awake indicator when the keyboard supports it. Preserve normal input when the feature is off and restore the prior key state on release. |
| Lid-Close Sound | Play a previewable confirmation only after a closed-lid awake session is confirmed. Provide independent volume. If Quiet Close is also enabled, mute after the confirmation. |
| Quiet Close | Save and mute the supported audio output on close and restore it on reopen, honoring manual audio changes and output-device changes. |
| Cleaning Lock | Suppress supported keyboard and pointer input for up to a minute. Present a timer and an escape gesture that always works while the lock is active. Verify that its own event handling releases on timeout or exit. |
| Password After Close | Request the standard macOS lock on the selected lid transition. Coordinate with Agent Screen so interactive agents can finish where the user permits it, then lock before revealing the display on reopen. Surface a failed lock as a separate status. |
| Eject on Sleep | Eject selected removable volumes after tracked jobs finish and before a sleep LidAwake initiates. Use normal unmounting and report a busy volume. Remount follows normal macOS behavior. |
| Awake While Connected | Detect selected active inbound sessions, initially SSH and screen sharing where observable. Hold awake while a selected connection is live, then release its hold after a grace period. |
| Lid Shortcuts | Run selected macOS Shortcuts on confirmed close and open transitions. Debounce repeated lid and wake events. |
| Arm While an App Runs | Tie an awake hold to a selected running app, with an optional closed-lid-only setting. Release when that app exits. |
| Arm on a Wi-Fi Network | Match configured network names locally. Default to AC-only arming and show when macOS needs permission to reveal the current network. |
| Arm on a Schedule | Support recurring local-time windows, including windows that cross midnight. Re-evaluate on sleep, wake, timezone change, and launch. |
| Arm When a Drive Connects | Match a chosen volume by stable identity. Arm on attach and release on unmount or disconnect. |
| Custom modules | Import a versioned rule file containing a display name, existing triggers, conditions, and allowed actions. A coding agent can generate one from a description. Preview and validate the rule in LidAwake and let the user enable it. Expose local arm, disarm, and status commands for Shortcuts or terminal workflows. |

## Build and verification order

1. Reuse the existing power and thermal code, add lid and power-source observation, and route manual and automatic sessions through one policy. Test competing holds, physical lid transitions, heat cutoff, emergency battery cutoff, and normal sleep restoration.
2. Add read-only Claude Code and Codex observation, status, notifications, and sleep when work finishes. Test overlapping sessions, nested and resumed subagents, detached jobs, unknown states, approvals, throttling, and new work during the countdown. Validate synthetic event fixtures and real sessions on the Mac.
3. Add timed holds, battery rules, power and device triggers, idle and job completion, lid sounds, cleaning, Shortcuts, and custom rules. Test enabled modules together and verify each setting restores on quit, wake, or a simulated interruption.
4. Verify Agent Screen, scheduled wake and provider resume, startup recovery, fan and Bluetooth controls, lock behavior, and boot preferences on the M5 MacBook Pro with an opt-in test session. Mark each hardware or OS dependency in its module before offering it to users. Preserve the existing install path and verify the appropriate permissions for the packaged build.

## References

[Requested module list](https://clamshell.dev/modules) · [Apple scheduled wake API](https://developer.apple.com/documentation/iokit/1557076-iopmschedulepowerevent) · [Apple startup preferences](https://support.apple.com/en-us/120622) · [Apple background services](https://developer.apple.com/documentation/servicemanagement/smappservice) · [Claude Code session files](https://code.claude.com/docs/en/how-claude-code-works#work-with-sessions) · [Codex session files](https://learn.chatgpt.com/docs/environments/network-file-systems)
