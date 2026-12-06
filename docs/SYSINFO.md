<!--
SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
SPDX-License-Identifier: GPL-3.0-only
Licensed under the GNU General Public License version 3 only.
See the LICENSE file in the repository root for the full license text.
-->

# SYSINFO: an identity block bound to the source code

`BLOGIC_SYSINFO` is an optional define for a future revision. It is **not** set in the delivered
and OSHWA-certified v1.1 configuration (`soc_files.f`, `asic/config.yaml`, the FPGA build). With
it undefined, `rtl/bus/periph_decoder.sv` preprocesses to exactly the same text as before and
`make jtag-equiv` passes.

## What it is

A read-only block of 14 words at `0x4000_0700` (peripheral slot `0x7`, which has no device in
v1.1) that lets anyone ask the chip what it is and check the answer against the published
sources. It is a public watermark in two parts:

- **header:** the name `BLogic MCU` as plain ASCII, readable by firmware, by a debugger, or by
  eye in a memory dump;
- **body:** a SHA-256 over the design sources. Changing the design changes the body, so the
  body ties the chip to one exact source tree.

| Word | Address | Content | v1.1 sources |
|---|---|---|---|
| 0 | `0x4000_0700` | magic, `"BLGC"` read as a string | `0x43474C42` |
| 1 | `0x4000_0704` | version: bit 31 = built with this option, bits 15:8 major, 7:0 minor | `0x80000101` |
| 2-5 | `0x4000_0708`-`0x4000_0714` | name, little-endian ASCII, NUL padded | `BLogic MCU` |
| 6-13 | `0x4000_0718`-`0x4000_0734` | SHA-256 of the design sources, first byte in the top byte of word 6 | see `make sysinfo` |
| 14-63 | `0x4000_0738`-`0x4000_07FC` | reads as 0 (no aliases inside the slot) | `0` |

Writes to the slot keep the DECERR response the decoder gives today and change nothing.

## How the body is computed

`scripts/gen_sysinfo.py` hashes the tracked design sources: every `.sv`, `.svh`, `.v` and `.vh`
file under `rtl/`, plus `soc_files.f`, `sw/bootloader/bootloader.S`, `sw/bootloader/bootloader.ld`
and `rtl/bus/sysinfo.json`. The generated file `rtl/asic/sysinfo_content.svh` is left out, since
it cannot contain its own hash. For each file, sorted by path, it writes the line `sha256sum`
prints, and the body is the SHA-256 of those lines. File contents are hashed with CRLF turned into
LF, so a Windows checkout gives the same result.

The same value comes out of standard tools in a Linux checkout:

```bash
git ls-files rtl soc_files.f sw/bootloader/bootloader.S sw/bootloader/bootloader.ld rtl/bus/sysinfo.json \
  | grep -E '\.(sv|svh|v|vh)$|^soc_files\.f$|^sw/bootloader/bootloader\.(S|ld)$|^rtl/bus/sysinfo\.json$' \
  | grep -vx 'rtl/asic/sysinfo_content.svh' | LC_ALL=C sort -u | xargs sha256sum | sha256sum
```

## Workflow

| Command | What it does |
|---|---|
| `make sysinfo` | regenerates `rtl/asic/sysinfo_content.svh` and `sw/drivers/sysinfo_expected.h` |
| `make sysinfo-check` | fails if they no longer match the sources |
| `make soc-sysinfo` | builds a model with the define in `obj_dir_sysinfo/` and runs `sw/tests/sysinfo_test.c` |
| `python3 scripts/gen_sysinfo.py --print` | prints the 14 expected words in `mdw` layout |

The body changes with every RTL change, so it is regenerated once, after the last RTL change of
a release: run `make sysinfo`, commit the two generated files, tag the release. The script takes
the file list from `git ls-files`, so new source files must be staged (`git add`) first.
`sysinfo-check` is deliberately not part of CI, where every RTL commit would trip it.

## Checking a chip or a board

Read the block and compare it with the sources of the release it claims to be:

```text
> mdw 0x40000700 14                         (OpenOCD, over JTAG)
$ python3 scripts/gen_sysinfo.py --print    (in the checkout of that release)
```

If the 14 words match, the chip was built from those sources. `sw/tests/sysinfo_test.c` shows how
firmware reads the name and the hash.

## What it does not do

The sources are public, so anyone who changes the design can also recompute the body and build
it in. The block proves which source tree a chip *says* it comes from and makes an inconsistent
claim visible; it does not stop a copy. What makes a claim trustworthy is outside the chip: the
body of an official release should match a hash list the team publishes and signs with the
release (for example the `SHA256SUMS` file of the release workflow).

## Verification

`make soc-sysinfo` passes: the 14 words match the generated values, the name reads back as
`BLogic MCU`, words 14 and 63 read as 0, and writes to words 0 and 6 change nothing. On the
delivered model the same test reads `0xDEADBEEF` from every word, which is what slot `0x7`
returns in v1.1.

With the define, `uart_hello`, `i2c_soc_test`, `qspi_test`, `ai_micro_speech_test`,
`timer_irq_test` and `isa_compliance_test` give the same result and cycle count as the delivered
model, and `asic_top` lint gives no new warning.

## Enabling it in a revision

Add `+define+BLOGIC_SYSINFO` to `soc_files.f`, `BLOGIC_SYSINFO` to `VERILOG_DEFINES` in
`asic/config.yaml` and the define to the FPGA build. No file list changes are needed:
`rtl/asic` is already an include directory in all three flows. The netlist then differs from the
signed-off one, so this belongs to a new physical design run.
