#!/usr/bin/env python3
"""Disassemble whole functions around audio import call sites.

`analyze_audio.py` decodes a fixed window backwards from each `call [IAT]`,
which can start mid-instruction. This script takes the other route: it finds
the containing function in the lift catalog and disassembles from the real
entry point, so every call site is seen with correct instruction boundaries
and its full argument setup.

Usage:
    python tools/audio_call_sites.py --import mciSendCommandA
    python tools/audio_call_sites.py --import mciSendCommandA --function 0x456d80
"""

import argparse
import json
import os

import pefile
from capstone import Cs, CS_ARCH_X86, CS_MODE_32

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(HERE)

MCI_MSG = {
    0x0803: "MCI_OPEN",
    0x0804: "MCI_CLOSE",
    0x0806: "MCI_PLAY",
    0x0808: "MCI_STOP",
    0x0809: "MCI_PAUSE",
    0x080A: "MCI_RESUME",
    0x080B: "MCI_SEEK",
    0x080C: "MCI_STATUS",
    0x080D: "MCI_SET",
    0x0810: "MCI_INFO",
    0x0811: "MCI_GETDEVCAPS",
    0x0813: "MCI_SYSINFO",
}
MCI_ITEM = {
    1: "MCI_STATUS_LENGTH",
    2: "MCI_STATUS_POSITION",
    3: "MCI_STATUS_NUMBER_OF_TRACKS",
    4: "MCI_STATUS_MODE",
    5: "MCI_STATUS_MEDIA_PRESENT",
    6: "MCI_STATUS_TIME_FORMAT",
    7: "MCI_STATUS_READY",
    8: "MCI_STATUS_CURRENT_TRACK",
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--import", dest="imp", default="mciSendCommandA")
    ap.add_argument("--function", default=None, help="only this function VA")
    ap.add_argument("--context", type=int, default=12)
    ap.add_argument("--module", default="DAYTONA.EXE")
    args = ap.parse_args()

    game_dir = os.environ.get("GAME_DIR", r"E:\temp\daytona_usa")
    path = os.path.join(game_dir, args.module)
    pe = pefile.PE(path, fast_load=True)
    pe.parse_data_directories(
        directories=[pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_IMPORT"]]
    )
    data = open(path, "rb").read()
    base = pe.OPTIONAL_HEADER.ImageBase

    iat = None
    for entry in pe.DIRECTORY_ENTRY_IMPORT:
        for imp in entry.imports:
            if imp.name and imp.name.decode() == args.imp:
                iat = imp.address
    if iat is None:
        raise SystemExit(f"{args.imp} not imported")

    def off_to_va(off):
        for s in pe.sections:
            if s.PointerToRawData <= off < s.PointerToRawData + s.SizeOfRawData:
                return base + s.VirtualAddress + (off - s.PointerToRawData)
        return None

    def va_to_off(va):
        rva = va - base
        for s in pe.sections:
            if s.VirtualAddress <= rva < s.VirtualAddress + s.SizeOfRawData:
                return s.PointerToRawData + (rva - s.VirtualAddress)
        return None

    import struct

    pat = b"\xff\x15" + struct.pack("<I", iat)
    sites = []
    start = 0
    while True:
        i = data.find(pat, start)
        if i < 0:
            break
        va = off_to_va(i)
        if va is not None:
            sites.append(va)
        start = i + 1

    catalog = json.load(open(os.path.join(PROJECT, "analysis", "daytona_functions.json")))
    funcs = catalog["functions"]

    md = Cs(CS_ARCH_X86, CS_MODE_32)

    def func_of(va):
        best = None
        for f in funcs:
            if f["address"] <= va < max(f["end"], f["address"] + 4):
                if best is None or f["address"] > best["address"]:
                    best = f
        return best

    seen = set()
    for site in sorted(sites):
        f = func_of(site)
        if f is None:
            print(f"\n!! {hex(site)} not inside a catalogued function")
            continue
        if args.function and int(args.function, 0) != f["address"]:
            continue
        key = (f["address"], site)
        if key in seen:
            continue
        seen.add(key)

        off = va_to_off(f["address"])
        size = min(f["end"] - f["address"] + 16, 4000)
        code = data[off:off + size]
        insns = list(md.disasm(code, f["address"]))
        idx = next((n for n, i in enumerate(insns) if i.address == site), None)
        if idx is None:
            continue
        print(f"\n=== {f['name']} @ {f['address_hex']}  (call site {hex(site)}) ===")
        for i in insns[max(0, idx - args.context):idx + 1]:
            note = ""
            if i.mnemonic == "call":
                note = "   <<<<<<"
            elif i.mnemonic == "push" and i.op_str.startswith("0x"):
                v = int(i.op_str, 16)
                if v in MCI_MSG:
                    note = f"   ; {MCI_MSG[v]}"
                elif v <= 0x20 and v > 0:
                    note = f"   ; flags? {v}"
            print(f"   {hex(i.address)}  {i.bytes.hex():<12} {i.mnemonic:<8} {i.op_str}{note}")


if __name__ == "__main__":
    main()
