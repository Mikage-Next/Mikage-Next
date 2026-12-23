#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Rebuilds Engine/MikageEngines/Cargo.lock from the engines' own lock files.

The shared framework has one lock file for seven engines. Resolving it from
nothing would pick the newest release of every crate, versions no engine was
tested with. This takes the versions the engines lock instead; where two of
them lock compatible versions of a crate, Cargo can hold only one, so the
newer of the two is kept. Cargo then drops what the iOS build doesn't need.

Run it after an engine's Cargo.lock changed (an upstream sync, for example),
with the engine submodules checked out. It needs cargo.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CRATE = os.path.join(ROOT, "Engine/MikageEngines")
ENGINES = ("Siglus", "RFVP", "Ethornell", "Yuris", "CMVS", "SoftPAL", "Silky")
DEPENDENCY = re.compile(r' "([^"\n]+)",')


def field(package: str, name: str) -> "str | None":
    match = re.search(rf'^{name} = "(.*)"$', package, re.M)
    return match[1] if match else None


def order(version: str) -> list:
    """Sorts versions; a pre-release comes before its release."""
    core, _, pre = version.split("+")[0].partition("-")
    return [[int(part) for part in core.split(".")], not pre, pre]


def compatible(version: str) -> str:
    """The part of a version Cargo allows only one of."""
    if "-" in version.split("+")[0]:
        return version
    major, minor, patch = version.split("+")[0].split(".")
    if major != "0":
        return major
    return f"0.{minor}" if minor != "0" else f"0.0.{patch}"


def main() -> int:
    packages = {}
    for engine in ENGINES:
        with open(os.path.join(ROOT, f"Engine/{engine}Runtime/Source/Cargo.lock"), encoding="utf-8") as lock:
            for package in lock.read().split("[[package]]")[1:]:
                source = field(package, "source")
                # Without a source it is one of the engine's own crates;
                # Cargo adds those by itself.
                if source:
                    packages[field(package, "name"), field(package, "version"), source] = package.rstrip()

    chosen = {}
    for name, version, source in packages:
        if source.startswith("registry"):
            key = name, compatible(version)
            if key not in chosen or order(version) > order(chosen[key]):
                chosen[key] = version

    kept = {
        key: package for key, package in packages.items()
        if not key[2].startswith("registry") or chosen[key[0], compatible(key[1])] == key[1]
    }
    versions = {}
    for name, version, _ in kept:
        versions.setdefault(name, []).append(version)

    def dependency(match: "re.Match") -> str:
        name, *rest = match[1].split(" ")
        if not rest:
            # Unambiguous in its engine, no longer here: let Cargo resolve it.
            return match[0] if len(versions.get(name, [])) < 2 else ""
        rest[0] = chosen.get((name, compatible(rest[0])), rest[0])
        return ' "' + " ".join([name, *rest]) + '",'

    path = os.path.join(CRATE, "Cargo.lock")
    with open(path, "w", encoding="utf-8") as lock:
        lock.write("version = 4\n\n")
        for _, package in sorted(kept.items()):
            lock.write("[[package]]" + DEPENDENCY.sub(dependency, package) + "\n\n")

    subprocess.run(
        ["cargo", "metadata", "--manifest-path", os.path.join(CRATE, "Cargo.toml"), "--format-version", "1"],
        check=True, stdout=subprocess.DEVNULL,
    )
    with open(path, encoding="utf-8") as lock:
        names = re.findall(r'^name = "(wgpu|naga)"$', lock.read(), re.M)
    if sorted(names) != ["naga", "wgpu"]:
        print("The engines ask for different versions of wgpu; the framework would hold each.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
