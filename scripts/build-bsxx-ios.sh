#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

# Builds the pinned MikageBSXX runtime (BISHOP's BSXX engine, Rust) as
# BSXXRuntime.xcframework: one dynamic framework per SDK holding the
# bsxx-mobile cdylib. It needs a Rust toolchain with the iOS targets
# (rustup target add aarch64-apple-ios aarch64-apple-ios-sim), nothing else:
# the runtime draws on the CPU and hands the picture and its sound to the
# app, and its MPEG-1 movies are decoded by pl_mpeg (C, built by the cc
# crate), so it needs no FFmpeg.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${SCRIPT_DIR}/ios-slices.sh"
SOURCE_DIR="${PROJECT_DIR}/Engine/BSXXRuntime/Source"
HEADER="${SOURCE_DIR}/platform/ios/include/bsxx_mobile.h"
BUILD_ROOT="${PROJECT_DIR}/build/bsxx"
OUTPUT="${PROJECT_DIR}/build/BSXXRuntime.xcframework"
DEPLOYMENT_TARGET="15.0"
CRATE="bsxx-mobile"
LIBRARY="bsxx_mobile"
FRAMEWORK_NAME="BSXXRuntime"

if [[ -e "${OUTPUT}" ]]; then
    echo "${OUTPUT} already exists; remove the generated build directory before rebuilding." >&2
    exit 1
fi

if [[ ! -f "${SOURCE_DIR}/Cargo.toml" || ! -f "${HEADER}" ]]; then
    echo "MikageBSXX source submodule is missing. Run: git submodule update --init Engine/BSXXRuntime/Source" >&2
    exit 1
fi

command -v cargo >/dev/null 2>&1 || { echo "cargo not found; install Rust with rustup." >&2; exit 1; }

export IPHONEOS_DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET}"
export CARGO_TARGET_DIR="${BUILD_ROOT}/target"
# One codegen unit with thin LTO makes the framework noticeably smaller.
export CARGO_PROFILE_RELEASE_LTO=thin CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1

build_slice() {
    local target="$1"
    local slice="$2"
    local sdk="$3"
    echo "Building ${CRATE} for ${target}"
    local sdk_path
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"

    # Only the dynamic library: its exports are the C API.
    SDKROOT="${sdk_path}" \
        cargo rustc --manifest-path "${SOURCE_DIR}/Cargo.toml" \
            -p "${CRATE}" --lib --release --locked \
            --target "${target}" --crate-type cdylib

    local dylib="${CARGO_TARGET_DIR}/${target}/release/lib${LIBRARY}.dylib"
    if [[ ! -f "${dylib}" ]]; then
        echo "cargo did not produce ${dylib}." >&2
        exit 1
    fi

    local framework="${BUILD_ROOT}/${slice}/${FRAMEWORK_NAME}.framework"
    rm -rf "${framework}"
    mkdir -p "${framework}/Headers" "${framework}/Modules"
    cp "${dylib}" "${framework}/${FRAMEWORK_NAME}"
    install_name_tool -id "@rpath/${FRAMEWORK_NAME}.framework/${FRAMEWORK_NAME}" "${framework}/${FRAMEWORK_NAME}"
    cp "${HEADER}" "${framework}/Headers/"
    cat > "${framework}/Headers/${FRAMEWORK_NAME}.h" <<'EOF'
#include "bsxx_mobile.h"
EOF
    cat > "${framework}/Modules/module.modulemap" <<EOF
framework module ${FRAMEWORK_NAME} {
    umbrella header "${FRAMEWORK_NAME}.h"
    export *
}
EOF
    local platform="iPhoneOS"
    [[ "${sdk}" == "iphonesimulator" ]] && platform="iPhoneSimulator"
    cat > "${framework}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>${FRAMEWORK_NAME}</string>
    <key>CFBundleIdentifier</key><string>moe.cheney233.mikage.BSXXRuntime</string>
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
    for symbol in bsxx_abi_version bsxx_last_error bsxx_set_log_callback bsxx_register_font bsxx_clear_fonts \
        bsxx_probe bsxx_open bsxx_screen_size bsxx_step bsxx_frame bsxx_pointer bsxx_wheel bsxx_key bsxx_command \
        bsxx_control_state bsxx_set_focused bsxx_audio bsxx_audio_sample_rate bsxx_audio_render bsxx_audio_release bsxx_close; do
        if ! nm -gU "${binary}" | grep " _${symbol}$" >/dev/null; then
            echo "${binary} does not export ${symbol}." >&2
            exit 1
        fi
    done
}

build_slice aarch64-apple-ios ios-arm64 iphoneos
simulator_stubs || build_slice aarch64-apple-ios-sim ios-arm64-simulator iphonesimulator

# Drop local symbols: they only take space in the app (several MB per
# framework). Exported symbols, which the app and dyld use, stay.
DEVICE_FRAMEWORK="${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework"
SIMULATOR_FRAMEWORK="${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework"
BUILT_FRAMEWORKS=("${DEVICE_FRAMEWORK}")
simulator_stubs || BUILT_FRAMEWORKS+=("${SIMULATOR_FRAMEWORK}")
for framework in "${BUILT_FRAMEWORKS[@]}"; do
    strip -x "${framework}/$(basename "${framework}" .framework)"
done
if simulator_stubs; then
    stub_simulator_framework "${DEVICE_FRAMEWORK}" "${SIMULATOR_FRAMEWORK}" "${DEPLOYMENT_TARGET}"
fi

xcodebuild -create-xcframework \
    -framework "${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework" \
    -framework "${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework" \
    -output "${OUTPUT}"

test -f "${OUTPUT}/Info.plist"
echo "Created ${OUTPUT}"
