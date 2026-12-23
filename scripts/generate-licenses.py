#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Builds App/Licenses/: the open-source inventory the app shows on its About page.

Output (committed, bundled as a folder resource, see project.yml):

    App/Licenses/licenses.json            sections app / engines / libraries / crates / content
    App/Licenses/texts/<sha256[:16]>.txt  every licence text once, UTF-8, LF line ends,
                                          trailing whitespace stripped

Run it again after every upstream sync round (an engine submodule bump, a new
vcpkg baseline, a changed Cargo.lock) and commit the result:

    python3 scripts/generate-licenses.py --sources ~/licenses-src [--cargo-home ~/.cargo]
                                          [--report build/licenses-report.md] [--offline]

--sources is a folder with one checkout per name listed under "checkouts" in
scripts/licenses-manual.json, each at the commit this repository pins:

    app          (implicit: this repository)
    krkr_build   git ls-tree HEAD Engine/KRKRRuntime/Source        (Mikage-Next/krkrsdl3_build)
    krkr_core    git ls-tree <krkr_build> cpp                      (Mikage-Next/krkrsdl3)
    ons          git ls-tree HEAD Engine/ONSRuntime/Source         (Mikage-Next/OnscripterYuri)
    sdl2_compat  GIT_TAG in ons src/onsyuri_mikage/CMakeLists.txt  (Mikage-Next/sdl2-compat)
    artemis      git ls-tree HEAD Engine/ArtemisRuntime/Source
    renpy        git ls-tree HEAD Engine/RenPyRuntime/Source
    siglus, fvp, bgi, yuris, cmvs, softpal, silky, bsxx   the Rust engines'
                 Engine/{Siglus,RFVP,Ethornell,Yuris,CMVS,SoftPAL,Silky,BSXX}Runtime/Source

Make them with `git worktree add --detach <dir>/<name> <sha>` from a clone of
each repository (or `git submodule update --init` plus a copy). The script
warns about every checkout whose HEAD differs from the pin.

What it does:

  * engines, libraries and content come from scripts/licenses-manual.json
    (curated: C/C++ libraries vendored or downloaded by the build scripts,
    CPython and its packages, fonts, the SoundFont, ...). Each text is a file
    in a checkout, a file in scripts/license-texts/ (downloaded once from the
    "url" and kept), a canonical SPDX text (scripts/license-texts/<id>.txt),
    a section of Ren'Py's license.rst, an extract of a source header, or an
    inline text.
  * crates: for each Rust engine (the "cargo" key of its engine entry) it runs
    `cargo metadata` and `cargo tree -e normal --target aarch64-apple-ios -p <crate>`
    in the engine's workspace and keeps every crate that is linked into the
    iOS library: normal dependencies only (no build/dev dependencies, no
    proc-macro crates, nothing that only other targets or other features
    pull in), minus the engine's own workspace crates. Engines marked
    "shared" are linked together, so their versions come from the lock file
    of Engine/MikageEngines, not from their own. Duplicates are merged by
    name and version. A crate's texts are the LICENSE/COPYING/NOTICE files at
    its root (for git crates, up to the repository root); an SPDX id of its
    licence expression that no file covers is added from the canonical texts.
  * the report (--report) lists everything it could not resolve by itself.

Python 3 standard library only; cargo and git must be on PATH, and so must
curl (or Python's urllib is used) when scripts/license-texts/upstream/ misses
a file.
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import urllib.request

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SCRIPT_DIR)
TEXTS_DIR = os.path.join(SCRIPT_DIR, "license-texts")
MANUAL_PATH = os.path.join(SCRIPT_DIR, "licenses-manual.json")
OUT_DIR = os.path.join(REPO_ROOT, "App", "Licenses")
CARGO_TARGET = "aarch64-apple-ios"
SHARED_CRATE = "Engine/MikageEngines"
SECTIONS = ["app", "engines", "libraries", "crates", "content"]


class Unresolved(Exception):
    pass


