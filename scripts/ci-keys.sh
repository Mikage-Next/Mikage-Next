#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

# Prints the cache key of every framework the app embeds, as one JSON object.
# A key is a hash of what the framework is built from: its scripts, patches
# and submodule commits as git records them, so no submodule needs to be
# checked out, plus the keys of the frameworks it links. Documents don't count.
# What builds them on Linux (.github/actions/linux-frameworks) counts for all.
#
# usage: ci-keys.sh <Xcode version> <key prefix>

cd "$(dirname "$0")/.."
XCODE="$1"
PREFIX="$2"

# key <name> <extra text> <path>...
key() {
    local name="$1" extra="$2" path
    shift 2
    for path in "$@"; do
        if ! git rev-parse --verify --quiet "HEAD:${path}" >/dev/null; then
            echo "${path}, an input of ${name}, is not in the repository." >&2
            return 1
        fi
    done
    echo "${PREFIX}${name}-framework-xcode${XCODE}-$({
        echo "${extra}"
        git ls-tree -r HEAD -- "$@" .github/actions/linux-frameworks | grep -v '\.md$'
    } | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-40)"
}

S=scripts
# The scripts that can make simulator stubs source ios-slices.sh.
metalangle="$(key metalangle v1 $S/fetch-metalangle-ios.sh)"
sdl3="$(key sdl3 "${metalangle}" $S/build-sdl3-ios.sh $S/ios-slices.sh $S/cmake-check-seed.py Engine/SDL3)"
ffmpeg="$(key ffmpeg v1 $S/build-ffmpeg-ios.sh $S/ios-slices.sh Engine/FFmpeg)"
libarchive="$(key libarchive v1 $S/build-libarchive-ios.sh)"
krkr="$(key krkr "${sdl3} ${ffmpeg}" $S/build-krkr-ios.sh Engine/KRKRRuntime Engine/MikageSDLHost)"
ons="$(key ons "${sdl3} ${ffmpeg}" $S/build-ons-ios.sh $S/ios-slices.sh Engine/ONSRuntime)"
renpy="$(key renpy "${sdl3} ${ffmpeg}" $S/build-renpy-ios.sh $S/ios-slices.sh Engine/RenPyRuntime)"
artemis="$(key artemis "${ffmpeg}" $S/build-artemis-ios.sh $S/ios-slices.sh Engine/ArtemisRuntime)"
bsxx="$(key bsxx v1 $S/build-bsxx-ios.sh $S/ios-slices.sh Engine/BSXXRuntime)"
engines="$(key engines "${ffmpeg}" $S/build-engines-ios.sh $S/ios-slices.sh Engine/MikageEngines \
    Engine/SiglusRuntime Engine/RFVPRuntime Engine/EthornellRuntime Engine/YurisRuntime \
    Engine/CMVSRuntime Engine/SoftPALRuntime Engine/SilkyRuntime)"

separator="{"
for name in metalangle sdl3 ffmpeg libarchive krkr ons renpy artemis bsxx engines; do
    printf '%s"%s":"%s"' "${separator}" "${name}" "${!name}"
    separator=","
done
echo "}"
