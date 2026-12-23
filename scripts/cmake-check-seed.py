#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Writes the feature-check results of one CMake build tree as a -C script.

Under the Xcode generator every check CMake runs (does this header exist, does
this flag work) starts an xcodebuild of its own and takes seconds; under Ninja
the same check with the same compiler and SDK takes a fraction of one. The
build scripts configure a throwaway Ninja tree first, and this turns its
answers into a cache script the Xcode configure starts from.

Only check results are copied, never paths, compilers or options, so whatever
is missing here is simply checked again.

usage: cmake-check-seed.py <build tree> <output.cmake>
"""
import re
import sys

# The help text CMake's own check modules give their results.
CHECKS = re.compile(
    r"^(Test |Have (symbol|include|includes|function|library|variable) |CHECK_TYPE_SIZE: |"
    r"Result of (TRY_COMPILE|try_compile\(\))|Have )"
)
ENTRY = re.compile(r"^([A-Za-z_][A-Za-z0-9_.+-]*):INTERNAL=(.*)$")


def main() -> int:
    tree, output = sys.argv[1:]
    help_text = ""
    seeds = []
    with open(f"{tree}/CMakeCache.txt", encoding="utf-8") as cache:
        for line in cache:
            line = line.rstrip("\n")
            if line.startswith("//"):
                help_text += line[2:]
                continue
            entry = ENTRY.match(line)
            if entry and CHECKS.match(help_text):
                name, value = entry.groups()
                # Facts about the compiler belong to the tree that found them.
                if not name.startswith(("CMAKE_", "_CMAKE", "FETCHCONTENT")) and "/" not in value and '"' not in value:
                    seeds.append(f'set({name} "{value}" CACHE INTERNAL "{help_text.split(chr(34))[0]}")\n')
            help_text = ""
    with open(output, "w", encoding="utf-8") as script:
        script.writelines(seeds)
    print(f"{len(seeds)} check results taken from {tree}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