unresolved = []  # (item id, message)


def note(item_id, message):
    unresolved.append((item_id, message))
    print("  ! %s: %s" % (item_id, message), file=sys.stderr)


def run(cmd, cwd=None, env=None, check=True):
    result = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if check and result.returncode != 0:
        raise RuntimeError("%s failed in %s:\n%s" % (" ".join(cmd), cwd, result.stderr[-2000:]))
    return result


# ---------------------------------------------------------------- text store

def normalise(text):
    text = text.replace("\ufeff", "").replace("\r\n", "\n").replace("\r", "\n")
    lines = [line.rstrip() for line in text.split("\n")]
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines) + "\n"


def decode(data):
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return data.decode("latin-1")


class TextStore:
    def __init__(self, out_dir):
        self.dir = os.path.join(out_dir, "texts")
        self.files = {}  # relative path -> bytes

    def add(self, text):
        data = normalise(text).encode("utf-8")
        name = hashlib.sha256(data).hexdigest()[:16]
        rel = "texts/%s.txt" % name
        self.files[rel] = data
        return rel

    def write(self):
        os.makedirs(self.dir, exist_ok=True)
        for existing in os.listdir(self.dir):
            if "texts/" + existing not in self.files:
                os.remove(os.path.join(self.dir, existing))
        for rel, data in self.files.items():
            path = os.path.join(os.path.dirname(self.dir), rel)
            if not os.path.exists(path) or open(path, "rb").read() != data:
                with open(path, "wb") as handle:
                    handle.write(data)


# ----------------------------------------------------------------- checkouts

class Checkouts:
    def __init__(self, sources, manual):
        self.sources = sources
        self.defs = manual["checkouts"]
        self.sha_cache = {}

    def root(self, name):
        if name == "app":
            return REPO_ROOT
        path = os.path.join(self.sources, name)
        if not os.path.isdir(path):
            raise Unresolved("checkout '%s' is missing under %s" % (name, self.sources))
        return path

    def head(self, name):
        if name not in self.sha_cache:
            if name == "app":
                self.sha_cache[name] = run(["git", "rev-parse", "HEAD"], cwd=REPO_ROOT).stdout.strip()
            else:
                result = run(["git", "rev-parse", "HEAD"], cwd=self.root(name), check=False)
                self.sha_cache[name] = result.stdout.strip() if result.returncode == 0 else ""
        return self.sha_cache[name]

    def short(self, name):
        sha = self.head(name)
        if not sha:
            raise Unresolved("checkout '%s' has no git HEAD" % name)
        return sha[:7]

    def expected(self, name):
        """The commit this repository pins for the checkout, or None."""
        definition = self.defs.get(name, {})
        if "submodule" in definition:
            out = run(["git", "ls-tree", "HEAD", definition["submodule"]], cwd=REPO_ROOT).stdout.split()
            return out[2] if len(out) >= 3 else None
        if "pin" in definition:
            return definition["pin"]
        if "parent" in definition:
            parent = self.root(definition["parent"])
            out = run(["git", "ls-tree", "HEAD", definition["path"]], cwd=parent, check=False).stdout.split()
            return out[2] if len(out) >= 3 else None
        return None

    def verify(self):
        for name in self.defs:
            definition = self.defs[name]
            path = os.path.join(self.sources, name)
            if not os.path.isdir(path):
                if not definition.get("optional"):
                    note("checkout:" + name, "missing under %s" % self.sources)
                continue
            expected = self.expected(name)
            actual = self.head(name)
            if expected and actual and expected != actual:
                note("checkout:" + name, "HEAD %s differs from the pinned %s" % (actual[:7], expected[:7]))

    def describe(self, name):
        if name == "app":
            return "Mikage-Next @ %s" % self.short("app")
        repo = self.defs.get(name, {}).get("repo", name)
        return "%s @ %s" % (repo, self.short(name))


# ------------------------------------------------------------ text resolving

