#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

# Builds the seven Rust engines that draw with wgpu (Siglus, FVP, BGI, YU-RIS,
# CMVS, SoftPAL and Silky) as one MikageEngines.xcframework, so the app holds
# one copy of what they share. Engine/MikageEngines is the crate that links
# them; each engine's own C header is copied from its repository. It needs a
# Rust toolchain with the iOS targets
# (rustup target add aarch64-apple-ios aarch64-apple-ios-sim), Java (Ruffle,
# which plays BGI's Flash movies, builds its ActionScript library with it) and
# the shared FFmpeg.xcframework (scripts/build-ffmpeg-ios.sh).
#
# After changing an engine's dependencies, refresh the shared lock file:
# scripts/update-engines-lock.py.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${SCRIPT_DIR}/ios-slices.sh"
ENGINE_DIR="${PROJECT_DIR}/Engine"
CRATE_DIR="${ENGINE_DIR}/MikageEngines"
BUILD_ROOT="${PROJECT_DIR}/build/engines"
OUTPUT="${PROJECT_DIR}/build/MikageEngines.xcframework"
# Ruffle needs 15; the app itself needs 16.
DEPLOYMENT_TARGET="15.0"
FRAMEWORK_NAME="MikageEngines"
HEADERS=(
    "${CRATE_DIR}/include/mikage_engines.h"
    "${ENGINE_DIR}/SiglusRuntime/Source/platform/ios/SiglusLauncher/Headers/siglus.h"
    "${ENGINE_DIR}/RFVPRuntime/Source/platform/ios/RFVPLauncher/Headers/rfvp.h"
    "${ENGINE_DIR}/EthornellRuntime/Source/platform/ios/include/ethornell_ios.h"
    "${ENGINE_DIR}/EthornellRuntime/Source/platform/ios/include/ethornell_mikage.h"
    "${ENGINE_DIR}/YurisRuntime/Source/platform/ios/include/yuris_mobile.h"
    "${ENGINE_DIR}/CMVSRuntime/Source/platform/ios/include/cmvs_mobile.h"
    "${ENGINE_DIR}/SoftPALRuntime/Source/platform/ios/include/sena_mobile.h"
    "${ENGINE_DIR}/SilkyRuntime/Source/platform/ios/include/silky_mobile.h"
)

if [[ -e "${OUTPUT}" ]]; then
    echo "${OUTPUT} already exists; remove the generated build directory before rebuilding." >&2
    exit 1
fi

for header in "${HEADERS[@]}"; do
    if [[ ! -f "${header}" ]]; then
        echo "${header} is missing. Run: git submodule update --init" >&2
        exit 1
    fi
done

command -v cargo >/dev/null 2>&1 || { echo "cargo not found; install Rust with rustup." >&2; exit 1; }

FFMPEG_XCFRAMEWORK="${PROJECT_DIR}/build/FFmpeg.xcframework"
if [[ ! -f "${FFMPEG_XCFRAMEWORK}/ios-arm64/FFmpeg.framework/FFmpeg" || ! -f "${FFMPEG_XCFRAMEWORK}/ios-arm64-simulator/FFmpeg.framework/FFmpeg" ]]; then
    echo "Shared FFmpeg is missing. Run: bash scripts/build-ffmpeg-ios.sh" >&2
    exit 1
fi

export IPHONEOS_DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET}"
export CARGO_TARGET_DIR="${BUILD_ROOT}/target"

