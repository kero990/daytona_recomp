#!/usr/bin/env python3
"""Build the Win32 import bridge manifest for the Daytona lift.

Reads the pe_analyze JSON produced by pcrecomp for DAYTONA.EXE and
RES_USA.DLL, compares every import against the shim names actually registered
by runtime/win32hle, and writes a JSON manifest, a CSV checklist and a header
with prototypes for the shims the game still needs.
"""

import argparse
import csv
import datetime
import glob
import json
import os
import re

MODULE_FILES = (
    ("DAYTONA.EXE", "exe", "daytona_pe.json"),
    ("RES_USA.DLL", "resource_dll", "res_usa_pe.json"),
)

SHIM_RE = re.compile(r'\{\s*"([A-Za-z_][A-Za-z0-9_.#@]*)"\s*,')

# Manual triage for imports that win32hle does not register. Keys are the
# exact Win32 names from the import tables.
MISSING_TRIAGE = {
    "GetSystemDefaultLangID": {
        "priority": "low",
        "action": "Return 0x0409 (LANG_ENGLISH | SUBLANG_ENGLISH_US).",
        "note": "CRT locale query; no guest state to preserve.",
        "symbol": "daytona_k_GetSystemDefaultLangID",
    },
    "CharUpperBuffA": {
        "priority": "low",
        "action": "Uppercase ASCII bytes in place; return characters processed.",
        "note": "Reuse the byte loop from win32hle/user32.c u_CharUpperA.",
        "symbol": "daytona_u_CharUpperBuffA",
    },
    "EnumWindows": {
        "priority": "medium",
        "action": "Enumerate guest top-level windows via hle_call_guest; temporary stub returns TRUE.",
        "note": "Returning TRUE with no callbacks is safe only if the game does not search for an existing window.",
        "symbol": "daytona_u_EnumWindows",
    },
    "GetInputState": {
        "priority": "low",
        "action": "Return FALSE (0); upgrade later from the pending message queue.",
        "note": "Legacy query; usually ignored by the message loop.",
        "symbol": "daytona_u_GetInputState",
    },
    "GetWindowThreadProcessId": {
        "priority": "medium",
        "action": "Return a stable pseudo thread id and write a pseudo process id to lpdwProcessId.",
        "note": "Used by input/foreground logic; IDs only need to be consistent within the guest.",
        "symbol": "daytona_u_GetWindowThreadProcessId",
    },
    "acmMetrics": {
        "priority": "none",
        "action": "Done: answers ACM_METRIC_MAX_SIZE_FORMAT (18) and the count queries.",
        "note": "First step of DirectSound bring-up in sub_00452950; any error here aborts the sound engine.",
        "symbol": "daytona_acmMetrics",
    },
    "mciSendCommandA": {
        "priority": "high",
        "action": "Done: src/mci.c implements the CD device against a virtual CD of WAV tracks.",
        "note": "Eight call sites, all 4-argument stdcall: OPEN, SET(MSF), STATUS(tracks/length/position/mode), PLAY, STOP, CLOSE.",
        "symbol": "daytona_mciSendCommandA",
    },
}

# Calls that win32hle already answers but the title needs a project-specific
# override. The IAT slot is repointed after the normal bind.
OVERRIDES = {
    "MessageBoxA": {
        "iat_va": "0x011D84A0",
        "symbol": "daytona_MessageBoxA",
        "setter": "daytona_set_messagebox_original",
        "reason": "CD-check dialog: answer IDRETRY to the insert-CD prompt, forward all other dialogs.",
    },
    "GetDriveTypeA": {
        "iat_va": "0x011D83EC",
        "symbol": "daytona_GetDriveTypeA",
        "reason": "Report C: as a CD-ROM so the disc scan succeeds.",
    },
    "_lopen": {
        "iat_va": "0x011D83E8",
        "symbol": "daytona__lopen",
        "reason": "Pretend GAME\\MINI\\DAYTONA.EXE exists on the emulated disc.",
    },
    "_lclose": {
        "iat_va": "0x011D83F0",
        "symbol": "daytona__lclose",
        "reason": "Accept the fake handle returned by the _lopen override.",
    },
}

