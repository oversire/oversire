<p align="center"><img src="brand/AppIcon.png" width="128" height="128" alt="OverSire icon: three arcs around a green status light"></p>

# OverSire for macOS: the menu bar shim

This repo holds the OverSire shim, a small menu bar app, and the app for [iPhone and iPad](#iphone-and-ipad). The product is the daemon `oversire` and its web UI, in [oversire/cli](https://github.com/oversire/cli). The shim does only what a browser cannot do well:

- **Status light.** The menu bar icon shows the state of your work with a color, a shape and a word. A click opens a small popover with the tabs of the daemon. A row opens its page. A right click opens the menu.
- **The pages in a window.** The app shows the web UI of the daemon in one window, with tabs that you can pin. A link to another site opens in the default browser.
- **Global hotkeys.** A hotkey opens a page or starts a capture from any app.
- **Notices.** The shim shows the notices of the daemon as macOS notifications. A click opens the page. A notice can have buttons, for example Reply.
- **Screen capture.** The shim takes a screenshot, sends it to the daemon and opens the snap basket.

The shim uses only Apple frameworks. It has no vendor code, no vendor token and no data of its own.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/oversire/cli/main/install.sh | sh
```

The script installs the daemon and the shim. It checks the signature of the shim before it installs it.

To install the shim by hand, get `OverSire.zip` from the [latest release](https://github.com/oversire/oversire/releases/latest). Unzip it and move `OverSire.app` to Applications. Apple notarized the app. It runs on macOS 13 or later, on Apple silicon and Intel.

## First start

The shim connects to the daemon of this Mac. On a Mac with no daemon, pair it with the home machine over Tailscale:

1. On the home, open **Machines › Add machine** in the web UI, or run `oversire group invite`.
2. In the menu of the shim, select **Pair with home…**. Type the home machine and the code.
3. On the home, run `oversire web pair`. Type its 6 digits in the OverSire window. You do this one time, and the window stays signed in.

## The window

The window has one title bar with Back, Forward and the tabs. Each tab has its own history. Hold or right-click Back to see the last pages. A page that a tab shows already opens in that tab. Each other page gets a new tab. A Command click in a page also makes a new tab. The Dock icon shows while the window is open.

Right-click a tab to pin it, move it, copy its link or open it in the browser. A pinned tab stays first and has no close button. A link to another page in a pinned tab opens a new tab. Pinned tabs come back after a restart and load when you select them. A tab cannot be dragged out to a second window.

An artifact of this machine opens in the page. An artifact of another machine opens in the browser.

To open the pages in the default browser, clear **Open pages in OverSire** in the menu of the status light.

| Key | Action |
|---|---|
| ⌘[ and ⌘] | Back and Forward |
| ⌘R | Reload the page |
| ⌘+, ⌘- and ⌘0 | Zoom in, zoom out and actual size |
| ⌘M | Minimize |
| ⌘T | New tab |
| ⌘W | Close the tab. A pinned tab stays. |
| ⇧⌘W | Close the window |
| ⇧⌘T | Reopen the closed tab |
| ⌘1 to ⌘9 | Show the tab at that place |
| ⌃Tab and ⌃⇧Tab | Show the next or the previous tab |
| ⌘Q | Close all windows. The status light stays. |
| ⌥⌘Q | Quit OverSire |

## iPhone and iPad

The app shows the web UI of the daemon on an iPhone or an iPad, with tabs. It runs on iOS 17 or later. It is not in the App Store: an invited tester gets it in TestFlight.

1. Get the app from TestFlight.
2. Turn on Tailscale on the device.
3. Open OverSire. Type the address of the home, for example `mbp.example.ts.net`, and tap **Connect**.
4. On the home, run `oversire web pair`. Type its 6 digits in the app. You do this one time.

On a wide screen, the bar shows the tabs. Touch and hold a tab to pin it, move it, copy its link or open it in Safari. On a narrow screen, the menu lists the tabs. Touch and hold Back to see the last pages. Pinned tabs and the last page come back after a restart. A download opens the share sheet. A link to another site opens in Safari, as does an artifact of another machine: you pair there again. To use a different home, select **Change home** in the menu.

| Key of a keyboard | Action |
|---|---|
| ⌘[ and ⌘] | Back and Forward |
| ⌘R | Reload the page |
| ⌘+, ⌘- and ⌘0 | Zoom in, zoom out and actual size |
| ⌘T | New tab |
| ⌘W | Close the tab. A pinned tab stays. |
| ⌘1 to ⌘9 | Show the tab at that place |
| ⌃Tab and ⌃⇧Tab | Show the next or the previous tab |

## Hotkeys

| Hotkey | Action |
|---|---|
| ⌃⌥C | Open OverSire |
| ⌃⌥N | New item, with the clipboard text |
| ⌃⌥⌘N | New session |
| ⌃⌥⌘S | Take a snap: click a window or drag an area. Space changes the mode. Esc cancels. |
| ⌃⌥⌘B | Show the snap basket |

To change them, select **Hotkeys…** in the menu. All other settings are in the web UI.

## Permissions

- **Notifications.** macOS asks at the first start.
- **Screen Recording**, for a snap only. Turn it on in System Settings › Privacy & Security › Screen Recording.
- **Open at login.** Select it in the menu. macOS can ask for your approval in System Settings › General › Login Items.

The hotkeys need no Accessibility permission. A Mac that pairs keeps the credential of the home in the Keychain. The shim keeps a screenshot on the disk only until the home has it.

## Updates

A release build looks for the latest release of `oversire/oversire` on GitHub each hour. It downloads a newer one and checks the Developer ID signature and the notarization. Then a notice asks you to restart. **Check for updates** in the menu does the same at once and gives an answer. A restart keeps only the pinned tabs. When the new version does not start, the old one comes back and a notice tells you.

The daemon updates itself. See [oversire/cli](https://github.com/oversire/cli).

## Build from source

You need the Xcode of `.xcode-version`.

```bash
./build.sh            # build, sign, install and start OverSire.app
./update.sh           # pull the current branch, then run build.sh
swift test            # the tests
```

A build from source has a `-dev` version and does not update itself. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Copyright (c) 2026 Clinton Cunningham and the OverSire contributors. OverSire started from the menu bar app of Clinton Cunningham. Keep his notice in `LICENSE`.
