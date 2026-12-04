#!/bin/zsh
# Releases Granular as a Developer ID–signed, notarized, stapled DMG in dist/.
#
#   1. Refuses to run with uncommitted changes, or if tag v<version> already exists.
#   2. Raises CFBundleVersion in Resources/Info.plist by 1 and commits it alone.
#   3. Builds and signs dist/Granular.app, then runs DMKit's release-app.sh, which
#      notarizes and staples the app and writes dist/Granular-<version>.dmg.
#   4. On success, tags that commit v<version> (annotated, local only).
set -euo pipefail

ROOT="${0:A:h:h}"
PLIST="$ROOT/Resources/Info.plist"
cd "$ROOT"

if [[ -n "$(git status --porcelain)" ]]; then
    echo "The working tree has uncommitted changes. Commit or stash them first." >&2
    exit 65
fi

VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$PLIST")"
TAG="v$VERSION"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG already exists. Raise CFBundleShortVersionString in Resources/Info.plist." >&2
    exit 65
fi

BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw "$PLIST")"
BUILD=$(( BUILD + 1 ))
# Edit the one line in place; plutil/PlistBuddy would reformat the whole file.
/usr/bin/perl -0pi -e "s{(<key>CFBundleVersion</key>\\s*<string>)[^<]*(</string>)}{\${1}$BUILD\$2}" "$PLIST"
[[ "$(/usr/bin/plutil -extract CFBundleVersion raw "$PLIST")" == "$BUILD" ]] || { echo "Couldn't set CFBundleVersion to $BUILD." >&2; exit 70; }
git add "$PLIST"
git commit -q -m "Build $BUILD ($VERSION)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"

export SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Daniel McCullum (6RTKH54L72)}"
APP="$("$ROOT/Scripts/build-app.sh" | tail -n 1)"
"$ROOT/../DMKit/tools/release-app.sh" "$APP" "$ROOT/dist"

git tag -a "$TAG" -m "Granular $VERSION (build $BUILD)"
echo "Tagged $TAG at $(git rev-parse --short HEAD). Not pushed."
