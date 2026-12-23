# SPDX-License-Identifier: GPL-3.0-or-later
# shellcheck shell=bash
# Helpers the engine build scripts share. Source it; it runs nothing.

# With MIKAGE_SIMULATOR_STUBS=1 the engines are built for the iPhone only, and
# the simulator half of each XCFramework is a stub: the same headers and the
# same exported names, but every function returns 0. That is enough for the
# app model tests, which start the app on a simulator and never open a game,
# and it halves the engine builds. CI sets it. To play games on a simulator,
# build without it.
simulator_stubs() {
    [[ "${MIKAGE_SIMULATOR_STUBS:-0}" == 1 ]]
}

# stub_simulator_framework <device framework> <simulator framework> <minimum iOS>
stub_simulator_framework() {
    local device="$1" simulator="$2" deployment_target="$3"
    local name work sdk_path
    name="$(basename "${device}" .framework)"
    work="$(mktemp -d)"
    sdk_path="$(xcrun --sdk iphonesimulator --show-sdk-path)"

    rm -rf "${simulator}"
    mkdir -p "${simulator}"
    # The interface only; a game's fonts and scripts have no use here.
    local part
    for part in Headers Modules Info.plist; do
        [[ -e "${device}/${part}" ]] && cp -R "${device}/${part}" "${simulator}/${part}"
    done
    plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "${simulator}/Info.plist"
    # Xcode notes the SDK it built with; those lines would say iphoneos.
    local key
    for key in DTPlatformName DTPlatformVersion DTPlatformBuild DTSDKName DTSDKBuild; do
        plutil -remove "${key}" "${simulator}/Info.plist" >/dev/null 2>&1 || true
    done

    # C names only: Swift reaches the engines through their C headers.
    nm -gU "${device}/${name}" | awk '
        $3 ~ /^__Z/ || $3 ~ /^_OBJC_/ || $3 ~ /[^A-Za-z0-9_]/ || NF != 3 { next }
        $2 == "T" { text[++functions] = $3; next }
        { data[++variables] = $3 }
        END {
            print ".text\n.p2align 2"
            for (i = 1; i <= functions; i++) print ".globl " text[i] "\n" text[i] ":"
            print "mov x0, #0\nmov x1, #0\nmovi v0.2d, #0000000000000000\nret"
            print ".data\n.p2align 4"
            for (i = 1; i <= variables; i++) print ".globl " data[i] "\n" data[i] ":\n.space 256"
        }' > "${work}/stub.s"
    if ! grep -q '^\.globl' "${work}/stub.s"; then
        echo "${device} exports nothing to make a simulator stub from." >&2
        exit 1
    fi
    xcrun --sdk iphonesimulator clang -dynamiclib \
        -target "arm64-apple-ios${deployment_target}-simulator" -isysroot "${sdk_path}" \
        -install_name "@rpath/${name}.framework/${name}" \
        "${work}/stub.s" -o "${simulator}/${name}"
    rm -rf "${work}"
    echo "Stubbed ${name} for the simulator: $(nm -gU "${simulator}/${name}" | wc -l | tr -d ' ') names"
}
