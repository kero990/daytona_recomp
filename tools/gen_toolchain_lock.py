#!/usr/bin/env python3
"""Pin the pcrecomp checkout by file hash (it is not a git checkout)."""

import argparse
import datetime
import hashlib
import json
import os

PINNED_DIRS = (
    "cmake",
    "templates",
    "tools/pe",
    "tools/disasm",
    "tools/lift",
    "tools/classify",
    "tools/cpp",
    "runtime/compat",
    "runtime/recomp32",
    "runtime/recomp32_cpu",
    "runtime/win32hle",
)
PINNED_FILES = ("README.md", "LICENSE", "NOTICE")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pcrecomp", required=True, help="pcrecomp checkout root")
    ap.add_argument("--output", required=True, help="JSON lock file to write")
    args = ap.parse_args()

    root = os.path.abspath(args.pcrecomp)
    files = []
    for rel in PINNED_FILES + PINNED_DIRS:
        p = os.path.join(root, rel.replace("/", os.sep))
        if os.path.isfile(p):
            files.append(p)
        elif os.path.isdir(p):
            for base, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if d != "__pycache__")
                for name in sorted(names):
                    if name.endswith((".pyc", ".pyo")):
                        continue
                    files.append(os.path.join(base, name))

    entries = []
    for p in sorted(set(files)):
        rel = os.path.relpath(p, root).replace(os.sep, "/")
        entries.append(
            {"path": rel, "size": os.path.getsize(p), "sha256": sha256(p)}
        )

    out = {
        "toolchain": "pcrecomp",
        "root": os.path.basename(root),  # name only: the path is the user's business
        "pin_method": "sha256 (checkout is not a git repository)",
        "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "file_count": len(entries),
        "files": entries,
    }
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(out, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"[toolchain-lock] {len(entries)} files -> {args.output}")


if __name__ == "__main__":
    main()
