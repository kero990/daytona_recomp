#!/usr/bin/env python3
"""Upgrade lifted C to pcrecomp's RECOMP_LOCAL_REGS / RECOMP_X87_LOCAL model.

The pinned lift driver (tools/run_lift.py) calls pcrecomp's Lifter directly and
emits the older register-global prologue: guest registers and the x87 stack are
globals, so -O2 reloads them around every guest memory write. pcrecomp's own
generate.py emits a few extra lines that let the compiler keep registers and
the x87 top-of-stack in host registers:

  * RECOMP_REGS_LOCALS at the start of each function (loads l_eax..l_ebp and
    the local x87 shadow stack),
  * RECOMP_REGS_OUT(); before every return and at the fall-through end
    (flushes x87 locals to the ring and writes l_eax..l_ebp back),
  * _ST(i) / _STI(i) instead of _st[i] / g_st_i64[i].

The runtime macros RECOMP_CALL / RECOMP_ICALL / RECOMP_ITAIL already wrap their
own RECOMP_REGS_OUT/RECOMP_REGS_IN pairs, so no call sites need rewriting.
Compile every translation unit (host and lift) with -DRECOMP_LOCAL_REGS
-DRECOMP_X87_LOCAL -DRECOMP_X87_RING when using code produced by this script.
"""

import argparse
import glob
import os
import re
import shutil

FUNC_RE = re.compile(r"^void recomp_[a-z]_[0-9A-F]{8}\(void\) \{$", re.M)
ST_RE = re.compile(r"(?<![\w])_st\[(\d+)\]")
STI_RE = re.compile(r"(?<![\w])g_st_i64\[(\d+)\]")
RET_RE = re.compile(r"(?<![\w])return;")
ENTER_RE = re.compile(r"^    RECOMP_ENTER\(", re.M)


def transform(text):
    matches = list(FUNC_RE.finditer(text))
    if not matches:
        return text, 0
    out = [text[: matches[0].start()]]
    count = 0
    for idx, m in enumerate(matches):
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(text)
        header = m.group(0)
        body = text[m.end() : end]
        # One function ends at its first unindented closing brace.
        close = re.search(r"^\}", body, re.M)
        if not close:
            out.append(header + body)
            continue
        fn_body = body[: close.start()]
        tail = body[close.start() :]
        if "RECOMP_REGS_LOCALS" in fn_body:
            out.append(header + body)
            continue
        fn_body = ST_RE.sub(r"_ST(\1)", fn_body)
        fn_body = STI_RE.sub(r"_STI(\1)", fn_body)
        fn_body = RET_RE.sub("{ RECOMP_FUNC_EXIT(); RECOMP_REGS_OUT(); return; }", fn_body)
        fn_body = ENTER_RE.sub("    RECOMP_REGS_LOCALS\n\\g<0>", fn_body, count=1)
        # A trailing exit before the closing brace covers bodies that fall off
        # the end (an indirect jump whose target was unlifted).
        fn_body = fn_body.rstrip("\n") + "\n    RECOMP_FUNC_EXIT();\n    RECOMP_REGS_OUT();\n"
        out.append(header + fn_body + tail)
        count += 1
    return "".join(out), count


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("gen_dir", nargs="?", default="src/recomp/gen")
    ap.add_argument("--out", help="write transformed chunks to this directory instead of in place")
    ap.add_argument("--check", action="store_true",
                    help="only report which files would change")
    args = ap.parse_args()
    files = sorted(glob.glob(os.path.join(args.gen_dir, "recomp_0*.c")))
    if not files:
        ap.error(f"no generated chunks in {args.gen_dir}")
    if args.out:
        os.makedirs(args.out, exist_ok=True)
        for name in ("recomp_funcs.h", "recomp_dispatch.c", "image_layout.h"):
            src = os.path.join(args.gen_dir, name)
            if os.path.isfile(src):
                shutil.copyfile(src, os.path.join(args.out, name))
    total = 0
    for path in files:
        with open(path, encoding="utf-8", newline="") as f:
            src = f.read()
        dst, n = transform(src)
        total += n
        target = os.path.join(args.out, os.path.basename(path)) if args.out else path
        if dst == src:
            if args.out and not os.path.isfile(target):
                with open(target, "w", encoding="utf-8", newline="") as f:
                    f.write(src)
            continue
        print(f"{path}: {n} functions")
        if not args.check:
            with open(target, "w", encoding="utf-8", newline="") as f:
                f.write(dst)
    print(f"total {total} functions in {len(files)} chunks")


if __name__ == "__main__":
    main()
