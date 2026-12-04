#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/dist/Granular.app"
CONTENTS="$APP/Contents"
ICON_SOURCE_PACKAGE="$ROOT/AppIcon.icon"

cd "$ROOT"

if [[ ! -d "$ICON_SOURCE_PACKAGE" ]]; then
    echo "Missing canonical icon source: $ICON_SOURCE_PACKAGE" >&2
    exit 66
fi

# Shortcuts only finds App Intents through Metadata.appintents, which Xcode
# makes from the compile-time values the compiler records for these protocols.
# SwiftPM doesn't, so ask the compiler for them here (the same list Xcode uses)
# and run Xcode's extractor below. Release builds are whole-module, so this is
# one file; GranularCore writes it first and Granular overwrites it after.
INTENTS_DIR="$ROOT/.build/appintents"
mkdir -p "$INTENTS_DIR"
print -r -- '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","_GenerativeFunctionExtractable"]' \
    > "$INTENTS_DIR/protocols.json"

CONST_VALUES="$INTENTS_DIR/Granular.swiftconstvalues"
build_release() {
    swift build -c release \
        -Xswiftc -emit-const-values-path -Xswiftc "$CONST_VALUES" \
        -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file \
        -Xswiftc -Xfrontend -Xswiftc "$INTENTS_DIR/protocols.json"
}

build_release
# When GranularCore is recompiled and Granular isn't (after `swift test`, say),
# the file is left holding GranularCore's values, which name no intents.
# Compile Granular again so it writes its own.
if ! grep -q '"Granular\.' "$CONST_VALUES" 2>/dev/null; then
    touch "$ROOT/Sources/Granular/AppIntents.swift"
    build_release
fi

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT/.build/release/Granular" "$CONTENTS/MacOS/Granular"

print -rl -- "$ROOT"/Sources/Granular/*.swift > "$INTENTS_DIR/sources.txt"
print -r -- "$INTENTS_DIR/Granular.swiftconstvalues" > "$INTENTS_DIR/constvalues.txt"
xcrun appintentsmetadataprocessor \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
    --module-name Granular \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
    --platform-family macOS \
    --deployment-target 26.0 \
    --bundle-identifier "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ROOT/Resources/Info.plist")" \
    --target-triple "$(uname -m)-apple-macos26.0" \
    --binary-file "$CONTENTS/MacOS/Granular" \
    --source-file-list "$INTENTS_DIR/sources.txt" \
    --swift-const-vals-list "$INTENTS_DIR/constvalues.txt" \
    --output "$CONTENTS/Resources" \
    --compile-time-extraction \
    --deployment-aware-processing \
    --no-app-shortcuts-localization
if [[ ! -f "$CONTENTS/Resources/Metadata.appintents/extract.actionsdata" ]]; then
    echo "App Intents metadata wasn’t generated; Shortcuts won’t see Granular’s actions." >&2
    exit 70
fi
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
cp -R "$ROOT/Sources/GranularCore/FilmStocks" "$CONTENTS/Resources/FilmStocks"
# The CompileFilmKernels plugin puts the Metal kernels in GranularCore's resource
# bundle, which only resolves from the build folder. FilmRenderer looks in the
# app first.
KERNEL_LIBRARY=("$ROOT"/.build/release/Granular_GranularCore.bundle/**/FilmKernels-macosx.metallib(N))
if (( ${#KERNEL_LIBRARY} != 1 )); then
    echo "GranularCore's compiled Metal kernels weren't found." >&2
    exit 70
fi
cp "$KERNEL_LIBRARY[1]" "$CONTENTS/Resources/"
cp -R "$ROOT/Resources/Fonts" "$CONTENTS/Resources/Fonts"
cp "$ROOT/Resources/THIRD_PARTY_NOTICES.txt" "$CONTENTS/Resources/THIRD_PARTY_NOTICES.txt"
xcrun actool \
    "$ROOT/Resources/Assets.xcassets" \
    "$ICON_SOURCE_PACKAGE" \
    --compile "$CONTENTS/Resources" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --accent-color AccentColor \
    --output-partial-info-plist "$ROOT/.build/Granular-asset-info.plist"

# Icon Composer's macOS fallback can omit several legacy ICNS sizes. Finder
# still relies on those flattened renditions in ordinary folders, even though
# Assets.car contains the dynamic Default, Dark, and tintable icon stacks.
# Export the current Default appearance and build a complete ICNS alongside it.
ICON_TOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
ICON_SOURCE="$ROOT/.build/AppIcon-default.png"
ICONSET="$ROOT/.build/AppIcon-fallback.iconset"

"$ICON_TOOL" \
    "$ICON_SOURCE_PACKAGE" \
    --export-image \
    --output-file "$ICON_SOURCE" \
    --platform macOS \
    --rendition Default \
    --width 1024 \
    --height 1024 \
    --scale 1

rm -rf "$ICONSET"
mkdir -p "$ICONSET"
sips -z 16 16 "$ICON_SOURCE" --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64 "$ICON_SOURCE" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$ICON_SOURCE" --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_512x512.png" >/dev/null
cp "$ICON_SOURCE" "$ICONSET/icon_512x512@2x.png"
iconutil --convert icns --output "$CONTENTS/Resources/AppIcon.icns" "$ICONSET"

# Copied resources and generated icons can carry Finder metadata or resource
# forks that codesign rejects. Clean the assembled bundle before signing it.
/usr/bin/xattr -cr "$APP"

# SIGN_IDENTITY defaults to ad hoc ("-") for local builds. scripts/release.sh
# sets it to the Developer ID identity, which adds the hardened runtime and a
# secure timestamp. Nested code (frameworks, dylibs, helpers, XPC services) is
# signed first, deepest paths first, then the app itself; never --deep.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
fi

NESTED=(
    "$CONTENTS"/{Frameworks,PlugIns,XPCServices,Helpers,Library/LoginItems}/**/*(.N)
    "$CONTENTS"/{Frameworks,PlugIns,XPCServices,Helpers,Library/LoginItems}/**/*.(framework|appex|xpc|app)(/N)
)
for item in ${(On)NESTED}; do
    if [[ -d "$item" ]] || file -b "$item" | grep -q 'Mach-O'; then
        codesign "${SIGN_FLAGS[@]}" "$item"
    fi
done

# Sparkle goes in after the loop above, which would re-sign its XPC services without their entitlements.
"$ROOT/../DMKit/tools/embed-sparkle.sh" "$APP" "$ROOT/.build/release" "$SIGN_IDENTITY"

codesign "${SIGN_FLAGS[@]}" \
    --entitlements "$ROOT/Resources/Granular.entitlements" \
    "$APP"

codesign --verify --deep --strict "$APP"
echo "$APP"
