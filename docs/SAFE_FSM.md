<!--
SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
SPDX-License-Identifier: GPL-3.0-only
Licensed under the GNU General Public License version 3 only.
See the LICENSE file in the repository root for the full license text.
-->

# SAFE_FSM: keeping the RTL encoding of the team's state machines

`SAFE_FSM` is an optional define for a future revision. It is **not** set in the delivered and
OSHWA-certified v1.1 configuration (`soc_files.f`, `asic/config.yaml`, the FPGA build), and with
it undefined the RTL is unchanged: `make jtag-equiv` passes with zero deviation, including for
`rtl/ai_accelerator/ai_accelerator.sv`.

## The finding

Every state machine of the team RTL ends with a recovery branch, for example
`default: state <= S_IDLE;` in `i2c_master_axil.sv`. If the state register ever holds a code that
is not one of the defined states, the next clock edge brings it back to IDLE.

During synthesis Yosys extracts each state machine, removes the states it cannot reach from reset,
and re-encodes the rest as one-hot (one flip-flop per state). The recovery branch only covers
codes that are unreachable from reset, so it is removed with them. The final netlist has more
flip-flops than the RTL, and all the extra combinations (no bit set, or two bits set) have no
outgoing transition.

The signed-off sky130 netlist (`asic/results/netlist/asic_top_synth.v` in the v1.0 release
archive) shows this for six state registers:

| Module | Register | RTL width | Flip-flops in the netlist |
|---|---|---|---|
| `ai_accelerator` | `state` | 5 bits (29 states) | 29 |
| `ai_accelerator` | `mem_state` | 3 bits (5 states) | 5 |
| `qspi_master_axil` | `spi_state` | 4 bits (9 states) | 9 |
| `i2c_master_axil` | `state` | 3 bits (5 states) | 5 |
| `i2c_master_axil` | `phase` | 2 bits (4 states) | 4 |
| `obi_to_axi` (instruction and data bridge) | `state_q` | 3 bits | 4 |

A single upset in one of these registers (a supply or clock glitch, a particle strike) can leave
the block stuck until the next reset. For `obi_to_axi` that stops every bus access of the core.

## The change

With `SAFE_FSM` defined, each of the six registers carries the synthesis attribute
`(* fsm_encoding = "none" *)`. Yosys (verified below) and Vivado (which documents the same value) then leave the register out of FSM extraction:
the netlist keeps the RTL encoding and the `default` branch.

The attribute does not change simulation. The UART, I2C, QSPI, AI and timer firmware tests give
the same result and the same cycle count with and without the define:

| Test | Result | Cycles (both builds) |
|---|---|---|
| `uart_hello` | PASS | 126,412 |
| `i2c_soc_test` | PASS | 2,402,904 |
| `qspi_test` | PASS | 126,527 |
| `ai_micro_speech_test` | PASS | 3,559,503 |
| `timer_irq_test` | PASS | 1,082,876 |

## The evidence: `make fsm-safety`

`scripts/fsm_safety_check.sh` synthesizes `i2c_master_axil` with Yosys twice and forces illegal
codes into the `state` register of each netlist with `verif/tb/fsm_inject_tb.v` (Icarus Verilog):

```text
configuration          state flops  illegal-state injection
SAFE_FSM undefined     5            LOCKS
SAFE_FSM defined       3            RECOVERS
```

Without the define, the codes `00000` and `00011` are still in the register 20,000 cycles later.
With it, the codes `101`, `110` and `111` return to IDLE on the next tick. The target needs
`yosys` and `iverilog` (`apt install yosys iverilog`); it is not part of the CI matrix.

The I2C master is used because it synthesizes on its own with the Yosys release packaged in
Ubuntu 24.04. The other five registers are covered by the netlist table above.

## Enabling it in a revision

Add `+define+SAFE_FSM` to `soc_files.f`, `SAFE_FSM` to `VERILOG_DEFINES` in `asic/config.yaml` and
the define to the FPGA build. The synthesized netlist then differs from the signed-off one, so
this belongs to a new physical design run, not to the delivered v1.1 GDS.
