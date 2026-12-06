#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
# SPDX-License-Identifier: GPL-3.0-only
# Licensed under the GNU General Public License version 3 only.
# See the LICENSE file in the repository root for the full license text.

# ============================================
# Ostim BLogic Mikroelektronik
# gen_sysinfo.py  -  SYSINFO identity block generator and checker
# ============================================
# Produces the content of the read-only SYSINFO block at 0x4000_0700
# (periph_decoder slot 0x7, built only with +define+BLOGIC_SYSINFO; the
# delivered v1.1 configuration does not contain it). The block is a public
# watermark in two parts:
#
#   header : plain ASCII name from rtl/bus/sysinfo.json ("BLogic MCU")
#   body   : SHA-256 over the design sources, which binds the header to one
#            exact source tree
#
# Body definition (reproducible with standard tools):
#   1. take the files listed by source_files(), sorted by path in C order
#   2. for each file write "<sha256 of content>  <path>\n"; the content is
#      hashed with CRLF turned into LF, so a Windows checkout gives the same
#      result
#   3. body = SHA-256 of that manifest text
# This is what 'sha256sum' prints for the files, hashed once more. The
# manifest is written to build/sysinfo_manifest.txt for inspection.
#
# The file list comes from 'git ls-files', i.e. the index: stage new files
# ('git add') before generating, or they are left out.
#
# Usage:
#   python3 scripts/gen_sysinfo.py           write the .svh and the C header
#   python3 scripts/gen_sysinfo.py --check   exit 1 if the generated files are stale
#   python3 scripts/gen_sysinfo.py --print   print the expected register values
#                                            (compare with OpenOCD: mdw 0x40000700 14)

import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CFG = ROOT / "rtl/bus/sysinfo.json"
SVH = ROOT / "rtl/asic/sysinfo_content.svh"
CHDR = ROOT / "sw/drivers/sysinfo_expected.h"
MANIFEST = ROOT / "build/sysinfo_manifest.txt"

HDL_SUFFIXES = (".sv", ".svh", ".v", ".vh")
EXTRA_FILES = ("soc_files.f", "sw/bootloader/bootloader.S",
               "sw/bootloader/bootloader.ld", "rtl/bus/sysinfo.json")
EXCLUDED = {"rtl/asic/sysinfo_content.svh"}   # the output cannot hash itself

MAGIC = 0x43474C42      # "BLGC" read as a little-endian string
HEADER_WORDS = 4        # 16 bytes, NUL padded
BODY_WORDS = 8          # SHA-256
EXT_FLAG = 1 << 31      # VERSION[31]: built with the optional BLOGIC_SYSINFO block
BASE = 0x40000700

SPDX = """// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.
"""


def source_files():
    """Design sources covered by the body, as repository-relative paths."""
    try:
        out = subprocess.run(["git", "ls-files", "-z", "rtl"] + list(EXTRA_FILES),
                             cwd=ROOT, check=True, capture_output=True).stdout
        paths = [p for p in out.decode().split("\0") if p]
    except (OSError, subprocess.CalledProcessError):
        print("[SYSINFO] WARNING: git is not available, walking the file system "
              "(untracked files are included)", file=sys.stderr)
        paths = [str(p.relative_to(ROOT)).replace(os.sep, "/")
                 for p in (ROOT / "rtl").rglob("*") if p.is_file()]
        paths += [p for p in EXTRA_FILES if (ROOT / p).is_file()]
    sel = {p for p in paths
           if p not in EXCLUDED and (p.endswith(HDL_SUFFIXES) or p in EXTRA_FILES)}
    return sorted(sel, key=lambda s: s.encode())


def compute_body():
    lines = []
    for p in source_files():
        data = (ROOT / p).read_bytes().replace(b"\r\n", b"\n")
        lines.append(f"{hashlib.sha256(data).hexdigest()}  {p}\n")
    manifest = "".join(lines)
    return hashlib.sha256(manifest.encode()).digest(), manifest, len(lines)


