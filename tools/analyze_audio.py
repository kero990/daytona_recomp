#!/usr/bin/env python3
"""Locate and describe the audio-related import call sites in DAYTONA.EXE.

For every audio import (MCI, DirectSound, ACM) this prints each `call dword
ptr [IAT]` site together with the instructions leading up to it, so the
arguments can be read off directly: MCI needs dwMessage plus a parameter
block, DirectSound needs the IID pointer.

Usage:
    python tools/analyze_audio.py [--context 24] [--module DAYTONA.EXE]
"""

import argparse
import json
import os
import struct
import sys

import pefile
from capstone import Cs, CS_ARCH_X86, CS_MODE_32

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(HERE)

AUDIO_HINTS = ("mci", "sound", "wave", "aux", "acm", "mixer", "timeGetTime", "joy")

# MCI command messages (mmsystem.h)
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
MCI_FLAG = {
    0x00000002: "MCI_NOTIFY",
    0x00000100: "MCI_WAIT",
    0x00000200: "MCI_OPEN_SHAREABLE",
    0x00001000: "MCI_OPEN_TYPE",
    0x00002000: "MCI_OPEN_ALIAS",
    0x00004000: "MCI_OPEN_ELEMENT",
    0x00008000: "MCI_OPEN_TYPE_ID",
    0x00010000: "MCI_FROM",
    0x00020000: "MCI_TO",
    0x00000100: "MCI_STATUS_ITEM",
    0x00000004: "MCI_STATUS_ITEM(b)",
    0x00000001: "MCI_STATUS_ITEM(a)",
    0x00000200: "MCI_STATUS_START",
    0x00000002: "MCI_PLAY_NOTIFY",
}


def load_pe(path):
    pe = pefile.PE(path, fast_load=True)
    pe.parse_data_directories(
        directories=[
            pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_IMPORT"],
            pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT"],
        ]
    )
    return pe


def audio_imports(pe):
    out = {}
    for entry in getattr(pe, "DIRECTORY_ENTRY_IMPORT", []):
        dll = entry.dll.decode("ascii", "replace")
        for imp in entry.imports:
            if not imp.name:
                continue
            name = imp.name.decode("ascii", "replace")
            if any(h.lower() in name.lower() for h in AUDIO_HINTS) or "DSOUND" in dll.upper():
                out[imp.address] = (dll, name)
    return out


def va_to_off(pe, va):
    rva = va - pe.OPTIONAL_HEADER.ImageBase
    for s in pe.sections:
        if s.VirtualAddress <= rva < s.VirtualAddress + max(s.Misc_VirtualSize, s.SizeOfRawData):
            off = rva - s.VirtualAddress
            if off < s.SizeOfRawData:
                return s.PointerToRawData + off
    return None


def call_sites(pe, data, iat_va):
    """Find `call dword ptr [iat_va]` (FF 15) and direct jmp thunks."""
    pat = b"\xff\x15" + struct.pack("<I", iat_va)
    sites = []
    start = 0
    while True:
        i = data.find(pat, start)
        if i < 0:
            break
        sites.append(i)
        start = i + 1
    return sites


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--context", type=int, default=20)
    ap.add_argument("--module", default="DAYTONA.EXE")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    game_dir = os.environ.get("GAME_DIR", r"E:\temp\daytona_usa")
    path = os.path.join(game_dir, args.module)
    pe = load_pe(path)
    data = open(path, "rb").read()
    image_base = pe.OPTIONAL_HEADER.ImageBase

    imports = audio_imports(pe)
    md = Cs(CS_ARCH_X86, CS_MODE_32)
    md.detail = False

    report = {}
    for iat_va, (dll, name) in sorted(imports.items()):
        sites = call_sites(pe, data, iat_va)
        entries = []
        for off in sites:
            call_va = image_base + (off - va_to_off(pe, iat_va) + (off - off))  # placeholder
            # compute VA of the call instruction from the file offset
            call_va = None
            for s in pe.sections:
                if s.PointerToRawData <= off < s.PointerToRawData + s.SizeOfRawData:
                    call_va = image_base + s.VirtualAddress + (off - s.PointerToRawData)
                    break
            if call_va is None:
                continue
            back = 96
            start_off = off - back
            if start_off < 0:
                start_off = 0
            code = data[start_off:off + 6]
            start_va = call_va - (off - start_off)
            insns = list(md.disasm(code, start_va))
            # keep the last N instructions ending at the call
            tail = [i for i in insns if i.address <= call_va][-args.context:]
            entries.append(
                {
                    "call_va": hex(call_va),
                    "insns": [
                        {
                            "va": hex(i.address),
                            "mnemonic": i.mnemonic,
                            "op_str": i.op_str,
                            "bytes": i.bytes.hex(),
                        }
                        for i in tail
                    ],
                }
            )
        report[f"{dll}!{name}"] = {"iat": hex(iat_va), "sites": entries}

    if args.json:
        json.dump(report, sys.stdout, indent=2)
        return

    for key, info in report.items():
        print(f"\n=== {key}  (IAT {info['iat']}, {len(info['sites'])} call sites) ===")
        for n, site in enumerate(info["sites"], 1):
            print(f"  -- site {n} @ {site['call_va']}")
            for i in site["insns"]:
                mark = "  <<< CALL" if "call" in i["mnemonic"] else ""
                print(f"     {i['va']}  {i['mnemonic']:<8} {i['op_str']}{mark}")


if __name__ == "__main__":
    main()
