#!/usr/bin/env python3
"""Prepare the build: verify the player's copy of the game, then lift it.

Nothing proprietary lives in this repository. The recompiled C is generated from
the player's own DAYTONA.EXE / RES_USA.DLL, which is why a fresh clone cannot be
built in one step:

    python3 tools/setup.py --game-dir game     # verify, then lift
    cmake -S . -B build                        # then compile as usual
    cmake --build build -j

What it does:

  1. locate the game directory (--game-dir, $DAYTONA_GAME_DIR, or ./game)
  2. check every file listed in config/fingerprints.json against its size and
     sha256, so a different release, a patched EXE or a truncated copy is caught
     here instead of producing subtly wrong code
  3. check the pcrecomp toolchain has the modules the lift imports
  4. run tools/run_lift.py, which writes src/recomp/gen/
  5. record what was used in config/game.json (a local file, not committed)

Exit codes: 0 ok, 2 no game directory, 3 fingerprint mismatch, 4 bad toolchain,
5 lift failed.
"""

import argparse
import hashlib
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import gamepaths
PROJECT = os.path.dirname(HERE)
FINGERPRINTS = os.path.join(PROJECT, "config", "fingerprints.json")
GEN_DIR = os.path.join(PROJECT, "src", "recomp", "gen")
ANALYSIS_DIR = os.path.join(PROJECT, "analysis")
GAME_RECORD = os.path.join(PROJECT, "config", "game.json")
LIFT_LOCK = os.path.join(PROJECT, "config", "lift.lock.json")

