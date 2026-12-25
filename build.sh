#!/bin/bash
set -e
cd "$(dirname "$0")"
echo "Building OverSire..."
# CONFIG=debug builds the host arch in the "swift test" folder. It never installs.
# BUILD_ONLY=1 compiles the release binaries, prints their paths and stops.
# PREBUILT="<bin> ..." packages ready binaries and skips the compile.
# WMO=1 turns whole-module optimization on for release. It is off by default, to save build time.
# SHIM=1 packages the menu bar shim in place of the app. It never installs.
CONFIG="${CONFIG:-release}"
PRODUCT=oversire
if [ "$SHIM" = 1 ]; then NO_RESTART=1; PRODUCT=OverSireShim; fi
if [ "$CONFIG" = debug ]; then
  if [ -n "$ARCHS" ] || [ -n "$BUILD_ONLY" ] || [ -n "$PREBUILT" ]; then
    echo "CONFIG=debug does not work with ARCHS, BUILD_ONLY or PREBUILT." >&2
    exit 2
  fi
  NO_RESTART=1
elif [ "$CONFIG" != release ]; then
  echo "CONFIG must be release or debug." >&2
  exit 2
fi
if [ -n "$PREBUILT" ] && [ -n "$BUILD_ONLY" ]; then
  echo "PREBUILT does not work with BUILD_ONLY." >&2
  exit 2
fi
# ARCHS="arm64 x86_64" builds a universal binary. The default is this Mac's arch.
BINS=()
if [ -n "$PREBUILT" ]; then
  for bin in $PREBUILT; do
    [ -f "$bin" ] || { echo "PREBUILT file not found: $bin" >&2; exit 1; }
    BINS+=("$bin")
  done
elif [ "$CONFIG" = debug ]; then
  swift build --product "$PRODUCT"
  BINS+=("$(swift build --show-bin-path)/$PRODUCT")
else
  WMO_FLAG=(-Xswiftc -no-whole-module-optimization)
  [ "$WMO" = 1 ] && WMO_FLAG=()
  for arch in ${ARCHS:-$(uname -m)}; do
    swift build -c release --triple "$arch-apple-macosx13.0" -Xswiftc -Osize "${WMO_FLAG[@]}" --product "$PRODUCT"
    BINS+=(".build/$arch-apple-macosx/release/$PRODUCT")
  done
  if [ -n "$BUILD_ONLY" ]; then
    printf '%s\n' "${BINS[@]}"
    exit 0
  fi
fi
# Remember where the running or installed copy lives, so the restart opens it.
RUNNING_APP="$(ps -axo comm= | sed -n 's#^\(.*\.app\)/Contents/MacOS/oversire$#\1#p' | head -1)"
if [ -z "$RUNNING_APP" ]; then
  for a in /Applications/OverSire.app "$HOME/Applications/OverSire.app"; do [ -d "$a" ] && RUNNING_APP="$a" && break; done
fi
mkdir -p OverSire.app/Contents/MacOS
cp Info.plist OverSire.app/Contents/Info.plist
# VERSION overrides the version in Info.plist (CI sets it from the release tag).
# Local builds get a "-dev" suffix, so the auto-updater never replaces them.
if [ -n "$VERSION" ]; then
  plutil -replace CFBundleVersion -string "$VERSION" OverSire.app/Contents/Info.plist
  plutil -replace CFBundleShortVersionString -string "$VERSION" OverSire.app/Contents/Info.plist
else
  plutil -replace CFBundleShortVersionString -string "$(plutil -extract CFBundleShortVersionString raw Info.plist)-dev" OverSire.app/Contents/Info.plist
fi
lipo -create "${BINS[@]}" -output OverSire.app/Contents/MacOS/oversire
# Artifacts lose the exec bit.
chmod +x OverSire.app/Contents/MacOS/oversire
# brand/AppIcon.icns comes from brand/AppIcon.svg. Run brand/make.sh to make it again.
mkdir -p OverSire.app/Contents/Resources
cp brand/AppIcon.icns OverSire.app/Contents/Resources/AppIcon.icns
# Markdown rendering: markdown-it and highlight.js. See assets/markdown/README.md.
rm -rf OverSire.app/Contents/Resources/markdown
cp -R assets/markdown OverSire.app/Contents/Resources/markdown
[ "$CONFIG" = debug ] || strip OverSire.app/Contents/MacOS/oversire
# A real identity keeps Keychain "Always Allow" valid across rebuilds. Ad-hoc ("-") is the fallback.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}"
echo "Signing with: ${IDENTITY:-ad-hoc}"
if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
  codesign --force --deep --sign - --timestamp=none OverSire.app
else
  # Notarization needs the hardened runtime and a secure timestamp. RELEASE=1 adds the timestamp.
  TS=--timestamp=none; [ "$RELEASE" = 1 ] && TS=--timestamp
  codesign --force --deep --options runtime $TS --sign "$IDENTITY" OverSire.app
fi
codesign --verify --deep --strict OverSire.app
echo "Done. $(ls -lh OverSire.app/Contents/MacOS/oversire | awk '{print $5}') binary"
# CI, release and Verify builds only package the app. NO_RESTART=1 does the same locally.
if [ -n "$CI" ] || [ "$RELEASE" = 1 ] || [ "$NO_RESTART" = 1 ] || [ -n "$OVERSIRE_VERIFY_RUN" ]; then exit 0; fi
DEST="$PWD/OverSire.app"
# Refresh an installed copy only if it is a real directory with our bundle id.
# rsync --delete on the wrong target removes an unrelated app.
if [ -n "$RUNNING_APP" ] && [ "$RUNNING_APP" != "$DEST" ] && [ -d "$RUNNING_APP" ] && [ ! -L "$RUNNING_APP" ] &&
   [[ "$(defaults read "$RUNNING_APP/Contents/Info" CFBundleIdentifier 2>/dev/null)" =~ ^com\.oversire\.app$ ]]; then
  rsync -a --delete OverSire.app/ "$RUNNING_APP/"
  DEST="$RUNNING_APP"
fi
# Stop the app after the copy: the daemon opens the app again at once when a call waits (OVERSIRE-1299).
# The daemon binary is also named oversire. Stop only the app.
pkill -f '\.app/Contents/MacOS/oversire( |$)' 2>/dev/null && sleep 0.5 || true
open "$DEST"
echo "Restarted: $DEST"