COVERED_NOTES = {
    "WinHelpA": "Registered, but the help file is not part of the port path; expect a stub.",
    "mciGetErrorStringA": "Registered as a stub returning FALSE; its 3-arg stdcall pop matches all game call sites.",
    "mciSendCommandA": "Project MCI CD-audio device (src/mci.c) answering the game's 4-arg call sites; music comes from a virtual CD of WAV tracks.",
    "acmMetrics": "Project shim answering ACM_METRIC_MAX_SIZE_FORMAT; the sound engine aborts DirectSound without it.",
    "mciSendStringA": "Registered as a stub returning MMSYSERR_ERROR.",
    "GetPrivateProfileStringA": "Answers DAYTONA.INI through kernel32_ext.c.",
    "WritePrivateProfileStringA": "Answers DAYTONA.INI through kernel32_ext.c.",
    "joyGetPosEx": "win32hle winmm joystick shim; verify axis/button mapping with the game.",
    "timeGetTime": "win32hle winmm timer shim; drives game timing.",
}


def registered_shims(pcrecomp_root):
    """Names win32hle registers, plus the project's own shims.

    The project shims in src/*.c matter for the same reason: once one is
    registered, the import is no longer missing, and leaving it in the triage
    list hides that real work from the next person.
    """
    names = {}
    project_src = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src")
    patterns = [
        os.path.join(pcrecomp_root, "runtime", "win32hle", "*.c"),
        os.path.join(project_src, "*.c"),
    ]
    for pattern in patterns:
        for path in sorted(glob.glob(pattern)):
            with open(path, encoding="utf-8", errors="ignore") as f:
                for line in f:
                    for match in SHIM_RE.finditer(line):
                        names.setdefault(match.group(1).lower(), match.group(1))
    return names


def load_imports(analysis_dir):
    modules = []
    for file_name, role, json_name in MODULE_FILES:
        path = os.path.join(analysis_dir, json_name)
        with open(path, encoding="utf-8") as f:
            pe = json.load(f)
        modules.append((file_name, role, pe))
    return modules