def load_cfg():
    cfg = json.loads(CFG.read_text())
    name = cfg["name"]
    raw = name.encode("ascii")
    if len(raw) >= HEADER_WORDS * 4:
        sys.exit(f"[SYSINFO] ERROR: name '{name}' is longer than {HEADER_WORDS * 4 - 1} bytes")
    major, minor = cfg["version"]
    return name, raw.ljust(HEADER_WORDS * 4, b"\0"), EXT_FLAG | (major << 8) | minor


def words_le(b):
    return [int.from_bytes(b[i:i + 4], "little") for i in range(0, len(b), 4)]


def words_be(b):
    return [int.from_bytes(b[i:i + 4], "big") for i in range(0, len(b), 4)]


def register_words(name_bytes, version, body):
    """Register file in address order: word i sits at BASE + 4*i."""
    return [MAGIC, version] + words_le(name_bytes) + words_be(body)


def render_svh(name, regs, nfiles):
    notes = (["MAGIC \"BLGC\"", "VERSION"] + [f"name [{i}]" for i in range(HEADER_WORDS)]
             + [f"SHA-256 [{i}]" for i in range(BODY_WORDS)])
    rows = "\n".join(f"    {i}: sysinfo_word = 32'h{w:08x};   // {n}"
                     for i, (w, n) in enumerate(zip(regs, notes)))
    return f"""{SPDX}
// GENERATED by scripts/gen_sysinfo.py, do not edit (run 'make sysinfo')
// Case items of the SYSINFO read mux in rtl/bus/periph_decoder.sv.
// name : "{name}"
// body : SHA-256 over {nfiles} design source files (rule in the script)

{rows}
"""


def render_chdr(name, regs):
    vals = ", ".join(f"0x{w:08X}U" for w in regs)
    return f"""/*
 * SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
 * SPDX-License-Identifier: GPL-3.0-only
 * Licensed under the GNU General Public License version 3 only.
 * See the LICENSE file in the repository root for the full license text.
 */
/* GENERATED by scripts/gen_sysinfo.py, do not edit (run 'make sysinfo'). */
#ifndef SYSINFO_EXPECTED_H
#define SYSINFO_EXPECTED_H

#define SYSINFO_EXP_NAME   "{name}"
#define SYSINFO_EXP_WORDS  {len(regs)}
#define SYSINFO_EXP_REGS   {{ {vals} }}

#endif
"""


def main():
    ap = argparse.ArgumentParser(description="SYSINFO identity block generator")
    ap.add_argument("--check", action="store_true", help="fail if the generated files are stale")
    ap.add_argument("--print", action="store_true", help="print the expected register values")
    args = ap.parse_args()

    name, name_bytes, version = load_cfg()
    body, manifest, nfiles = compute_body()
    regs = register_words(name_bytes, version, body)
    svh = render_svh(name, regs, nfiles)
    chdr = render_chdr(name, regs)

    MANIFEST.parent.mkdir(exist_ok=True)
    MANIFEST.write_text(manifest)

    if args.print:
        print(f"name : {name}")
        print(f"body : {body.hex()}  ({nfiles} files, manifest: {MANIFEST.relative_to(ROOT)})")
        print(f"expected 'mdw 0x{BASE:08x} {len(regs)}':")
        for i in range(0, len(regs), 4):
            print(f"  0x{BASE + 4 * i:08x}: " + " ".join(f"{w:08x}" for w in regs[i:i + 4]))
        return 0

    if args.check:
        stale = [p for p, want in ((SVH, svh), (CHDR, chdr))
                 if not p.is_file() or p.read_text() != want]
        for p in stale:
            print(f"[SYSINFO] STALE: {p.relative_to(ROOT)} (run 'make sysinfo')")
        if stale:
            return 1
        print(f"[SYSINFO] OK: body {body.hex()[:16]}... matches {nfiles} source files")
        return 0

    SVH.write_text(svh)
    CHDR.write_text(chdr)
    print(f"[SYSINFO] name '{name}', body {body.hex()[:16]}... ({nfiles} files)")
    print(f"[SYSINFO] wrote {SVH.relative_to(ROOT)} and {CHDR.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
