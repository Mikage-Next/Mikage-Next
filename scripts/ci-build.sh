#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

# Builds the named frameworks that build/ doesn't hold yet, side by side, for
# the iOS workflow. Each one's output goes to build/<name>-build.log and is
# printed when it ends. build/.built-<name> marks the ones built here, which
# the workflow then saves to its cache.
#
# usage: ci-build.sh sdl3 ffmpeg ...

cd "$(dirname "$0")/.."
mkdir -p build

# Artemis and BSXX build in target folders of their own, whose cache may be
# older than the engines' one.
in_shared_framework() {
    case "$1" in
        Engine/ArtemisRuntime/*|Engine/BSXXRuntime/*) return 1 ;;
    esac
}

# Cargo takes a source file for changed when it is newer than the last build,
# and a fresh checkout makes every file new. When the Cargo cache was made
# with the same commit of an engine, date that engine's files back, so that
# only the engines that changed are compiled again.
date_back_unchanged_engines() {
    local revisions=build/engines/target/revisions
    local path revision
    if [[ -f "${revisions}" ]]; then
        while read -r revision path; do
            in_shared_framework "${path}" || continue
            if [[ "$(git rev-parse "HEAD:${path}" 2>/dev/null)" == "${revision}" ]]; then
                echo "${path} is unchanged since the cached build."
                find "${path}" -type f -exec touch -t 202001010000 {} +
            fi
        done < "${revisions}"
    fi
    mkdir -p "$(dirname "${revisions}")"
    for path in Engine/*Runtime/Source; do
        in_shared_framework "${path}" || continue
        echo "$(git rev-parse "HEAD:${path}") ${path}"
    done > "${revisions}"
}

framework() {
    case "$1" in
        metalangle) echo MetalANGLE ;;
        sdl3) echo SDL3 ;;
        ffmpeg) echo FFmpeg ;;
        libarchive) echo LibArchive ;;
        krkr) echo KRKRRuntime ;;
        ons) echo ONSRuntime ;;
        renpy) echo RenPyRuntime ;;
        artemis) echo ArtemisRuntime ;;
        bsxx) echo BSXXRuntime ;;
        engines) echo MikageEngines ;;
        *) echo "Unknown framework: $1" >&2; return 1 ;;
    esac
}

build() {
    local name="$1" script="scripts/build-$1-ios.sh" start="${SECONDS}" status=0
    [[ "${name}" == metalangle ]] && script=scripts/fetch-metalangle-ios.sh
    [[ "${name}" == engines ]] && date_back_unchanged_engines
    bash "${script}" > "build/${name}-build.log" 2>&1 || status=$?
    echo "::group::${name}: exit ${status} after $((SECONDS - start)) s"
    cat "build/${name}-build.log"
    echo "::endgroup::"
    if [[ "${status}" != 0 ]]; then
        echo "::error::${name} failed; its last lines follow."
        tail -n 60 "build/${name}-build.log"
        return "${status}"
    fi
    touch "build/.built-${name}"
    echo "Built ${name} in $((SECONDS - start)) s"
}

pids=()
for name in "$@"; do
    output="build/$(framework "${name}").xcframework"
    if [[ -e "${output}" ]]; then
        echo "${output} is cached."
    elif [[ "${name}" == metalangle ]]; then
        # A download the others need.
        build "${name}"
    else
        echo "Building ${name}..."
        build "${name}" &
        pids+=("$!")
    fi
done

failed=0
for pid in ${pids[@]+"${pids[@]}"}; do
    wait "${pid}" || failed=1
done
exit "${failed}"
