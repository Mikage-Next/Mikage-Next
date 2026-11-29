#!/usr/bin/env python3
"""Extract the production PSB reader without its renderer/decompressor dependencies."""
import argparse
from pathlib import Path


def function(source, signature):
    start = source.index(signature)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    # These known reader functions contain no braces in string literals.
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--source", required=True, type=Path)
parser.add_argument("--output", required=True, type=Path)
parser.add_argument("--resource-output", required=True, type=Path)
args = parser.parse_args()
source = args.source.read_text(encoding="utf-8")
signatures = [
    "static bool ReadNulTerminatedBlock(",
    "tTJSVariant emotefile::root()",
    "void emotefile::EnsureTJSNameTable(",
    "void emotefile::EnsureTJSStringTable(",
    "tTJSVariant emotefile::readVariableFrameList(",
    "tTJSVariant emotefile::readAllObjs(",
    "uint32_t emotefile::readListInfo(",
    "void emotefile::refreshListInfo(",
    "bool emotefile::parseObject(",
    "bool emotefile::parseList(",
]
# The lazy script tree (EmoteLazyTrees + EmoteTreeSource) sits right before
# root(), which uses it.
lazy_start = source.index("static bool EmoteLazyTrees")
lazy_end = source.index("tTJSVariant emotefile::root()", lazy_start)
parts = [function(source, s) for s in signatures]
parts.insert(1, source[lazy_start:lazy_end])
args.output.write_text("// Generated from emotefile.cpp; do not edit.\n" +
                       "\n\n".join(parts) + "\n",
                       encoding="utf-8")
# The decoded bytes and their read-only stream, which the lazy tree shares.
resource_start = source.index("struct EmoteDecodedResource")
resource_end = source.index("using EmoteDecodedCache", resource_start)
args.resource_output.write_text("// Generated from emotefile.cpp; do not edit.\n" +
                                source[resource_start:resource_end], encoding="utf-8")
