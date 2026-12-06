#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
# SPDX-License-Identifier: GPL-3.0-only
# Licensed under the GNU General Public License version 3 only.
# See the LICENSE file in the repository root for the full license text.

# ============================================
# Ostim BLogic Mikroelektronik
# fsm_safety_check.sh  -  SAFE_FSM kaniti (make fsm-safety)
# ============================================
# Ne yapar:
#   1. i2c_master_axil'i Yosys ile iki kez sentezler: SAFE_FSM tanimsiz
#      (teslim yapilandirmasi) ve tanimli.
#   2. Her netlist'te 'state' register'inin genisligini yazar (one-hot'a
#      yeniden kodlandiysa 3 bit yerine 5 flop gorunur).
#   3. verif/tb/fsm_inject_tb.v ile her netlist'e gecersiz durum zorlar ve
#      FSM'in IDLE'a donup donmedigini raporlar.
# Karar: SAFE_FSM netlist'i her enjeksiyondan IDLE'a donerse PASS. Tanimsiz
# netlist'in sonucu yalniz bilgi icindir (Yosys surumune gore degisebilir).
# Gereken araclar: yosys, iverilog (Ubuntu: apt install yosys iverilog).
# Teslim edilen sky130 netlist'indeki durum genislikleri: docs/SAFE_FSM.md.

set -u
cd "$(dirname "$0")/.." || exit 1
OUT=build/fsm_safety
LOG=logs/fsm_safety
mkdir -p "$OUT" "$LOG"
log() { echo "[FSM-SAFETY] $*"; }

for t in yosys iverilog vvp; do
    command -v "$t" >/dev/null 2>&1 || { log "ERROR: $t was not found on PATH"; exit 1; }
done
YDAT=$(dirname "$(command -v yosys)")/../share/yosys
[ -f "$YDAT/simcells.v" ] || YDAT=/usr/share/yosys

SRC=rtl/peripherals/i2c_master_axil.sv
DEFS="-DI2C_SDA_SYNC"

synth() {   # $1 = etiket, $2 = ek define
    yosys -q -l "$LOG/yosys_$1.log" -p "read_verilog -sv $DEFS $2 $SRC; \
        synth -top i2c_master_axil; rename -wire; write_verilog -noattr $OUT/i2c_$1.v" \
        >/dev/null 2>&1 || { log "ERROR: Yosys failed ($1), see $LOG/yosys_$1.log"; exit 1; }
    grep -oE "reg \[([0-9]+):0\] state;" "$OUT/i2c_$1.v" | grep -oE "[0-9]+" | head -1
}

inject() {  # $1 = etiket, $2 = W, $3 = N, $4 = liste, $5 = IDLE
    iverilog -g2012 -DW="$2" -DINJ_N="$3" "-DINJ_LIST=$4" "-DIDLE_VAL=$5" \
        -o "$OUT/tb_$1.vvp" verif/tb/fsm_inject_tb.v "$OUT/i2c_$1.v" \
        "$YDAT/simlib.v" "$YDAT/simcells.v" > "$LOG/iverilog_$1.log" 2>&1 \
        || { log "ERROR: iverilog failed ($1), see $LOG/iverilog_$1.log"; exit 1; }
    vvp -n "$OUT/tb_$1.vvp" | tee "$LOG/sim_$1.log" | grep "FSM-INJ"
}

log "Yosys $(yosys -V | awk '{print $2}'), module i2c_master_axil (state: 3-bit enum, 5 states)"

msb=$(synth default "")
w_def=$((msb + 1))
log "SAFE_FSM undefined: state register is $w_def flops"
if [ "$w_def" -gt 3 ]; then
    # one-hot: IDLE = ...0001; hic bit yok ve iki bit birden gecersiz
    inject default "$w_def" 2 "${w_def}'b0, ${w_def}'b11" "${w_def}'b1"
else
    inject default 3 3 "3'd5, 3'd6, 3'd7" "3'd0"
fi
r_def=$(grep -oE "result=[A-Z]+" "$LOG/sim_default.log")

msb=$(synth safe "-DSAFE_FSM")
w_safe=$((msb + 1))
log "SAFE_FSM defined:   state register is $w_safe flops"
inject safe 3 3 "3'd5, 3'd6, 3'd7" "3'd0"
r_safe=$(grep -oE "result=[A-Z]+" "$LOG/sim_safe.log")

echo "----------------------------------------------------------------------"
printf "%-22s %-12s %s\n" "configuration" "state flops" "illegal-state injection"
printf "%-22s %-12s %s\n" "SAFE_FSM undefined" "$w_def" "${r_def#result=}"
printf "%-22s %-12s %s\n" "SAFE_FSM defined" "$w_safe" "${r_safe#result=}"
echo "----------------------------------------------------------------------"
if [ "$r_safe" = "result=RECOVERS" ] && [ "$w_safe" -eq 3 ]; then
    log "PASS: with SAFE_FSM the FSM keeps its RTL encoding and returns to IDLE from every illegal code (logs: $LOG/)"
    exit 0
fi
log "FAIL: the SAFE_FSM netlist did not recover (logs: $LOG/)"
exit 1
