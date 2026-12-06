<!--
SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
SPDX-License-Identifier: GPL-3.0-only
Licensed under the GNU General Public License version 3 only.
See the LICENSE file in the repository root for the full license text.
-->

# XBAR_DECERR: no aliases outside the memory map

`XBAR_DECERR` is an optional define for a future revision. It is **not** set in the delivered and
OSHWA-certified v1.1 configuration (`soc_files.f`, `asic/config.yaml`, the FPGA build), and with
it undefined the RTL is unchanged: `make jtag-equiv` passes with zero deviation on
`rtl/soc_top.sv`. The crossbar itself (`rtl/bus/soc_axi_interconnect.sv`) is not modified.

## The finding

`soc_axi_interconnect` decodes only address bits [31:28] and [19:16]. Every address that matches
no region goes to a memory (`// data_sram = kalan default`), and the memories and the peripheral
decoder use only the low address bits. So on the delivered chip:

| Access | Where it ends up |
|---|---|
| data access to `0x1002_0348`, `0xF002_0348`, `0x0002_2348` ... | data SRAM `0x0002_0348` |
| data access to `0x4000_1000` and up | UART_0 and the other peripherals again (`addr[11:8]` only) |
| data read of the instruction SRAM `0x0001_xxxx` | data SRAM (documented finding #2) |
| instruction fetch from any address outside the boot ROM | instruction SRAM |

A stray pointer therefore never fails: a write silently changes an unrelated variable or a
peripheral register, and a fetch from a wrong address runs whatever code the alias points at.
`make soc-addr-guard`'s test shows both on the delivered model: a write to `0x1002_0348` changes
the variable at `0x0002_0348`, and a write to `0x4000_1000` clears the UART_0 clocks-per-bit
register, after which the UART output is garbage.

## The change

With `XBAR_DECERR` defined, `rtl/soc_top.sv` places `rtl/bus/axi_addr_guard.sv` between each
OBI-to-AXI bridge and the crossbar. The guard checks the exact ranges of the memory map:

| Region | Range | Instruction port | Data port |
|---|---|---|---|
| Boot ROM | `0x0000_0000`-`0x0000_03FF` | read | - |
| Instruction SRAM | `0x0001_0000` + `INSTR_SRAM_BYTES` | read | write |
| Data SRAM | `0x0002_0000` + `DATA_SRAM_BYTES` | - | read, write |
| AI SRAM | `0x0003_0000`-`0x0003_77FF` | - | read, write |
| Debug module (`JTAG_DEBUG`) | `0x0004_0000`-`0x0004_0FFF` | read | read, write |
| Peripherals | `0x4000_0000`-`0x4000_0FFF` | - | read, write |

A request outside these ranges never reaches the crossbar. The guard answers it itself with an
AXI `DECERR` response:

- **write:** the data is dropped;
- **data read:** `0xDEADBEEF`, the value the peripheral decoder already returns for its unmapped
  slots;
- **instruction fetch:** `0x0000_0000`, an illegal instruction, so the core takes a trap with
  `mcause = 2` and `mepc` = the fetch address.

CV32E40P has no bus error input and `obi_to_axi` ignores the response code, so software sees the
data, not the `DECERR`. The guard assumes a single-outstanding master (true for `obi_to_axi`) and
only answers locally while nothing is pending in the crossbar, so responses stay in order.

## Verification

`make soc-addr-guard` builds the model with the define in `obj_dir_xbar_decerr/` (the delivered
model in `obj_dir/` is untouched) and runs `sw/tests/addr_guard_test.c`:

| Phase | Check | Result |
|---|---|---|
| 1 | writes to `target + 0x2000` and `target \| 0x1000_0000` leave the target unchanged; both read `0xDEADBEEF` | PASS |
| 2 | a write to `0x4000_1000` leaves `UART_0.CPB` at 434; the read returns `0xDEADBEEF` | PASS |
| 3 | a data read of `0x0001_0000` returns `0xDEADBEEF` | PASS |
| 4 | the last AI SRAM word `0x0003_77FC` is written and read back; `0x0003_7800` returns `0xDEADBEEF` | PASS |
| 5 | a jump to `0x0005_0000` traps with `mcause = 2` and `mepc = 0x0005_0000` | PASS |

On the delivered model the same test fails in phases 1, 2 and 5, which is the finding above.

The guard changes nothing for legal accesses. These tests give the same result and the same
cycle count with and without the define:

| Test | Result | Cycles (both builds) |
|---|---|---|
| `uart_hello` | PASS | 126,412 |
| `i2c_soc_test` | PASS | 2,402,904 |
| `qspi_test` | PASS | 126,527 |
| `ai_micro_speech_test` | PASS | 3,559,503 |
| `ai_irq_test` | PASS | 2,039,386 |
| `timer_irq_test` | PASS | 1,082,876 |
| `csr_negatif_test` | PASS | 2,052,099 |
| `isa_compliance_test` | PASS | 1,254,138 |
| `uart1_strm_test` | PASS | 1,056,353 |

`qspi_fifo_err_test` (run as `make qspi-err` runs it) passes with the guard, and the QSPI boot flow
of `make boot` reaches "bootloader and firmware are running" at the same simulation time
(67,472,490 ns) in both builds, so the bootloader's writes into the instruction SRAM through the
data port are unaffected. `asic_top` lint with the define gives no new warning.

## Enabling it in a revision

Add `+define+XBAR_DECERR` and `rtl/bus/axi_addr_guard.sv` to `soc_files.f`, the define and the
file to `asic/config.yaml` and `asic/filelist.f`, and both to the FPGA build. The netlist then
differs from the signed-off one, so this belongs to a new physical design run.

A debugger that reads the instruction SRAM through the data port now gets `0xDEADBEEF` instead
of data SRAM contents. OpenOCD already reads `.text` from the ELF (finding #2), so the documented
debug flow does not change.
