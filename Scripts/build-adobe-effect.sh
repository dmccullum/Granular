#!/bin/zsh
# Builds Granular.plugin, the Premiere Pro and After Effects effect, into
# dist/adobe. Pass --install to copy it into Adobe's shared MediaCore
# plug-ins folder, which both apps read.
#
# Needs the After Effects SDK (Adobe's download, not in this repository)
# unpacked at ThirdParty/AdobeSDK/AfterEffectsSDK, or AE_SDK set to it.
set -euo pipefail

ROOT=${0:A:h:h}
SDK=${AE_SDK:-$ROOT/ThirdParty/AdobeSDK/AfterEffectsSDK/Examples}
OUT=$ROOT/dist/adobe
BUILD=$ROOT/.build/adobe-effect
PLUGIN=$OUT/Granular.plugin
INSTALL_DIR="/Library/Application Support/Adobe/Common/Plug-ins/7.0/MediaCore"

if [[ ! -f $SDK/Headers/AE_Effect.h ]]; then
    echo "After Effects SDK not found at $SDK (set AE_SDK)." >&2
    exit 1
fi

cd $ROOT
swift build -c release --product GranularEffectBridge
SWIFT_OUT=$(swift build -c release --show-bin-path)

rm -rf $BUILD $PLUGIN
mkdir -p $BUILD $PLUGIN/Contents/MacOS $PLUGIN/Contents/Resources

INCLUDES=(-I$SDK/Headers -I$SDK/Headers/SP -I$SDK/Util -I$SDK/Resources
          -I$ROOT/Sources/GranularEffectAPI/include -I$ROOT/Adobe/GranularEffect)
FLAGS=(-arch arm64 -mmacosx-version-min=26.0 -O2 -fvisibility=hidden -Wno-deprecated-declarations
       -Wno-unused-parameter -Wno-c++11-narrowing)

xcrun clang++ -std=c++17 -fobjc-arc ${FLAGS[@]} ${INCLUDES[@]} \
    -c Adobe/GranularEffect/GranularEffect.mm -o $BUILD/GranularEffect.o
xcrun clang++ -std=c++17 ${FLAGS[@]} ${INCLUDES[@]} -c $SDK/Util/Smart_Utils.cpp -o $BUILD/Smart_Utils.o
xcrun clang -x c ${FLAGS[@]} ${INCLUDES[@]} -c $SDK/Util/AEFX_SuiteHelper.c -o $BUILD/AEFX_SuiteHelper.o

SDKROOT=$(xcrun --show-sdk-path)
TOOLCHAIN_SWIFT=$(dirname $(xcrun --find swift))/../lib/swift/macosx
xcrun clang++ -arch arm64 -mmacosx-version-min=26.0 -bundle \
    $BUILD/GranularEffect.o $BUILD/Smart_Utils.o $BUILD/AEFX_SuiteHelper.o \
    $SWIFT_OUT/libGranularEffectBridge.a \
    -L$SDKROOT/usr/lib/swift -L$TOOLCHAIN_SWIFT -Wl,-rpath,/usr/lib/swift \
    -framework Foundation -framework Metal -framework CoreImage -framework AVFoundation \
    -framework CoreVideo -framework CoreMedia -framework UniformTypeIdentifiers -framework ImageIO \
    -o $PLUGIN/Contents/MacOS/Granular

xcrun Rez -useDF -d AE_OS_MAC -d __MACH__ -d AE_PROC_ARM64 -arch arm64 \
    -i $SDK/Headers -i $SDK/Resources -isysroot $SDKROOT \
    -o $PLUGIN/Contents/Resources/Granular.rsrc Adobe/GranularEffect/GranularEffectPiPL.r

cp Adobe/GranularEffect/Info.plist $PLUGIN/Contents/Info.plist
printf 'eFKTFXTC' > $PLUGIN/Contents/PkgInfo
cp -R $SWIFT_OUT/Granular_GranularCore.bundle $PLUGIN/Contents/Resources/
codesign --force --sign - --deep $PLUGIN

echo $PLUGIN

if [[ ${1:-} == --install ]]; then
    TARGET="$INSTALL_DIR/Granular.plugin"
    if [[ -w $TARGET ]]; then
        # Owned by this user after the first install: update in place, no sudo.
        rsync -a --delete $PLUGIN/ "$TARGET/"
    else
        sudo mkdir -p $INSTALL_DIR
        sudo rm -rf "$TARGET"
        sudo cp -R $PLUGIN "$INSTALL_DIR/"
        sudo chown -R $(id -un) "$TARGET"
    fi
    echo "Installed to $TARGET"
fi
