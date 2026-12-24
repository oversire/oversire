# AGENTS.md

Rules for coding agents in this repository. Also read CONTRIBUTING.md and the AGENTS.md of the workspace root.

The Swift app is frozen since 2026-12-23. Read "The Swift app is frozen" in the root AGENTS.md before you change a file in Sources/. Only the changes in that list are permitted.

CLI parity: The app catalog gets no new `ActionSpec`. Each `ActionSpec` has one decision in `AppCalls` (`allowed`, `humanOnly` or `excluded` with a reason) and a command in `cli`. See "CLI parity" in the root AGENTS.md. Run `OVERSIRE_WRITE_CONTRACT=1 swift test --filter AppActionsParityTests` to write `Contract/schema/cli-access.json` again, then copy it to `cli/contract` and `cloud/src/contract`.

`Contract/` is a byte copy of `cli/contract/`. Do not edit it here. The one exception is `schema/cli-access.json`, until OVERSIRE-1185.

## Build and test

- Run only the impacted tests: the tests of the code that you change, of the direct callers of a changed exported name, and of the readers of a changed shared file (a contract, a schema, a fixture). They must cover each changed behavior. Do not run all tests. CI runs them.
- Use `swift test --filter <TestTarget>`, for example `OverSireAppTests` or `TrackerPlaneTests`. A test class name is faster.
- Do not run `swift build` before `swift test`. `swift test` builds the code that it needs.
- Do not use `swift test --parallel`.
- For the selftest and `--uishots`, use the debug bundle: `CONFIG=debug NO_RESTART=1 ./build.sh`, then `OverSire.app/Contents/MacOS/oversire --selftest`. Markdown views need the bundle.
- Use the release build (`NO_RESTART=1 ./build.sh`) only to install the app or to examine a problem of the release build.
- Release builds do not use whole-module optimization. `WMO=1 ./build.sh` turns it on.

## Tests

- Do not wait for a timeout to show that nothing occurs. Wait for a signal, or drain the work, then examine the result. For example, `EventDesk.settled()`.
- Inject time. Use the `now` closures, the `after` timer of `ProjectStore` (`ManualTimers` in the tests) or the `pause` of `MachineHub`.
- Do not use `Task.sleep` or `DispatchQueue.asyncAfter` with a real delay in a test.
- Use `Wait.until` to wait for a condition. Do not write a new poll loop.
- A fake script must stop when its stdin closes. Do not use a long `sleep` in a fake script.
- Keep each test below 0.3 s. The CI step "Slow tests" lists the slow tests.
