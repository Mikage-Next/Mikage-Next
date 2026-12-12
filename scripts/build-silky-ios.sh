#!/usr/bin/env bash
set -euo pipefail

# Builds the pinned MikageSilky runtime (Silky, Rust) as
# SilkyRuntime.xcframework: one dynamic framework per SDK holding the
# silky-mobile cdylib. It needs a Rust toolchain with the iOS targets
# (rustup target add aarch64-apple-ios aarch64-apple-ios-sim), nothing else:
# the runtime draws with wgpu on Metal and the app pulls its sound. It is a
# framework of its own, as the other Rust engines pin other wgpu versions.
# Movies are decoded with the shared FFmpeg.xcframework the app embeds once
# for every engine (scripts/build-ffmpeg-ios.sh), so that must exist first.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SOURCE_DIR="${PROJECT_DIR}/Engine/SilkyRuntime/Source"
HEADER="${SOURCE_DIR}/platform/ios/include/silky_mobile.h"
BUILD_ROOT="${PROJECT_DIR}/build/silky"
OUTPUT="${PROJECT_DIR}/build/SilkyRuntime.xcframework"
DEPLOYMENT_TARGET="15.0"
CRATE="silky-mobile"
LIBRARY="silky_mobile"
FRAMEWORK_NAME="SilkyRuntime"

if [[ -e "${OUTPUT}" ]]; then
    echo "${OUTPUT} already exists; remove the generated build directory before rebuilding." >&2
    exit 1
fi

if [[ ! -f "${SOURCE_DIR}/Cargo.toml" || ! -f "${HEADER}" ]]; then
    echo "MikageSilky source submodule is missing. Run: git submodule update --init Engine/SilkyRuntime/Source" >&2
    exit 1
fi

FFMPEG_XCFRAMEWORK="${PROJECT_DIR}/build/FFmpeg.xcframework"
if [[ ! -f "${FFMPEG_XCFRAMEWORK}/ios-arm64/FFmpeg.framework/FFmpeg" || ! -f "${FFMPEG_XCFRAMEWORK}/ios-arm64-simulator/FFmpeg.framework/FFmpeg" ]]; then
    echo "Shared FFmpeg is missing. Run: bash scripts/build-ffmpeg-ios.sh" >&2
    exit 1
fi

command -v cargo >/dev/null 2>&1 || { echo "cargo not found; install Rust with rustup." >&2; exit 1; }

export IPHONEOS_DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET}"
export CARGO_TARGET_DIR="${BUILD_ROOT}/target"
# The fork leaves [profile.release] at Cargo's defaults (16 codegen units, no
# LTO). One unit with thin LTO makes the framework noticeably smaller.
export CARGO_PROFILE_RELEASE_LTO=thin CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1

build_slice() {
    local target="$1"
    local slice="$2"
    local sdk="$3"
    local ffmpeg_slice="$4"
    echo "Building ${CRATE} for ${target}"
    local sdk_path
    sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"

    # Only the dynamic library: its exports are the C API.
    SDKROOT="${sdk_path}" \
    SILKY_FFMPEG_FRAMEWORK="${FFMPEG_XCFRAMEWORK}/${ffmpeg_slice}/FFmpeg.framework" \
        cargo rustc --manifest-path "${SOURCE_DIR}/Cargo.toml" \
            -p "${CRATE}" --lib --release --locked --features ffmpeg \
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
#include "silky_mobile.h"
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
    <key>CFBundleIdentifier</key><string>moe.cheney233.mikage.SilkyRuntime</string>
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
    for symbol in silky_abi_version silky_last_error silky_set_log_callback silky_register_font silky_clear_fonts \
        silky_game_languages silky_open silky_screen_size silky_set_surface silky_detach_surface silky_step silky_pointer silky_wheel \
        silky_key silky_text silky_command silky_control_state silky_set_focused silky_audio silky_audio_sample_rate silky_audio_render silky_audio_release silky_close; do
        if ! nm -gU "${binary}" | grep " _${symbol}$" >/dev/null; then
            echo "${binary} does not export ${symbol}." >&2
            exit 1
        fi
    done
    if ! otool -L "${binary}" | grep "@rpath/FFmpeg.framework/FFmpeg" >/dev/null; then
        echo "${binary} does not link the shared FFmpeg.framework." >&2
        exit 1
    fi
}

build_slice aarch64-apple-ios ios-arm64 iphoneos ios-arm64
build_slice aarch64-apple-ios-sim ios-arm64-simulator iphonesimulator ios-arm64-simulator

# Drop local symbols: they only take space in the app (several MB per
# framework). Exported symbols, which the app and dyld use, stay.
for framework in "${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework" "${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework"; do
    strip -x "${framework}/$(basename "${framework}" .framework)"
done

xcodebuild -create-xcframework \
    -framework "${BUILD_ROOT}/ios-arm64/${FRAMEWORK_NAME}.framework" \
    -framework "${BUILD_ROOT}/ios-arm64-simulator/${FRAMEWORK_NAME}.framework" \
    -output "${OUTPUT}"

test -f "${OUTPUT}/Info.plist"
echo "Created ${OUTPUT}"