build_slice() {
    local target="$1"
    local slice="$2"
    local sdk="$3"
    local clang_target="$4"
    local platform="$5"
    local ffmpeg_framework="${FFMPEG_XCFRAMEWORK}/${slice}/FFmpeg.framework"
    local sdk_path
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    echo "Building ${FRAMEWORK_NAME} for ${target}"

    # H.264 for the UCI images some Siglus repacks put in .g00 files.
    local decoder="${BUILD_ROOT}/${slice}/H264Decoder.o"
    mkdir -p "${BUILD_ROOT}/${slice}"
    xcrun --sdk "${sdk}" clang -c -O2 -Wall -Werror \
        -target "${clang_target}" -isysroot "${sdk_path}" \
        -I "${ENGINE_DIR}/SiglusRuntime/Source/platform/ios/SiglusLauncher/Headers" \
        -I "${ffmpeg_framework}/Headers" \
        "${ENGINE_DIR}/SiglusRuntime/H264Decoder.c" -o "${decoder}"

    local link_args=()
    local arg
    for arg in "${decoder}" -F "$(dirname "${ffmpeg_framework}")" -framework FFmpeg; do
        link_args+=(-C "link-arg=${arg}")
    done

    SDKROOT="${sdk_path}" \
    SILKY_FFMPEG_FRAMEWORK="${ffmpeg_framework}" \
        cargo rustc --manifest-path "${CRATE_DIR}/Cargo.toml" \
            --lib --release --locked \
            --target "${target}" --crate-type cdylib \
            -- "${link_args[@]}"

    local dylib="${CARGO_TARGET_DIR}/${target}/release/libmikage_engines.dylib"
    if [[ ! -f "${dylib}" ]]; then
        echo "cargo did not produce ${dylib}." >&2
        exit 1
    fi

    local framework="${BUILD_ROOT}/${slice}/${FRAMEWORK_NAME}.framework"
    rm -rf "${framework}"
    mkdir -p "${framework}/Headers" "${framework}/Modules"
    cp "${dylib}" "${framework}/${FRAMEWORK_NAME}"
    install_name_tool -id "@rpath/${FRAMEWORK_NAME}.framework/${FRAMEWORK_NAME}" "${framework}/${FRAMEWORK_NAME}"
    cp "${HEADERS[@]}" "${framework}/Headers/"
    local header
    for header in "${HEADERS[@]}"; do
        echo "#include \"$(basename "${header}")\""
    done > "${framework}/Headers/${FRAMEWORK_NAME}.h"
    cat > "${framework}/Modules/module.modulemap" <<EOF
framework module ${FRAMEWORK_NAME} {
    umbrella header "${FRAMEWORK_NAME}.h"
    export *
}
EOF
    cat > "${framework}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>${FRAMEWORK_NAME}</string>
    <key>CFBundleIdentifier</key><string>moe.cheney233.mikage.MikageEngines</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>${FRAMEWORK_NAME}</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleSupportedPlatforms</key><array><string>${platform}</string></array>
    <key>MinimumOSVersion</key><string>${DEPLOYMENT_TARGET}</string>
</dict>
</plist>
EOF

    local binary="${framework}/${FRAMEWORK_NAME}"
    local exports
    exports="$(nm -gU "${binary}" | awk '{ print $NF }')"
    local symbol
    while read -r symbol; do
        if ! grep -qx "_${symbol}" <<<"${exports}"; then
            echo "${binary} does not export ${symbol}." >&2
            exit 1
        fi
    done < <(app_symbols)
    # FFmpeg comes from the shared framework, not a copy of its own.
    if ! otool -L "${binary}" | grep "@rpath/FFmpeg.framework/FFmpeg" >/dev/null; then
        echo "${binary} does not link the shared FFmpeg.framework." >&2
        exit 1
    fi
    if nm -U "${binary}" | grep -E " _avcodec_(open2|send_packet)$" >/dev/null; then
        echo "${binary} still contains its own FFmpeg." >&2
        exit 1
    fi

    # Drop local symbols: they only take space in the app. Exported symbols,
    # which the app and dyld use, stay.
    strip -x "${binary}"
    ls -l "${binary}"
}

# Every function the engines' headers declare and the app calls.
app_symbols() {
    cat "${HEADERS[@]}" | grep -oE '\b(mikage_engines|siglus|rfvp|ethornell|yuris|cmvs|sena_mobile|silky)_[a-z0-9_]+ *\(' \
        | tr -d ' (' | sort -u | while read -r symbol; do
            if grep -rqw --include='*.swift' "${symbol}" "${PROJECT_DIR}/App"; then echo "${symbol}"; fi
        done
}
if [[ -z "$(app_symbols)" ]]; then
    echo "The app calls none of the engines' functions?" >&2
    exit 1
fi

build_slice aarch64-apple-ios ios-arm64 iphoneos \
    "arm64-apple-ios${DEPLOYMENT_TARGET}" iPhoneOS
if simulator_stubs; then
    stub_simulator_framework "${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework" \
        "${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework" "${DEPLOYMENT_TARGET}"
else
    build_slice aarch64-apple-ios-sim ios-arm64-simulator iphonesimulator \
        "arm64-apple-ios${DEPLOYMENT_TARGET}-simulator" iPhoneSimulator
fi

xcodebuild -create-xcframework \
    -framework "${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework" \
    -framework "${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework" \
    -output "${OUTPUT}"

test -f "${OUTPUT}/Info.plist"
echo "Created ${OUTPUT}"
