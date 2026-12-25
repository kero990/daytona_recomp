#!/usr/bin/env python3
"""Run pcrecomp's differential tester on a deterministic sample of lifted
DAYTONA.EXE functions and archive a machine-readable score.

The project's generator names functions recomp_d_*, while difftest expects
sub_*, so a working copy is rewritten into work/difftest/gen. The original
generated sources are never modified.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if os.path.dirname(os.path.abspath(__file__)) not in sys.path:
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import gamepaths


def parse_args():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pcrecomp",
                    default=os.environ.get("PCRECOMP", ""))
    ap.add_argument("--pe", default=gamepaths.resolve(
        os.environ.get("DAYTONA_GAME_DIR", "game"), "DAYTONA.EXE"))
    ap.add_argument("--gen", default=os.path.join(BASE, "src/recomp/gen"))
    ap.add_argument("--out", default=os.path.join(BASE, "config/difftest_baseline.json"))
    ap.add_argument("--cases", type=int, default=20)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--limit", type=int, default=24)
    return ap.parse_args()


def make_renamed_gen(src, dst):
    os.makedirs(dst, exist_ok=True)
    for f in os.listdir(dst):
        if f.endswith(".c"):
            os.remove(os.path.join(dst, f))
    count = 0
    for f in sorted(os.listdir(src)):
        if not f.endswith(".c"):
            continue
        text = open(os.path.join(src, f), encoding="utf-8", errors="ignore").read()
        with open(os.path.join(dst, f), "w", encoding="utf-8", newline="\n") as out:
            out.write(text.replace("recomp_d_", "sub_"))
        count += 1
    return count


def choose_vas(gen_dir, limit):
    sys.path.insert(0, os.path.join(ARGS.pcrecomp, "tools/lift"))
    import difftest  # noqa: E402

    bodies = difftest.gen_bodies(gen_dir)
    picked = []
    for va, body in sorted(bodies.items()):
        if not (0x00405000 <= va <= 0x00420000):
            continue
        if any(token in body for token in ("POP32(", "RECOMP_ICALL", "RECOMP_CALL")):
            continue
        nlines = len(body.splitlines())
        if not (5 <= nlines <= 120):
            continue
        picked.append(f"0x{va:08X}")
        if len(picked) >= limit:
            break
    if not picked:
        raise SystemExit("no suitable functions found in the generated sources")
    return picked


def main():
    global ARGS
    ARGS = parse_args()
    work_gen = os.path.join(BASE, "work/difftest/gen")
    count = make_renamed_gen(ARGS.gen, work_gen)
    vas = choose_vas(work_gen, ARGS.limit)

    cmd = [
        sys.executable,
        os.path.join(ARGS.pcrecomp, "tools/lift/difftest.py"),
        "--pe", ARGS.pe,
        "--gen", work_gen,
        "--cases", str(ARGS.cases),
        "--seed", str(ARGS.seed),
        "-D", "DAYTONA_DIFFTEST",
        *vas,
    ]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=1200)
    print(proc.stdout, end="")

    results = []
    pattern = re.compile(r"^(ok|DIFF)\s+sub_([0-9A-F]{8}).*?(\d+)/(\d+) cases match")
    for line in proc.stdout.splitlines():
        m = pattern.match(line)
        if not m:
            continue
        label, hexva, good, total = m.groups()
        results.append({"va": "0x" + hexva, "ok": label == "ok",
                        "matched": int(good), "cases": int(total)})

    doc = {
        # relative names only: this file is committed, the paths are not
        "pe": os.path.basename(ARGS.pe),
        "gen": os.path.relpath(ARGS.gen, os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
        "renamed_files": count,
        "cases_per_function": ARGS.cases,
        "seed": ARGS.seed,
        "functions_tested": len(results),
        "functions_matched": sum(1 for r in results if r["ok"]),
        "cases_matched": sum(r["matched"] for r in results),
        "cases_total": sum(r["cases"] for r in results),
        "results": results,
    }
    os.makedirs(os.path.dirname(ARGS.out), exist_ok=True)
    with open(ARGS.out, "w", encoding="utf-8", newline="\n") as out:
        json.dump(doc, out, ensure_ascii=False, indent=2)
    print(f"\nsaved {ARGS.out}: {doc['functions_matched']}/{doc['functions_tested']} functions, "
          f"{doc['cases_matched']}/{doc['cases_total']} cases")
    return 0 if doc["functions_matched"] == doc["functions_tested"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
