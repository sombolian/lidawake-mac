# Contributing

Bug reports and pull requests are welcome.

## Build and test

You need macOS 14 or newer and Apple's Command Line Tools. Full Xcode is not required.

```bash
./build.sh --build-only   # package build/LidAwake.app without installing it
./scripts/test            # run all test suites
```

`./scripts/test` compiles each module with its tests using `swiftc -warnings-as-errors` and runs them, so a new warning fails the run.

## Pull requests

- Keep a change focused on one thing.
- Add or update a test in `tests/` when you change behavior in `AwakePolicy`, `AgentActivity`, `Automation`, `DeviceModules`, `PowerModules` or `PanelState`.
- Run `./scripts/test` before opening the PR.
- Anything that touches `pmset`, the heat cutoffs or sleep restore needs a note on how you checked it on real hardware, including whether it was Apple Silicon or Intel.

## Reporting a bug

Include your macOS version, whether the Mac is Apple Silicon or Intel, the LidAwake version, and the last lines of `~/Library/Logs/LidAwake.log`.
