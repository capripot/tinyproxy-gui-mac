#!/bin/sh
# Builds a universal (Apple silicon + Intel) release binary and wraps it in
# build/Tinyproxy.app (ad-hoc signed).
set -eu

cd "$(dirname "$0")/.."

# Build each architecture on its own, then merge them. With `--arch arm64 --arch x86_64`, SwiftPM
# takes the host's macOS as the deployment target and warns that x86_64 is deprecated for it.
# Naming the target explicitly avoids that. Keep the version in step with Package.swift.
build() {
    ARCH="$1"
    shift
    swift build -c release --triple "$ARCH-apple-macosx13.0" --scratch-path ".build/$ARCH" "$@"
}
build arm64
build x86_64
ARM_BIN="$(build arm64 --show-bin-path)"
INTEL_BIN="$(build x86_64 --show-bin-path)"

APP="build/Tinyproxy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for NAME in TinyproxyGUI TinyproxyHelper; do
    lipo -create "$ARM_BIN/$NAME" "$INTEL_BIN/$NAME" -output "$APP/Contents/MacOS/$NAME"
done
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/StatusIcon.tiff "$APP/Contents/Resources/"

# Record the commit the app was built from; the About panel shows it after the version.
# "-dirty" marks a build with uncommitted changes. Skipped when not in a git checkout.
if COMMIT="$(git rev-parse --short HEAD 2>/dev/null)"; then
    git diff --quiet HEAD -- 2>/dev/null || COMMIT="$COMMIT-dirty"
    /usr/libexec/PlistBuddy -c "Add :TinyproxyGUIGitCommit string $COMMIT" "$APP/Contents/Info.plist"
fi

# Nested code first: the app's signature covers the helper's.
codesign --force --sign - --identifier com.capripot.tinyproxy-gui.helper "$APP/Contents/MacOS/TinyproxyHelper"
codesign --force --sign - "$APP"

echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/TinyproxyGUI"))"
