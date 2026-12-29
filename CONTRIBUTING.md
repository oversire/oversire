# Contributing to OverSire

Thanks for your interest. This repo holds the macOS shim (the menu bar light, the hotkeys, the notices and the screen capture) and, in `Mobile/`, the app for iPhone and iPad. The daemon, the CLI and the web UI are in [oversire/cli](https://github.com/oversire/cli). A new feature or a new vendor goes there. A function that a browser can do does not go into the shim.

## Getting started

```bash
git clone https://github.com/oversire/oversire.git
cd oversire
./build.sh
```

You need macOS 13 or later and the Xcode of `.xcode-version`. CI uses the same Xcode.

The build signs with the first "Developer ID Application" identity in your keychain. If there is none, it uses an ad-hoc signature. With an ad-hoc signature, the Keychain asks again for the saved credential after each rebuild. To select an identity, set `CODESIGN_IDENTITY`:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

## Guidelines

- **Keep it small.** The package has one target, `Sources/OverSireShim`, and its tests. The app for iPhone and iPad is `Mobile/OverSire.xcodeproj`, and it shares `link.swift` and `tablist.swift` with the shim. Use Apple frameworks only: no Swift package. Each app has one window with web views that show only the `/ui/` pages of the home, with no logic of their own.
- **No actions of its own.** The shim shows the buttons that the daemon sends and posts their calls. It posts only to `/v1/` paths of the home daemon.
- **Accessibility matters.** Color is never the only signal. The status light uses the Okabe-Ito palette, a shape and a word. Each control works with the keyboard.
- **No telemetry, no GitHub tokens.**

## Submitting changes

1. Fork the repo and create a branch.
2. Make your change. Check that it passes `swift test`, builds with `CONFIG=debug NO_RESTART=1 ./build.sh` and passes `OverSire.app/Contents/MacOS/oversire --selftest`. For a change in `Mobile/` or in a shared file, also build the app for the simulator ([AGENTS.md](AGENTS.md) has the command).
3. Update the README if the behavior changed.
4. Open a pull request. Tell what changed and why.

## Releases

Each push to `main` by the owner that changes the shim starts `.github/workflows/release.yml`. The tests, the arm64 build and the x86_64 build run as parallel jobs. Then the workflow makes a universal binary, signs it with the Developer ID, notarizes it, and publishes `OverSire.zip` to a new GitHub release. The tag is the last tag with the patch number plus one. For a minor or major release, set the higher version in `Info.plist`.

A push to `main` by the owner that changes `Mobile/`, `link.swift`, `tablist.swift` or the workflow starts `.github/workflows/mobile.yml`. It archives the app for iPhone and iPad and sends it to TestFlight. The version is the last `mobile/vX.Y.Z` tag with the patch number plus one. For a minor or major release, set the higher `MARKETING_VERSION` in the project. A TestFlight build stops after 90 days, so the workflow also runs each month. GitHub stops a schedule after 60 days with no activity in a public repo. Then start the workflow by hand.

The signing secrets are in the `release` environment, which accepts the `main` branch only. Workflows from other people and from forks cannot use them.

## App icon

The SVG masters are in `brand/`:

- `AppIcon.svg`: the app icon ("Status lens"). `AppIcon-small.svg` is a heavier variant for 16 px and 32 px.
- `MenuBarIcon.svg`: the menu bar template. `Sources/OverSireShim/light.swift` draws the same shape in code. Keep the two the same.
- `OrgAvatar.svg`: the GitHub org avatar.

After you change an SVG, run `brand/make.sh`. It makes `AppIcon.icns`, `AppIcon.png`, `org-avatar.png`, the social previews `social-<repo>.png` (1280 × 640) and the icon of the iPhone and iPad app, `Mobile/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (the full square, with no alpha channel). It needs `rsvg-convert` (`brew install librsvg`), `iconutil` and `sips`.

GitHub has no API for the org avatar or the social preview. Upload them in the browser: the org profile settings, and Settings › General › Social preview of each repo.

## Reporting bugs

Open a GitHub issue with your macOS version, `oversire version` and the steps to reproduce. Use demo data in screenshots, not your real repo names.