PLACEHOLDER = re.compile(r"<(year|owner|copyright holders?|YEAR|COPYRIGHT HOLDER|dates|Copyright Holder)>", re.I)


def canonical_text(spdx, copyright=None, offline=False):
    path = os.path.join(TEXTS_DIR, spdx + ".txt")
    if not os.path.exists(path):
        if offline:
            raise Unresolved("no canonical text for %s" % spdx)
        download("https://raw.githubusercontent.com/spdx/license-list-data/main/text/%s.txt" % spdx, path)
    text = decode(open(path, "rb").read())
    lines = text.split("\n")
    placeholder = [i for i, line in enumerate(lines) if PLACEHOLDER.search(line)]
    if copyright:
        if placeholder:
            lines[placeholder[0]] = copyright
            for i in reversed(placeholder[1:]):
                del lines[i]
        else:
            lines = [copyright, ""] + lines
    else:
        for i in reversed(placeholder):
            del lines[i]
    return "\n".join(lines)


def download(url, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    data = None
    if shutil.which("curl"):
        result = subprocess.run(["curl", "-fsSL", "--retry", "3", "-m", "120", url], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if result.returncode == 0:
            data = result.stdout
    if data is None:
        try:
            with urllib.request.urlopen(url, timeout=120) as response:
                data = response.read()
        except Exception as error:  # noqa: BLE001 - any network failure is "unresolved"
            raise Unresolved("could not download %s (%s)" % (url, error))
    if not data.strip():
        raise Unresolved("empty download from %s" % url)
    with open(path, "wb") as handle:
        handle.write(data)


COMMENT_PREFIXES = [
    re.compile(r"^\s*/\*+\s?"),
    re.compile(r"^\s*\*\*\s?"),
    re.compile(r"^\s*\*+/?\s?"),
    re.compile(r"^\s*//+\s?"),
    re.compile(r"^\s*#+\s?"),
]


def strip_comment(line):
    for pattern in COMMENT_PREFIXES:
        if pattern.match(line):
            line = pattern.sub("", line, count=1)
            break
    return re.sub(r"\s*\*+/\s*$", "", line)


def find_line(lines, spec, begin=0):
    if isinstance(spec, int):
        return spec - 1
    pattern = re.compile(spec)
    for index in range(begin, len(lines)):
        if pattern.search(lines[index]):
            return index
    raise Unresolved("pattern %r not found" % spec)


def extract(root_dir, spec):
    path = os.path.join(root_dir, spec["path"])
    if not os.path.exists(path):
        raise Unresolved("%s is missing" % path)
    lines = decode(open(path, "rb").read()).split("\n")
    start = find_line(lines, spec["start"])
    end = find_line(lines, spec["end"], start) if not isinstance(spec["end"], int) else spec["end"] - 1
    if spec.get("end_exclusive"):
        end -= 1
    return "\n".join(strip_comment(line) for line in lines[start:end + 1])


SOURCES_ROOT = "."
HEADING = re.compile(r"^(=+|-+|~+)$")


def rst_section(root_dir, spec):
    path = os.path.join(root_dir, spec["path"])
    if not os.path.exists(path):
        raise Unresolved("%s is missing" % path)
    lines = decode(open(path, "rb").read()).split("\n")
    heading_at = []
    for index in range(len(lines) - 1):
        text = lines[index].strip()
        if text and not lines[index][0].isspace() and HEADING.match(lines[index + 1].strip()) and len(lines[index + 1].strip()) >= len(text) - 1:
            heading_at.append(index)
    def rank(index):
        return "=-~".index(lines[index + 1].strip()[0])

    for position, index in enumerate(heading_at):
        if lines[index].strip() == spec["section"]:
            stop = len(lines)
            for later in heading_at[position + 1:]:
                if rank(later) <= rank(index):
                    stop = later
                    break
            body = lines[index + 2:stop]
            body = [line for line in body if line.strip() != "::"]
            return textwrap.dedent("\n".join(body))
    raise Unresolved("section %r not found in %s" % (spec["section"], spec["path"]))


def resolve_text(spec, checkouts, offline):
    """Returns (text, description)."""
    if "checkout" in spec and "path" in spec:
        root_dir = checkouts.root(spec["checkout"])
        path = os.path.join(root_dir, spec["path"])
        if not os.path.exists(path):
            raise Unresolved("%s is missing in checkout '%s'" % (spec["path"], spec["checkout"]))
        label = spec.get("label") or spec["path"]
        return decode(open(path, "rb").read()), "%s in %s" % (label, checkouts.describe(spec["checkout"]))
    if "extract" in spec:
        inner = spec["extract"]
        text = extract(checkouts.root(inner["checkout"]), inner)
        label = spec.get("label") or "header of %s" % inner["path"]
        return text, "%s in %s" % (label, checkouts.describe(inner["checkout"]))
    if "rst" in spec:
        inner = spec["rst"]
        text = rst_section(checkouts.root(inner["checkout"]), inner)
        label = spec.get("label") or "section '%s' of %s" % (inner["section"], inner["path"])
        return text, "%s in %s" % (label, checkouts.describe(inner["checkout"]))
    if "file" in spec:
        path = os.path.join(TEXTS_DIR, spec["file"])
        if not os.path.exists(path):
            if "url" not in spec or offline:
                raise Unresolved("scripts/license-texts/%s is missing" % spec["file"])
            download(spec["url"], path)
        label = spec.get("label") or os.path.basename(spec["file"])
        where = spec.get("url") or "scripts/license-texts/" + spec["file"]
        return decode(open(path, "rb").read()), "%s from %s" % (label, where)
    if "canonical" in spec:
        text = canonical_text(spec["canonical"], spec.get("copyright"), offline)
        return text, "SPDX canonical text (%s)" % spec["canonical"]
    if "inline" in spec:
        return spec["inline"], spec.get("label", "curated notice")
    raise Unresolved("unknown text spec %r" % (spec,))


def resolve_item_texts(item, checkouts, store, offline):
    paths, descriptions = [], []
    for spec in item["texts"]:
        try:
            text, description = resolve_text(spec, checkouts, offline)
        except Unresolved as error:
            note(item["id"], str(error))
            continue
        rel = store.add(text)
        if rel not in paths:
            paths.append(rel)
        if description not in descriptions:
            descriptions.append(description)
    return paths, descriptions


def finish_item(item, paths, descriptions, extra_keys=()):
    source = "; ".join(descriptions)
    if item.get("source_note"):
        source = (source + " - " if source else "") + item["source_note"]
    if item.get("source"):
        source = item["source"]
    out = {"id": item["id"], "name": item["name"], "version": item["version"], "spdx": item["spdx"],
           "usedFor": item["usedFor"]}
    for key in extra_keys:
        if key in item:
            out[key] = item[key]
    out["source"] = source
    if item.get("homepage"):
        out["homepage"] = item["homepage"]
    out["texts"] = paths
    if not paths:
        note(item["id"], "no licence text could be resolved")
    if not item["spdx"] or item["spdx"].upper() == "UNKNOWN":
        note(item["id"], "no SPDX expression")
    return out


def resolve_version(item, checkouts):
    version = item["version"]
    if version.startswith("@sha:"):
        try:
            return checkouts.short(version[5:])
        except Unresolved as error:
            note(item["id"], str(error))
            return ""
    return version


def sort_key(item):
    parts = re.split(r"[.+\-]", item["version"])
    numbers = tuple(int(p) if p.isdigit() else -1 for p in parts)
    return (item["name"].casefold(), numbers, item["version"])


# ------------------------------------------------------------------- crates

LICENSE_FILE = re.compile(r"^(LICEN[SC]E|COPYING|UNLICENSE|NOTICE|COPYRIGHT)([-_. ].*)?$", re.I)

SIGNATURES = {
    "MIT": [r"permission is hereby granted, free of charge"],
    "MIT-0": [r"permission is hereby granted, free of charge"],
    "Apache-2.0": [r"apache license", r"version 2\.0"],
    "BSD-3-Clause": [r"neither the name|the names of"],
    "BSD-2-Clause": [r"redistributions in binary form"],
    "ISC": [r"permission to use, copy, modify, and/or distribute"],
    "0BSD": [r"permission to use, copy, modify, and/or distribute"],
    "Zlib": [r"altered source versions must be plainly marked"],
    "MPL-2.0": [r"mozilla public license"],
    "Unicode-3.0": [r"unicode"],
    "Unicode-DFS-2016": [r"unicode"],
    "Unlicense": [r"unencumbered software released into the public domain"],
    "CC0-1.0": [r"cc0|creative commons"],
    "BSL-1.0": [r"boost software license"],
    "OFL-1.1": [r"sil open font license"],
    "GPL-3.0-or-later": [r"gnu general public license", r"version 3"],
    "GPL-3.0-only": [r"gnu general public license", r"version 3"],
    "GPL-2.0-only": [r"gnu general public license", r"version 2"],
    "GPL-2.0-or-later": [r"gnu general public license", r"version 2"],
    "LGPL-2.1-or-later": [r"lesser general public license"],
    "LGPL-2.1-only": [r"lesser general public license"],
    "CDLA-Permissive-2.0": [r"community data license agreement|cdla-permissive"],
    "Ubuntu-font-1.0": [r"ubuntu font licen[cs]e"],
}


def parse_expression(expression):
    """SPDX expression -> nested ('id', x) / ('and', [..]) / ('or', [..])."""
    tokens = re.findall(r"\(|\)|[^\s()]+", expression)
    position = 0

    def peek():
        return tokens[position] if position < len(tokens) else None

    def parse_or():
        nonlocal position
        nodes = [parse_and()]
        while peek() == "OR":
            position += 1
            nodes.append(parse_and())
        return nodes[0] if len(nodes) == 1 else ("or", nodes)

    def parse_and():
        nonlocal position
        nodes = [parse_atom()]
        while peek() == "AND":
            position += 1
            nodes.append(parse_atom())
        return nodes[0] if len(nodes) == 1 else ("and", nodes)

    def parse_atom():
        nonlocal position
        token = peek()
        position += 1
        if token == "(":
            node = parse_or()
            position += 1
            return node
        if peek() == "WITH":
            position += 2
        return ("id", token)

    return parse_or()


def missing_ids(node, covered):
    kind, value = node
    if kind == "id":
        return [] if covered(value) else [value]
    gathered = [missing_ids(child, covered) for child in value]
    if kind == "or":
        if any(not g for g in gathered):
            return []
    out = []
    for group in gathered:
        for spdx in group:
            if spdx not in out:
                out.append(spdx)
    return out


def license_files(directory, stop=None):
    """LICENSE-like files at directory; with stop, else in the nearest parent up to and including stop."""
    current = os.path.abspath(directory)
    stop = os.path.abspath(stop) if stop else None
    while True:
        found = sorted(f for f in os.listdir(current)
                       if LICENSE_FILE.match(f) and os.path.isfile(os.path.join(current, f))
                       and os.path.getsize(os.path.join(current, f)) < 400000)
        if found:
            return current, found
        if stop is None or current == stop or not current.startswith(stop + os.sep):
            return os.path.abspath(directory), []
        current = os.path.dirname(current)


def git_checkout_root(manifest_dir, cargo_home):
    base = os.path.join(cargo_home, "git", "checkouts")
    relative = os.path.relpath(manifest_dir, base)
    if relative.startswith(".."):
        return None
    parts = relative.split(os.sep)
    return os.path.join(base, parts[0], parts[1]) if len(parts) >= 2 else None


def parse_tree(text):
    root, adjacency, proc_macros, stack = None, {}, set(), []
    for line in text.splitlines():
        match = re.match(r"(\d+)\|(\S+) v(\S+)(.*)$", line)
        if not match:
            continue
        depth, key, rest = int(match.group(1)), (match.group(2), match.group(3)), match.group(4)
        if "(proc-macro)" in rest:
            proc_macros.add(key)
        stack = stack[:depth]
        if depth == 0:
            root = key
        else:
            adjacency.setdefault(stack[depth - 1], set()).add(key)
        adjacency.setdefault(key, set())
        stack.append(key)
    return root, adjacency, proc_macros


def reachable(root, adjacency, proc_macros):
    seen, todo = set(), [root]
    while todo:
        key = todo.pop()
        if key in seen or key in proc_macros:
            continue
        seen.add(key)
        todo.extend(adjacency.get(key, ()))
    return seen


def cargo_graph(workspace, package, features, env):
    """What a package links on iOS: (its key, adjacency, proc macros, {key: metadata})."""
    metadata = run(["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", CARGO_TARGET,
                    "--manifest-path", os.path.join(workspace, "Cargo.toml")], cwd=workspace, env=env)
    tree_cmd = ["cargo", "tree", "--locked", "--target", CARGO_TARGET, "-p", package, "-e", "normal",
                "--prefix", "depth", "-f", "|{p}"]
    if features:
        tree_cmd += ["--features", ",".join(features)]
    root, adjacency, proc_macros = parse_tree(run(tree_cmd, cwd=workspace, env=env).stdout)
    by_key = {}
    for entry in json.loads(metadata.stdout)["packages"]:
        # Past the links shared_workspace makes, which are gone later.
        entry["manifest_path"] = os.path.realpath(entry["manifest_path"])
        by_key.setdefault((entry["name"], entry["version"]), entry)
    return root, adjacency, proc_macros, by_key


def shared_workspace(manual, checkouts, directory):
    """Lays out Engine/MikageEngines with the checkouts beside it, where its
    manifest looks for them; returns the crate's folder."""
    for name, definition in manual["checkouts"].items():
        if os.path.isdir(os.path.join(checkouts.sources, name)) and "submodule" in definition:
            link = os.path.join(directory, definition["submodule"])
            os.makedirs(os.path.dirname(link))
            os.symlink(os.path.realpath(checkouts.root(name)), link)
    crate = os.path.join(directory, SHARED_CRATE)
    shutil.copytree(os.path.join(REPO_ROOT, SHARED_CRATE), crate, ignore=shutil.ignore_patterns("target"))
    return crate


def collect_crates(manual, checkouts, cargo_home):
    """Returns {(name, version): record} for every crate any Rust engine links on iOS."""
    env = dict(os.environ)
    env["CARGO_HOME"] = cargo_home
    records = {}
    labels_order = []
    shared = None  # the graph of the engines that are linked together
    for engine in manual["engines"]:
        cargo = engine.get("cargo")
        if not cargo:
            continue
        labels_order.append(cargo["label"])
        try:
            workspace = checkouts.root(cargo["checkout"])
        except Unresolved as error:
            note(engine["id"], "crates skipped: %s" % error)
            continue
        print("cargo: %s (%s)" % (engine["name"], cargo["package"]))
        if cargo.get("shared"):
            if shared is None:
                with tempfile.TemporaryDirectory(prefix="mikage-licenses-") as directory:
                    shared = cargo_graph(shared_workspace(manual, checkouts, directory), "mikage-engines", None, env)
            root, adjacency, proc_macros, by_key = shared
            root = next(key for key in adjacency[root] if key[0] == cargo["package"])
        else:
            root, adjacency, proc_macros, by_key = cargo_graph(workspace, cargo["package"], cargo.get("features"), env)
        members = run(["cargo", "metadata", "--format-version", "1", "--no-deps",
                       "--manifest-path", os.path.join(workspace, "Cargo.toml")], cwd=workspace, env=env)
        members = {(entry["name"], entry["version"]) for entry in json.loads(members.stdout)["packages"]}
        for key in sorted(reachable(root, adjacency, proc_macros)):
            package = by_key.get(key)
            if package is None:
                note("crate:%s" % key[0], "%s %s is in cargo tree but not in cargo metadata" % key)
                continue
            if package["source"] is None and key in members and key[0] not in manual["crates"]["path_crate_includes"]:
                continue  # the engine's own workspace crate: covered by the engine item
            record = records.setdefault(key, {"package": package, "labels": set(), "cargo_home": cargo_home})
            record["labels"].add(cargo["label"])
    return records, labels_order


def crate_item(key, record, manual, store, offline, multi_version):
    package, cargo_home = record["package"], record["cargo_home"]
    name, version = key
    item_id = "crate:%s@%s" % (name, version) if multi_version else "crate:%s" % name
    policy = manual["crates"]
    include = policy["path_crate_includes"].get(name)
    override = policy["overrides"].get(name, {})
    manifest_dir = os.path.dirname(package["manifest_path"])
    expression = package.get("license") or override.get("spdx")
    if expression:
        expression = policy["spdx_aliases"].get(expression, expression)
        expression = expression.replace("/", " OR ") if "/" in expression and " " not in expression else expression
    paths, descriptions = [], []

    def add(text, description):
        rel = store.add(text)
        if rel not in paths:
            paths.append(rel)
        if description not in descriptions:
            descriptions.append(description)

    if include:
        expression = include["spdx"]
        for spec in include["texts"]:
            try:
                text, description = resolve_text(spec, record["checkouts"], offline)
                add(text, description)
            except Unresolved as error:
                note(item_id, str(error))
        descriptions = descriptions + [include["source"]]
    else:
        source = package.get("source") or ""
        stop = git_checkout_root(manifest_dir, cargo_home) if source.startswith("git+") else None
        directory, files = license_files(manifest_dir, stop)
        if not files and package.get("license_file"):
            candidate = os.path.join(manifest_dir, package["license_file"])
            if os.path.exists(candidate):
                directory, files = os.path.dirname(candidate), [os.path.basename(candidate)]
        for extra in override.get("extra_files", []):
            candidate = os.path.join(manifest_dir, extra)
            if os.path.exists(candidate):
                files.append(os.path.relpath(candidate, directory))
        if source.startswith("git+"):
            where = "%s @ %s" % (re.sub(r"^git\+|\.git$", "", source.split("?")[0]).replace("https://github.com/", ""),
                                 source.split("#")[-1][:7])
        elif source:
            where = "crate %s %s" % (name, version)
        else:
            where = "path dependency %s of the engine checkout" % os.path.relpath(manifest_dir, SOURCES_ROOT)
        combined = ""
        for filename in files:
            text = decode(open(os.path.join(directory, filename), "rb").read())
            if len(text.strip()) < 64:
                continue  # dangling symlink stub or bare expression, not a licence text
            combined += "\n" + text
            add(text, "%s in %s" % (filename, where))
        if not expression:
            note(item_id, "crate declares no licence expression")
        else:
            lowered = combined.lower()
            ignore = set(override.get("ignore_ids", []))
            alias = override.get("id_alias", {})

            def covered(spdx):
                if spdx in ignore:
                    return True
                spdx = alias.get(spdx, spdx)
                patterns = SIGNATURES.get(spdx)
                return bool(patterns) and all(re.search(p, lowered) for p in patterns)

            for spdx in missing_ids(parse_expression(expression), covered):
                spdx = alias.get(spdx, spdx)
                try:
                    add(canonical_text(spdx, None, offline), "SPDX canonical text (%s; no licence file for it in the crate)" % spdx)
                except Unresolved as error:
                    note(item_id, "%s: %s" % (spdx, error))
        if override.get("note"):
            descriptions.append(override["note"])
    if not paths:
        note(item_id, "no licence text found")
    used = [label for label in record["label_order"] if label in record["labels"]]
    homepage = package.get("repository") or package.get("homepage") or ""
    out = {"id": item_id, "name": name, "version": version, "spdx": expression or "", "usedFor": ", ".join(used),
           "source": "; ".join(descriptions)}
    if homepage:
        out["homepage"] = homepage
    out["texts"] = paths
    if not out["spdx"]:
        note(item_id, "no SPDX expression")
    return out


# --------------------------------------------------------------------- main

def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--sources", required=True, help="folder holding the checkouts named in licenses-manual.json")
    parser.add_argument("--cargo-home", default=os.path.expanduser("~/.cargo"))
    parser.add_argument("--out", default=OUT_DIR)
    parser.add_argument("--report", help="write the list of unresolved items here (markdown)")
    parser.add_argument("--offline", action="store_true", help="never download; use only files already in scripts/license-texts/")
    args = parser.parse_args()

    manual = json.load(open(MANUAL_PATH, encoding="utf-8"))
    global SOURCES_ROOT
    SOURCES_ROOT = os.path.abspath(os.path.expanduser(args.sources))
    checkouts = Checkouts(os.path.abspath(os.path.expanduser(args.sources)), manual)
    checkouts.verify()
    store = TextStore(args.out)
    cargo_home = os.path.abspath(os.path.expanduser(args.cargo_home))

    sections = {name: [] for name in SECTIONS}
    for name in ("app", "engines", "libraries", "content"):
        for entry in manual[name]:
            item = dict(entry)
            item["version"] = resolve_version(item, checkouts)
            paths, descriptions = resolve_item_texts(item, checkouts, store, args.offline)
            extra = ("engine", "runtime") if name == "engines" else ()
            sections[name].append(finish_item(item, paths, descriptions, extra))
    sections["libraries"].sort(key=sort_key)
    sections["content"].sort(key=sort_key)

    records, labels_order = collect_crates(manual, checkouts, cargo_home)
    names = {}
    for (name, version) in records:
        names.setdefault(name, []).append(version)
    for key, record in records.items():
        record["label_order"] = labels_order
        record["checkouts"] = checkouts
    for key in sorted(records):
        sections["crates"].append(crate_item(key, records[key], manual, store, args.offline, len(names[key[0]]) > 1))
    sections["crates"].sort(key=sort_key)

    ids = [item["id"] for name in SECTIONS for item in sections[name]]
    duplicates = {i for i in ids if ids.count(i) > 1}
    if duplicates:
        raise SystemExit("duplicate item ids: %s" % sorted(duplicates))

    os.makedirs(args.out, exist_ok=True)
    store.write()
    document = {
        "generated": datetime.date.today().isoformat(),
        "appCommit": checkouts.short("app"),
        "sections": [{"id": name, "items": sections[name]} for name in SECTIONS],
    }
    with open(os.path.join(args.out, "licenses.json"), "w", encoding="utf-8") as handle:
        json.dump(document, handle, ensure_ascii=False, indent=2)
        handle.write("\n")

    total = 0
    for dirpath, _, filenames in os.walk(args.out):
        total += sum(os.path.getsize(os.path.join(dirpath, f)) for f in filenames)
    print("")
    for name in SECTIONS:
        print("%-10s %4d items" % (name, len(sections[name])))
    print("unique texts: %d" % len(store.files))
    print("total size of %s: %d bytes (%.2f MB)" % (os.path.relpath(args.out, REPO_ROOT), total, total / 1e6))
    print("unresolved: %d" % len(unresolved))
    if args.report:
        os.makedirs(os.path.dirname(os.path.abspath(args.report)), exist_ok=True)
        with open(args.report, "w", encoding="utf-8") as handle:
            handle.write("# Licence inventory: unresolved items\n\n")
            handle.write("Written by scripts/generate-licenses.py on %s (app commit %s).\n\n" % (document["generated"], document["appCommit"]))
            if not unresolved:
                handle.write("Nothing unresolved.\n")
            for item_id, message in unresolved:
                handle.write("- `%s`: %s\n" % (item_id, message))
    return 0


if __name__ == "__main__":
    sys.exit(main())
