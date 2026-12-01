# LidAwake modules implementation plan

> **For agentic workers:** Use the design and the interfaces below, implement independently testable changes, and verify each platform operation on the target Mac.

**Goal** — Keep local work alive across lid close, restore sleep when that work ends, and add the approved modules for power, devices, work monitoring, and automation.

**Architecture** — A pure Swift session policy combines manual and automatic holds. Files for agent observation, automation, device actions, and privileged power operations supply inputs and handle side effects. AppKit owns the menu and preferences. The app builds with macOS 14 as the deployment target.

**Spec** — [LidAwake modules](../specs/2026-12-02-lidawake-modules-design.md).

## Work

1. Test and implement `AwakePolicy.update(_:)` in `AwakePolicy.swift`. Verify pending work and missing completion retain holds, new work resets the grace period, Option-close ends on reopen, manually disarmed triggers are suppressed until they clear, and cumulative battery use trips once.
2. Test and implement `AgentActivityMonitor.scan(now:)` in `AgentActivity.swift`. Verify per-turn and child lifecycle, incomplete log lines, provider state changes, and read-only operation.
3. Test and implement `AutomationMonitor.scan(now:onAC:lidClosed:agentsWorking:)` in `Automation.swift`. Verify schedule boundaries, declarative rule validation, known jobs, and safe local commands.
4. Test and implement `DeviceModules` in `DeviceModules.swift` and platform power controls in `PowerModules.swift`. Verify state restoration, capability gating, explicit permissions, and retryable sleep preparation.
5. Wire the policy into `LidAwake.swift`, add native module settings, and compile and package with `build.sh --build-only`. Verify the menu, normal operation, and compatible controls on the local M5 MacBook Pro. Document model-specific controls that remain unavailable or unverified and avoid interrupting active work during installation.

## Review focus

- A finished parent with a live child, a long quiet tool call, a pending approval, and a missing log.
- Heat cutoff, battery cutoff, and user disarm overriding automatic arming.
- Quit, relaunch, interrupted power changes, and ownership of saved system state.
- Several simultaneous trigger types and an open-lid keep-awake timer.
- Stale, unsigned, or unsupported local inputs and unexpected permission failures.
