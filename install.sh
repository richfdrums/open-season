#!/bin/sh
# Builds OpenSeason (Release) and installs it into /Applications, or ~/Applications when
# /Applications isn't writable. Run it again to update after pulling new changes.
#
# usage: ./install.sh [--force]
#   --force   install even if the installed copy is running
#
# Needs Xcode 26 and XcodeGen (brew install xcodegen). Your household, reports and settings live in
# ~/Library/Application Support/OpenSeason, so reinstalling or deleting the app doesn't touch them.
set -eu

FORCE=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

cd "$(dirname "$0")"
APP_NAME=OpenSeason.app
BUILT="build/Build/Products/Release/$APP_NAME"
if [ -w /Applications ]; then DEST_DIR=/Applications; else DEST_DIR="$HOME/Applications"; fi
DEST="$DEST_DIR/$APP_NAME"

# xcodebuild needs the full Xcode, not the Command Line Tools.
if [ -z "${DEVELOPER_DIR:-}" ] && ! xcode-select -p | grep -q '\.app/'; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
command -v xcodegen >/dev/null || { echo "XcodeGen not found: brew install xcodegen" >&2; exit 1; }

# Replacing the app while it runs can crash it.
if [ "$FORCE" -eq 0 ] && pgrep -f "^$DEST/Contents/MacOS/" >/dev/null; then
    echo "OpenSeason is running from $DEST. Quit it, then run this again (or use --force)." >&2
    exit 1
fi

# The Xcode project isn't committed: generate it from project.yml.
echo "Generating the Xcode project..."
xcodegen generate --quiet

echo "Building OpenSeason (Release). The first build takes a few minutes..."
LOG="$(mktemp)"
if ! xcodebuild -project OpenSeason.xcodeproj -scheme OpenSeason -configuration Release \
        -destination 'platform=macOS' -derivedDataPath build build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | sort -u >&2 || tail -20 "$LOG" >&2
    echo "Build failed. Full log: $LOG" >&2
    exit 1
fi
rm -f "$LOG"

echo "Installing to $DEST..."
mkdir -p "$DEST_DIR"
rm -rf "$DEST"
ditto "$BUILT" "$DEST"

echo "Installed. Open OpenSeason from $DEST_DIR."
# Another copy (for example a Debug build from Xcode) shares the same data: don't run both at once.
if pgrep -fl "/$APP_NAME/Contents/MacOS/" | grep -v "^[0-9]* $DEST/" >/dev/null; then
    echo "Another copy of OpenSeason is running. Quit it before you open this one: they share the same data."
fi