PCRECOMP_PARTS = (
    "tools/pe/pe_analyze.py",
    "tools/disasm/disasm32.py",
    "tools/lift/lift32.py",
    "runtime/win32hle",
)


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def md5_of(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def load_fingerprints():
    with open(FINGERPRINTS, encoding="utf-8") as f:
        return json.load(f)


def find_game_dir(cli):
    for cand in (cli, os.environ.get("DAYTONA_GAME_DIR"), os.path.join(PROJECT, "game")):
        if cand and gamepaths.exists(cand, "DAYTONA.EXE"):
            return os.path.abspath(cand)
    for cand in (cli, os.environ.get("DAYTONA_GAME_DIR"), os.path.join(PROJECT, "game")):
        if cand and os.path.isdir(cand):
            return os.path.abspath(cand)
    return None


def check_files(game_dir, specs, allow_unknown):
    """Return (ok, records). Prints a report either way."""
    ok = True
    records = []
    for spec in specs:
        path = gamepaths.resolve(game_dir, spec["name"])
        rec = {"name": spec["name"], "path": path}
        if not os.path.isfile(path):
            print(f"  {spec['name']:14s} MISSING  ({path})")
            ok = False
            rec["status"] = "missing"
            records.append(rec)
            continue

        size = os.path.getsize(path)
        digest = sha256_of(path)
        rec.update({"size": size, "sha256": digest, "md5": md5_of(path)})
        size_ok = size == spec["size"]
        hash_ok = digest == spec["sha256"]
        if size_ok and hash_ok:
            print(f"  {spec['name']:14s} ok       {size:>9,} bytes  {digest[:16]}…")
            rec["status"] = "ok"
        else:
            print(f"  {spec['name']:14s} MISMATCH {size:>9,} bytes  {digest[:16]}…")
            if not size_ok:
                print(f"  {'':14s}          expected {spec['size']:>9,} bytes")
            if not hash_ok:
                print(f"  {'':14s}          expected sha256 {spec['sha256']}")
                print(f"  {'':14s}          found    sha256 {digest}")
            rec["status"] = "mismatch"
            ok = False
        records.append(rec)
    return ok, records


def check_toolchain(root):
    missing = [p for p in PCRECOMP_PARTS if not os.path.exists(os.path.join(root, p))]
    if missing:
        print(f"  pcrecomp: {root}")
        for p in missing:
            print(f"    missing {p}")
        print("  point --pcrecomp (or $PCRECOMP) at a pcrecomp checkout")
        return False
    print(f"  pcrecomp: {root} ok")
    return True


def check_python_modules():
    try:
        import capstone  # noqa: F401
    except ImportError:
        print("  python: capstone is not installed - the lift disassembles with it")
        print(f"          {sys.executable} -m pip install capstone")
        return False
    print("  python: capstone ok")
    return True


def run_lift(pcrecomp, game_dir, clean):
    if clean and os.path.isdir(GEN_DIR):
        for name in os.listdir(GEN_DIR):
            if name.endswith((".c", ".h")):
                os.unlink(os.path.join(GEN_DIR, name))
    os.makedirs(ANALYSIS_DIR, exist_ok=True)
    cmd = [
        sys.executable,
        os.path.join(HERE, "run_lift.py"),
        "--pcrecomp", pcrecomp,
        "--game-dir", game_dir,
        "--analysis-dir", ANALYSIS_DIR,
        "--output", GEN_DIR,
    ]
    print("[setup] lifting: " + " ".join(cmd))
    rc = subprocess.call(cmd)
    if rc != 0:
        print(f"[setup] lift failed (exit {rc})")
        return False
    chunks = [n for n in sorted(os.listdir(GEN_DIR)) if n.startswith("recomp_") and n.endswith(".c")]
    print(f"[setup] {len(chunks)} C chunks in {os.path.relpath(GEN_DIR, PROJECT)}")
    return True


def count_functions():
    """Read the number of lifted functions back out of the generated header."""
    path = os.path.join(GEN_DIR, "recomp_funcs.h")
    n = 0
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                if line.startswith("void recomp_"):
                    n += 1
    except OSError:
        pass
    return n


def check_lift_against_lock():
    """Compare the generated tree with config/lift.lock.json.

    The lock holds counts and hashes of the translation this project was tested
    with. Same EXE plus same toolchain gives byte-identical output, so a
    difference means one of the two moved.
    """
    try:
        with open(LIFT_LOCK, encoding="utf-8") as f:
            lock = json.load(f)
    except OSError:
        return True
    problems = []
    for name, key in (("recomp_funcs.h", "recomp_funcs_h_sha256"),
                      ("recomp_dispatch.c", "recomp_dispatch_sha256")):
        path = os.path.join(GEN_DIR, name)
        if os.path.isfile(path) and sha256_of(path) != lock.get(key):
            problems.append(name)
    chunks = [n for n in sorted(os.listdir(GEN_DIR)) if n.startswith("recomp_") and n.endswith(".c")]
    total = sum(os.path.getsize(os.path.join(GEN_DIR, n)) for n in chunks)
    if lock.get("generated_bytes") and total != lock["generated_bytes"]:
        problems.append(f"size {total:,} != {lock['generated_bytes']:,}")
    if problems:
        print("[setup] warning: the lift does not match config/lift.lock.json "
              f"({', '.join(problems)}).")
        print("          Same EXE and same pcrecomp produce byte-identical C, so either the "
              "toolchain moved or the generated tree is stale. Delete src/recomp/gen and "
              "lift again with --clean before trusting the binary.", file=sys.stderr)
        return False
    print("[setup] lift matches config/lift.lock.json")
    return True


def write_record(game_dir, pcrecomp, records, verified, functions, matches_lock):
    data = {
        "project": "daytona_recomp",
        "game_dir": game_dir,
        "pcrecomp_dir": pcrecomp,
        "verified": verified,
        "matches_lift_lock": matches_lock,
        "functions": functions,
        "files": [{k: v for k, v in r.items() if k != "path"} for r in records],
        "note": "Local record of what this working tree was built from. Not committed.",
    }
    with open(GAME_RECORD, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")


def main():
    # the lift is a child process writing straight to the terminal; keep our own
    # report in step with it instead of arriving in a block at the end
    try:
        sys.stdout.reconfigure(line_buffering=True)
    except AttributeError:
        pass
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--game-dir", default=None,
                    help="directory holding DAYTONA.EXE (default: $DAYTONA_GAME_DIR or ./game)")
    ap.add_argument("--pcrecomp", default=os.environ.get("PCRECOMP") or os.environ.get("PCRECOMP_DIR"),
                    help="pcrecomp checkout (default: $PCRECOMP)")
    ap.add_argument("--check-only", action="store_true",
                    help="verify the game files and stop before lifting")
    ap.add_argument("--allow-unknown", action="store_true",
                    help="lift even if the fingerprints do not match (untested)")
    ap.add_argument("--clean", action="store_true",
                    help="delete previously generated C before lifting")
    args = ap.parse_args()

    fps = load_fingerprints()
    game_dir = find_game_dir(args.game_dir)
    if not game_dir or not os.path.isdir(game_dir):
        print("setup: no game directory.", file=sys.stderr)
        print("  Put your own copy of the game in ./game (DAYTONA.EXE, RES_USA.DLL and the\n"
              "  data files next to them), or pass --game-dir / set DAYTONA_GAME_DIR.\n"
              "  This project ships none of those files.", file=sys.stderr)
        return 2

    print(f"[setup] {fps['title']} - {fps['release']}")
    print(f"[setup] game directory: {game_dir}")
    ok, records = check_files(game_dir, fps["files"], args.allow_unknown)

    for extra in fps.get("expected_but_not_verified", []):
        path = gamepaths.resolve(game_dir, extra["name"])
        if not os.path.isfile(path):
            print(f"  {extra['name']:14s} -- missing; {extra['why']}")

    if not ok and not args.allow_unknown:
        print("\nsetup: the game files do not match this port's fingerprints.", file=sys.stderr)
        print("  It is pinned to one release on purpose: the lift turns the EXE's code into\n"
              "  C, so a different build produces different functions. If you know you have\n"
              "  a version that works, --allow-unknown lifts it anyway and records that the\n"
              "  result is unverified.", file=sys.stderr)
        return 3

    pcrecomp = args.pcrecomp
    if not pcrecomp or not os.path.isdir(pcrecomp):
        print("setup: no pcrecomp checkout.", file=sys.stderr)
        print("  Pass --pcrecomp /path/to/pcrecomp or set PCRECOMP.", file=sys.stderr)
        return 4
    pcrecomp = os.path.abspath(pcrecomp)
    if not check_toolchain(pcrecomp):
        return 4

    if args.check_only:
        print("[setup] check only: fingerprints and toolchain look usable")
        return 0

    if not check_python_modules():
        print("setup: the lift needs capstone.", file=sys.stderr)
        return 4

    if not run_lift(pcrecomp, game_dir, args.clean):
        return 5

    functions = count_functions()
    print(f"[setup] {functions} functions lifted")
    matched = check_lift_against_lock()
    expected = None
    for spec in fps["files"]:
        if spec.get("lift", {}).get("total_functions"):
            expected = spec["lift"]["total_functions"]
    if expected and not ok:
        print(f"[setup] note: this release lifted {functions} functions; the pinned one has "
              f"{expected} - expected, since the file is not the pinned build")
    elif expected and functions != expected:
        print(f"[setup] warning: {functions} functions, fingerprint says {expected}. "
              "The toolchain may have changed; runs are still worth checking against "
              "tools/run_baseline.sh.", file=sys.stderr)

    write_record(game_dir, pcrecomp, records, ok, functions, matched)
    print("[setup] done. Now: cmake -S . -B build && cmake --build build -j")
    return 0


if __name__ == "__main__":
    sys.exit(main())
