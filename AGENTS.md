# AGENTS.md

Rules for coding agents in this repository. Also read CONTRIBUTING.md and the AGENTS.md of the workspace root.

This repo is the macOS shim. Read "Browser UI and shim" in the root AGENTS.md before you change a file in `Sources/`. A function that a browser can do goes into the web UI in `cli`, not here. The shim has no vendor code, no action code and no settings other than its own. It has one window with tabs (`pages.swift`, `tabs.swift`). Its web views show only the `/ui/` pages of the home, with no logic of their own.

The tests decode byte copies of three fixture folders of `cli/contract/fixtures/` in `Tests/OverSireShimTests/fixtures/`: `notice`, `status-light` and `popover`. Do not edit them here.

## Build and test

- Run `swift test`. A test class name in `--filter` is faster. Do not run `swift build` before `swift test`. Do not use `--parallel`.
- For the selftest, use the debug bundle: `CONFIG=debug NO_RESTART=1 ./build.sh`, then `OverSire.app/Contents/MacOS/oversire --selftest [dir]`. With `dir`, it writes a picture of each status light.
- Without `NO_RESTART=1`, `build.sh` stops the running shim, replaces the installed copy and starts it. Do not use it that way in a worktree group.

## Tests

- Use the seams for the Keychain, the home, the notices, the capture and the updater. A test never reads the real Keychain, posts a notice, takes a hotkey, captures the screen, calls GitHub or opens a window.
- Do not wait for a timeout to show that nothing occurs. Inject time.
