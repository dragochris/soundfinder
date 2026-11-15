#!/bin/bash
# Builds the SoundFinder Bridge instrument (VST3 and Audio Unit, Apple silicon) and installs it for this user.
# Usage: Bridge/build.sh           build and install
#        Bridge/build.sh --test    also check it: a small VST3 host, and Apple's auval
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SDK="$HERE/ThirdParty"
OUT="$HERE/build"
FLAGS=(-std=c++23 -arch arm64 -mmacosx-version-min=26.0 -O2 -fvisibility=hidden)

# The SDKs are fetched here, at fixed versions: VST3 interfaces (MIT), Apple's AudioUnitSDK (Apache 2.0).
mkdir -p "$SDK" "$OUT"
[ -d "$SDK/pluginterfaces" ] || git clone --depth 1 --branch v3.8.1_build_84 https://github.com/steinbergmedia/vst3_pluginterfaces "$SDK/pluginterfaces"
[ -d "$SDK/AudioUnitSDK" ] || git clone --depth 1 --branch AudioUnitSDK-1.4.0 https://github.com/apple/AudioUnitSDK "$SDK/AudioUnitSDK"
mkdir -p "$SDK/include"
ln -sfn ../pluginterfaces "$SDK/include/pluginterfaces"

bundle() {   # name of the bundle, its Info.plist, then what to compile
    local path="$OUT/$1" plist="$2"
    shift 2
    rm -rf "$path"
    mkdir -p "$path/Contents/MacOS"
    cp "$plist" "$path/Contents/Info.plist"
    printf 'BNDL????' > "$path/Contents/PkgInfo"
    clang++ "${FLAGS[@]}" -bundle "$@" -o "$path/Contents/MacOS/SoundFinder Bridge"
    codesign --force --sign - "$path"
}

# the window (bridge_view.mm): its classes get a name of their own in each bundle
VIEW=(-fobjc-arc "$HERE/shared/bridge_view.mm" -framework AppKit)

bundle "SoundFinder Bridge.vst3" "$HERE/vst3/Info.plist" -I"$SDK/include" -DSF_VIEW=SFBridgeViewVST3 \
    "$HERE/vst3/bridge_vst3.cpp" "$SDK/pluginterfaces/base/funknown.cpp" "${VIEW[@]}" -framework CoreFoundation

bundle "SoundFinder Bridge.component" "$HERE/au/Info.plist" -I"$SDK/AudioUnitSDK/include" \
    -DSF_VIEW=SFBridgeViewAU -DSF_VIEW_FACTORY=SFBridgeViewFactoryAU \
    "$HERE/au/bridge_au.cpp" "$SDK"/AudioUnitSDK/src/AudioUnitSDK/*.cpp "${VIEW[@]}" \
    -framework AudioToolbox -framework AudioUnit -framework CoreAudio -framework CoreFoundation

VST3="$HOME/Library/Audio/Plug-Ins/VST3"
AU="$HOME/Library/Audio/Plug-Ins/Components"
mkdir -p "$VST3" "$AU"
rm -rf "$VST3/SoundFinder Bridge.vst3" "$AU/SoundFinder Bridge.component"
cp -R "$OUT/SoundFinder Bridge.vst3" "$VST3/"
cp -R "$OUT/SoundFinder Bridge.component" "$AU/"
echo "Installed in $VST3 and $AU"

if [ "${1:-}" = "--test" ]; then
    clang++ "${FLAGS[@]}" -I"$SDK/include" "$HERE/test/host_vst3.cpp" "$SDK/pluginterfaces/base/funknown.cpp" \
        -framework CoreFoundation -o "$OUT/host_vst3"
    "$OUT/host_vst3" "$VST3/SoundFinder Bridge.vst3/Contents/MacOS/SoundFinder Bridge"
    auval -v aumu sfBr SFnd | tail -4
fi