def classify(dll):
    dll = (dll or "").lower()
    if "ddraw" in dll or "dsound" in dll or "msacm" in dll:
        return "directx"
    if "winmm" in dll:
        return "multimedia"
    if "kernel32" in dll:
        return "kernel"
    if "user32" in dll:
        return "user"
    if "gdi32" in dll:
        return "gdi"
    return "other"


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    project = os.path.dirname(here)

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pcrecomp",
                    default=os.environ.get("PCRECOMP", ""))
    ap.add_argument("--analysis-dir", default=os.path.join(project, "analysis"))
    ap.add_argument("--output-dir", default=os.path.join(project, "config"))
    ap.add_argument("--header", default=os.path.join(project, "src", "import_bridge.h"))
    args = ap.parse_args()

    shims = registered_shims(args.pcrecomp)
    modules_in = load_imports(args.analysis_dir)

    modules_out = []
    flat = []
    for file_name, role, pe in modules_in:
        imports_out = []
        for imp in pe["imports"]:
            name = imp["name"]
            key = name.lower()
            covered = key in shims
            triage = MISSING_TRIAGE.get(name, {})
            row = {
                "dll": imp["dll"],
                "name": name,
                "iat_rva": imp["iat_rva"],
                "category": classify(imp["dll"]),
                "status": "covered" if covered else "missing",
                "registered_as": shims.get(key) if covered else None,
                "priority": triage.get("priority", "none" if covered else "triage"),
                "action": triage.get("action", "" if covered else "Add a project-local shim."),
                "note": triage.get("note", COVERED_NOTES.get(name, "")),
            }
            imports_out.append(row)
            flat.append(
                {
                    "module": file_name,
                    "role": role,
                    "file_sha256": pe.get("sha1"),
                    **row,
                }
            )
        modules_out.append(
            {
                "file": file_name,
                "role": role,
                "image_base": pe["image_base"],
                "entry_point": pe["entry_point"],
                "import_count": len(imports_out),
                "imports": imports_out,
            }
        )

    missing = [row for row in flat if row["status"] == "missing"]
    manifest = {
        "schema": "daytona.import_bridge/1",
        "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "sources": {
            "pcrecomp_root": os.path.abspath(args.pcrecomp).replace(os.sep, "/"),
            "analysis_dir": os.path.abspath(args.analysis_dir).replace(os.sep, "/"),
            "shim_registry": "runtime/win32hle/*.c",
            "shim_names_found": len(shims),
        },
        "counts": {
            "imports_total": len(flat),
            "covered": len(flat) - len(missing),
            "missing": len(missing),
            "high_priority": sum(1 for r in missing if r["priority"] == "high"),
        },
        "modules": modules_out,
        "missing": missing,
        "overrides": [
            {"name": name, **info} for name, info in sorted(OVERRIDES.items())
        ],
    }

    os.makedirs(args.output_dir, exist_ok=True)
    json_path = os.path.join(args.output_dir, "import_bridge.json")
    with open(json_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
        f.write("\n")

    csv_path = os.path.join(args.output_dir, "import_bridge.csv")
    fields = [
        "module",
        "role",
        "dll",
        "name",
        "status",
        "registered_as",
        "category",
        "priority",
        "action",
        "note",
    ]
    with open(csv_path, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        for row in flat:
            writer.writerow(row)

    header_lines = [
        "/* Generated by tools/gen_import_bridge.py -- do not edit by hand. */",
        "#ifndef DAYTONA_IMPORT_BRIDGE_H",
        "#define DAYTONA_IMPORT_BRIDGE_H",
        "",
        "#include <stdint.h>",
        "",
        "/* Prototypes for the shims win32hle does not register yet.",
        " * Each is a recomp_func_t: stdcall args are read from g_esp with A32/APTR.",
        " */",
    ]
    for row in sorted(missing, key=lambda r: (r["module"], r["dll"], r["name"])):
        name = row["name"]
        symbol = MISSING_TRIAGE.get(name, {}).get("symbol", "daytona_" + name)
        header_lines.append(f"void {symbol}(void);  /* {row['dll']}::{name} */")
    if OVERRIDES:
        header_lines.append("")
        header_lines.append("/* Project overrides of already-covered imports. */")
        for name, info in sorted(OVERRIDES.items()):
            header_lines.append(f"void {info['symbol']}(void);  /* {name} */")
            if info.get("setter"):
                header_lines.append(f"void {info['setter']}(uint32_t va);")
        header_lines.append("void daytona_set_original(const char *name, uint32_t va);")

    header_lines.extend(
        [
            "",
            "/* Register the project-local shims before binding the guest IATs. */",
            "int daytona_register_missing_shims(void);",
            "",
            "#endif /* DAYTONA_IMPORT_BRIDGE_H */",
            "",
        ]
    )
    os.makedirs(os.path.dirname(os.path.abspath(args.header)), exist_ok=True)
    with open(args.header, "w", encoding="utf-8") as f:
        f.write("\n".join(header_lines))

    print(
        f"[import-bridge] {len(flat)} imports: "
        f"{len(flat) - len(missing)} covered, {len(missing)} missing "
        f"({manifest['counts']['high_priority']} high priority)"
    )
    print(f"[import-bridge] {json_path}")
    print(f"[import-bridge] {csv_path}")
    print(f"[import-bridge] {args.header}")
    for row in sorted(missing, key=lambda r: r["priority"]):
        print(f"  {row['priority']:6s} {row['module']:12s} {row['dll']:12s} {row['name']}")


if __name__ == "__main__":
    main()
