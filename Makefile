# SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
# SPDX-License-Identifier: GPL-3.0-only
# Licensed under the GNU General Public License version 3 only.
# See the LICENSE file in the repository root for the full license text.

# ============================================
# Ostim BLogic Mikroelektronik
# Makefile  -  ana derleme/test sarmali
# ============================================

# pipefail: 'sim | tee log' satirlarinda cikis kodu tee'nin degil sim'indir
# (Makefile.verilator ile ayni). Eskiden $fatal ile cokmus bir TB'nin hatasi
# tee'de kayboluyor, hedef yalniz sonraki grep'e kaliyordu.
SHELL := /bin/bash
.SHELLFLAGS := -o pipefail -c

FW_SRC ?= sw/tests/uart_hello.c

# Opsiyonel flag'leri Makefile.verilator'a ilet
PASSTHROUGH = $(if $(TRACE),TRACE=1) $(if $(COVERAGE),COVERAGE=1)

BOOT_DIR  = obj_dir_boot
AI_DIR    = obj_dir_ai
# RV32C 10 Eylul 2026'da eklendi (27 test; cebreak-01 bilinen fark, bkz.
# verif/arch_tests/known_diffs.txt)
ARCH_EXT ?= I M C

# Ayri TB'leri coverage kosumuna dahil etmek icin: TBCOV=--coverage-line
TBCOV ?=

.PHONY: fsm-safety i2c-master ai-arb soc-ai-strm demo-harness-sim demo-harness-dataset demo-harness-sim-dataset compile verilate sim regression boot ai soc-ai arch-test uvm test-all spike clean logs-clean help coverage lint asic-elab bootrom coverage-tb flash-image qspi-modes i2c-sys uart-baud uart-stp uart-stream ai-acc soc-perf soc-ai-irq soc-timer soc-strm ai-uart-load ai-uart-load-field uart-rx-bisect qspi-err boot-real asic-sram-sim asic-top-sim jtag-gates jtag-sim jtag-openocd-build jtag-openocd jtag-gdb jtag-board lint-fpga jtag-equiv jtag-bridge-sim jtag-cov questa-pack test-full

compile:
	$(MAKE) -f Makefile.verilator sw FW_SRC=$(FW_SRC)

verilate:
	$(MAKE) -f Makefile.verilator verilate $(PASSTHROUGH)

sim:
	$(MAKE) -f Makefile.verilator sim FW_SRC=$(FW_SRC) $(PASSTHROUGH)

regression:
	bash scripts/run_regression.sh

# cok-baud kaniti: 115200 -> 1 Mbps -> 9600
uart-baud:
	rm -rf build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/uart_baud_sweep.c \
	    EXTRA_CFLAGS="-DSWEEP_CPB0=434 -DSWEEP_CPB1=50 -DSWEEP_CPB2=5208" \
	    SIM_PLUSARGS="+SWEEP=434,50,5208"
	@grep -q "^result=PASS" logs/sim/uart_baud_sweep/result.log \
	    && echo "[UART-BAUD] PASS: UART_0 at 115200 baud, 1 Mbps and 9600 baud in one run (log: logs/sim/uart_baud_sweep/)" \
	    || { echo "[UART-BAUD] FAIL (log: logs/sim/uart_baud_sweep/)"; exit 1; }

# Ayni firmware SoC seviyesinde yuksek hizlarda: 2 Mbps (CPB 25), 2.94 Mbps
# (CPB 17, FT232R'nin 3 Mbaud'una en yakin) ve 6.25 Mbps (CPB 8, en kucuk bolucu)
uart-baud-fast:
	rm -rf build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/uart_baud_sweep.c \
	    EXTRA_CFLAGS="-DSWEEP_CPB0=25 -DSWEEP_CPB1=17 -DSWEEP_CPB2=8" \
	    SIM_PLUSARGS="+SWEEP=25,17,8" TEST_NAME=uart_baud_fast
	@grep -q "^result=PASS" logs/sim/uart_baud_fast/result.log \
	    && echo "[UART-BAUD-FAST] PASS: UART_0 at 2 Mbps, 2.94 Mbps and 6.25 Mbps in one run (log: logs/sim/uart_baud_fast/)" \
	    || { echo "[UART-BAUD-FAST] FAIL (log: logs/sim/uart_baud_fast/)"; exit 1; }

# stop-bit 1 / 1.5 / 2 dogrulamasi
UARTSTP_DIR = obj_dir_uart_stp
uart-stp:
	rm -rf $(UARTSTP_DIR)
	verilator --binary $(TBCOV) --timing --top-module uart_stp_tb \
	    -Mdir $(UARTSTP_DIR) -o uart_stp_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    rtl/peripherals/uart_fifo.sv rtl/peripherals/uart_axil.sv rtl/peripherals/uart_tx_core.sv rtl/peripherals/uart_rx_core.sv \
	    verif/sva/tb_log_pkg.sv verif/tb/uart_stp_tb.sv verif/sva/uart_func_cov.sv
	cd $(UARTSTP_DIR) && ./uart_stp_sim 2>&1 | tee uart_stp_run.log
	@python3 scripts/test_report.py uart-stp $(UARTSTP_DIR) --log $(UARTSTP_DIR)/uart_stp_run.log || true
	@grep -aq "TEST SUCCESS" $(UARTSTP_DIR)/uart_stp_run.log \
	    && echo "[UART-STP] PASS: 1, 1.5 and 2 stop bits (log: $(UARTSTP_DIR)/uart_stp_run.log)" \
	    || { echo "[UART-STP] FAIL (log: $(UARTSTP_DIR)/uart_stp_run.log)"; exit 1; }

# UART_0 TX/RX FIFO dogrulamasi
UARTFIFO_DIR = obj_dir_uart_fifo
uart-fifo:
	rm -rf $(UARTFIFO_DIR)
	verilator --binary $(TBCOV) --timing --top-module uart_fifo_tb \
	    -Mdir $(UARTFIFO_DIR) -o uart_fifo_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    rtl/peripherals/uart_fifo.sv rtl/peripherals/uart_axil.sv rtl/peripherals/uart_tx_core.sv rtl/peripherals/uart_rx_core.sv \
	    verif/sva/tb_log_pkg.sv verif/tb/uart_fifo_tb.sv verif/sva/uart_func_cov.sv
	cd $(UARTFIFO_DIR) && ./uart_fifo_sim 2>&1 | tee uart_fifo_run.log
	@python3 scripts/test_report.py uart-fifo $(UARTFIFO_DIR) --log $(UARTFIFO_DIR)/uart_fifo_run.log || true
	@grep -aq "TEST SUCCESS" $(UARTFIFO_DIR)/uart_fifo_run.log \
	    && echo "[UART-FIFO] PASS: UART_0 TX/RX FIFO, 6 scenarios (log: $(UARTFIFO_DIR)/uart_fifo_run.log)" \
	    || { echo "[UART-FIFO] FAIL (log: $(UARTFIFO_DIR)/uart_fifo_run.log)"; exit 1; }

# UART_0 bolucu ve yuksek hiz (CPB 8..434, -2/0/+2 % baud farki)
UARTHS_DIR = obj_dir_uart_hispeed
uart-hispeed:
	rm -rf $(UARTHS_DIR)
	verilator --binary $(TBCOV) --timing --top-module uart_hispeed_tb \
	    -Mdir $(UARTHS_DIR) -o uart_hispeed_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    rtl/peripherals/uart_fifo.sv rtl/peripherals/uart_axil.sv rtl/peripherals/uart_tx_core.sv rtl/peripherals/uart_rx_core.sv \
	    verif/sva/tb_log_pkg.sv verif/tb/uart_hispeed_tb.sv verif/sva/uart_func_cov.sv
	cd $(UARTHS_DIR) && ./uart_hispeed_sim 2>&1 | tee uart_hispeed_run.log
	@python3 scripts/test_report.py uart-hispeed $(UARTHS_DIR) --log $(UARTHS_DIR)/uart_hispeed_run.log || true
	@grep -aq "TEST SUCCESS" $(UARTHS_DIR)/uart_hispeed_run.log \
	    && echo "[UART-HISPEED] PASS: UART_0 at 115200 baud to 6.25 Mbps, exact CPB divider (log: $(UARTHS_DIR)/uart_hispeed_run.log)" \
	    || { echo "[UART-HISPEED] FAIL (log: $(UARTHS_DIR)/uart_hispeed_run.log)"; exit 1; }

# AI SRAM hakemi: CPU / AI / stream DMA, islem sonunda sahip degisimi
AIARB_DIR = obj_dir_ai_arb
ai-arb:
	rm -rf $(AIARB_DIR)
	verilator --binary $(TBCOV) --timing --top-module ai_sram_arb_tb \
	    -Mdir $(AIARB_DIR) -o ai_sram_arb_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    +incdir+rtl/bus/axi/include rtl/bus/axi/src/axi_pkg.sv rtl/bus/axi/src/axi_intf.sv \
	    rtl/core/cv32e40p/rtl/axi_sram_wrapper.sv rtl/ai_accelerator/ai_sram_arbiter.sv \
	    verif/tb/ai_sram_arb_tb.sv
	cd $(AIARB_DIR) && ./ai_sram_arb_sim 2>&1 | tee ai_sram_arb_run.log
	@python3 scripts/test_report.py ai-arb $(AIARB_DIR) --log $(AIARB_DIR)/ai_sram_arb_run.log || true
	@grep -aq "TEST SUCCESS" $(AIARB_DIR)/ai_sram_arb_run.log \
	    && echo "[AI-ARB] PASS: AI SRAM arbiter, owner changes only between transactions, 6 scenarios (log: $(AIARB_DIR)/ai_sram_arb_run.log)" \
	    || { echo "[AI-ARB] FAIL (log: $(AIARB_DIR)/ai_sram_arb_run.log)"; exit 1; }

# UART stream: DMA -> AI SRAM dogrulamasi
UARTSTRM_DIR = obj_dir_uart_stream
uart-stream:
	rm -rf $(UARTSTRM_DIR)
	verilator --binary $(TBCOV) --timing --top-module uart_stream_tb \
	    -Mdir $(UARTSTRM_DIR) -o uart_stream_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    rtl/peripherals/uart_fifo.sv rtl/peripherals/uart_stream_axil.sv rtl/peripherals/uart_tx_core.sv rtl/peripherals/uart_rx_core.sv \
	    verif/sva/tb_log_pkg.sv verif/tb/uart_stream_tb.sv
	cd $(UARTSTRM_DIR) && ./uart_stream_sim 2>&1 | tee uart_stream_run.log
	@python3 scripts/test_report.py uart-stream $(UARTSTRM_DIR) --log $(UARTSTRM_DIR)/uart_stream_run.log || true
	@grep -aq "TEST SUCCESS" $(UARTSTRM_DIR)/uart_stream_run.log \
	    && echo "[UART-STREAM] PASS: UART_1 stream DMA into the AI SRAM, stop bits and FIFOs, 7 scenarios (log: $(UARTSTRM_DIR)/uart_stream_run.log)" \
	    || { echo "[UART-STREAM] FAIL (log: $(UARTSTRM_DIR)/uart_stream_run.log)"; exit 1; }

# QSPI boot akisi (her kosuda temiz build)
boot:
	rm -rf $(BOOT_DIR)
	verilator --binary $(TBCOV) +define+BOOTROM_CONTENT --timing --top-module boot_flow_test_tb \
	    -Mdir $(BOOT_DIR) -o boot_flow_test_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f verif/models/spi_flash_model.sv verif/tb/boot_flow_test_tb.sv
	cp sw/bootloader/bootrom.hex $(BOOT_DIR)/
	@python3 scripts/gen_flash_image.py --fw sw/bootloader/flash_helloworld.hex \
	    --out $(BOOT_DIR)/flash.hex
	echo "00000000" > $(BOOT_DIR)/firmware.hex
	echo "00000000" > $(BOOT_DIR)/data_mem.hex
	echo "00000000" > $(BOOT_DIR)/ai_sram_init.hex
	cd $(BOOT_DIR) && ./boot_flow_test_sim 2>&1 | tee boot_run.log
	@python3 scripts/test_report.py boot $(BOOT_DIR) --log $(BOOT_DIR)/boot_run.log || true
	@grep -aq "TEST SUCCESS" $(BOOT_DIR)/boot_run.log \
	    && echo "[BOOT] PASS: boot ROM loads the program from QSPI flash and runs it (log: $(BOOT_DIR)/boot_run.log)" \
	    || { echo "[BOOT] FAIL (log: $(BOOT_DIR)/boot_run.log)"; exit 1; }

# AI hizlandirici standalone TB
ai:
	@test -f sw/ai_model/golden_vectors/weights_conv.hex -a -f sw/ai_model/golden_vectors/input_yes.hex -a -f sw/ai_model/golden_vectors/input_yes_real.hex \
	    || { echo "[AI] Reference vectors are missing. Generate them first: python3 sw/ai_model/extract_weights.py && python3 sw/ai_model/generate_golden.py && python3 sw/ai_model/fetch_real_features.py"; exit 1; }
	rm -rf $(AI_DIR)
	verilator --binary $(TBCOV) -j 0 -Wno-fatal -Wno-WIDTH -Wno-UNUSED -Wno-CASEINCOMPLETE \
	    --top-module ai_accel_tb -Mdir $(AI_DIR) -o ai_accel_tb_sim \
	    verif/sva/tb_log_pkg.sv verif/tb/ai_accel_tb.sv rtl/ai_accelerator/ai_accelerator.sv
	./$(AI_DIR)/ai_accel_tb_sim +LOGDIR=$(AI_DIR) 2>&1 | tee $(AI_DIR)/ai_run.log
	@python3 scripts/test_report.py ai $(AI_DIR) --log $(AI_DIR)/ai_run.log || true
	@grep -aq "STEP E] PASS" $(AI_DIR)/ai_run.log \
	    && echo "[AI] PASS: 6 of 6 scenarios (2 recorded audio inputs, 4 synthetic), outputs bit-exact (log: $(AI_DIR)/ai_run.log)" \
	    || { echo "[AI] FAIL (log: $(AI_DIR)/ai_run.log)"; exit 1; }
	@if [ -f sw/ai_model/golden_vectors/acc_batch_meta.txt ] && grep -aq "BATCH-39" $(AI_DIR)/ai_run.log; then \
	    python3 sw/ai_model/run_accuracy_window.py --ingest-rtl $(AI_DIR)/ai_run.log \
	        || echo "[AI] Warning: the accuracy report could not be updated (run run_accuracy_window.py --ingest-rtl by hand)"; \
	else \
	    echo "[AI] Note: 'make ai-acc' regenerates the inputs, simulates them and writes the accuracy report"; \
	fi

# dogruluk penceresi: uretim + sim + rapor
ai-acc:
	python3 sw/ai_model/run_accuracy_window.py
	$(MAKE) ai

# SoC seviyesi AI C testi
soc-ai:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/ai_micro_speech_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/ai_micro_speech_test/result.log \
	    && echo "[SOC-AI] PASS: one inference started by the CPU, result read by polling (log: logs/sim/ai_micro_speech_test/)" \
	    || { echo "[SOC-AI] FAIL (log: logs/sim/ai_micro_speech_test/)"; exit 1; }

# AI kesme (ISR) akisi testi
soc-ai-irq:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/ai_irq_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/ai_irq_test/result.log \
	    && echo "[SOC-AI-IRQ] PASS: inference completion signalled by interrupt 17, handled in the ISR (log: logs/sim/ai_irq_test/)" \
	    || { echo "[SOC-AI-IRQ] FAIL (log: logs/sim/ai_irq_test/)"; exit 1; }

# Timer cevre birimi: sayma/reload/prescale + irq16 ISR akisi
# XBAR_DECERR: address guards between the CPU bridges and the crossbar. The
# model is built in its own obj_dir with the define and the guard source, so
# the delivered model in obj_dir/ is untouched. Details: docs/XBAR_DECERR.md
.PHONY: soc-addr-guard
XBAR_DECERR_VLT := +define+XBAR_DECERR rtl/bus/axi_addr_guard.sv
soc-addr-guard:
	rm -rf obj_dir_xbar_decerr
	$(MAKE) -f Makefile.verilator sim OBJ_DIR=obj_dir_xbar_decerr "VLT_EXTRA=$(XBAR_DECERR_VLT)" \
	    FW_SRC=sw/tests/addr_guard_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/addr_guard_test/result.log \
	    && echo "[SOC-ADDR-GUARD] PASS: unmapped writes dropped, reads 0xDEADBEEF, unmapped fetch traps (log: logs/sim/addr_guard_test/)" \
	    || { echo "[SOC-ADDR-GUARD] FAIL (log: logs/sim/addr_guard_test/)"; exit 1; }

soc-timer:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/timer_irq_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/timer_irq_test/result.log \
	    && echo "[SOC-TIMER] PASS: count, reload, prescaler and interrupt 16 (log: logs/sim/timer_irq_test/)" \
	    || { echo "[SOC-TIMER] FAIL (log: logs/sim/timer_irq_test/)"; exit 1; }

# UART_1 stream DMA: RX -> bellek + irq18 (sticky, covergroup bini)
soc-ai-strm:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/ai_strm_conc_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/ai_strm_conc_test/result.log \
	    && echo "[SOC-AI-STRM] PASS: inference and UART_1 stream DMA at the same time, 256 of 256 bytes, argmax correct (log: logs/sim/ai_strm_conc_test/)" \
	    || { echo "[SOC-AI-STRM] FAIL (log: logs/sim/ai_strm_conc_test/)"; exit 1; }

# BLOGIC_SYSINFO: read-only identity block in periph_decoder slot 0x7
# (name "BLogic MCU" + SHA-256 of the design sources). 'make sysinfo'
# regenerates the content after an RTL change, 'make sysinfo-check' fails
# if it is stale, 'make soc-sysinfo' runs the firmware test on a model
# built in its own obj_dir. Details: docs/SYSINFO.md
.PHONY: sysinfo sysinfo-check soc-sysinfo
sysinfo:
	@python3 scripts/gen_sysinfo.py

sysinfo-check:
	@python3 scripts/gen_sysinfo.py --check

soc-sysinfo: sysinfo-check
	rm -rf obj_dir_sysinfo
	$(MAKE) -f Makefile.verilator sim OBJ_DIR=obj_dir_sysinfo VLT_EXTRA=+define+BLOGIC_SYSINFO \
	    FW_SRC=sw/tests/sysinfo_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/sysinfo_test/result.log \
	    && echo "[SOC-SYSINFO] PASS: 0x4000_0700 holds the generated identity, read only, no aliases (log: logs/sim/sysinfo_test/)" \
	    || { echo "[SOC-SYSINFO] FAIL (log: logs/sim/sysinfo_test/)"; exit 1; }

soc-strm:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/uart1_strm_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/uart1_strm_test/result.log \
	    && echo "[SOC-STRM] PASS: UART_1 stream into memory and interrupt 18 (log: logs/sim/uart1_strm_test/)" \
	    || { echo "[SOC-STRM] FAIL (log: logs/sim/uart1_strm_test/)"; exit 1; }

# bootrom.hex -> sentezlenebilir case icerigi
bootrom:
	python3 scripts/gen_bootrom_svh.py

# Testbench bazli modul kapsamasi (SoC seviyesi: make coverage)
coverage-tb:
	bash scripts/run_coverage_tb.sh

# Uygulama firmware'i + veri bolgesi + YZ agirliklari -> tek flash imaji (kart/cip icin)
# M3 tesisati v2 (11 Agu): crossbar data-AR ISRAM'i okumaz (soc_axi_interconnect.sv:284);
# .rodata/.data flash 0x8000'den bootloader'ca DSRAM'e kopyalanir. link.ld degismez,
# VMA'lar RAM-model testleriyle birebir aynidir. link_flash.ld artik kullanilmiyor.
FLASH_DATA ?= build/data_mem.hex
flash-image:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=$(FW_SRC)
	python3 scripts/gen_flash_image.py --fw build/instr_mem.hex --data $(FLASH_DATA) --out build/flash.hex

# Kart icin: TAM imaji flash_firmware.tcl'in bekledigi ham binary'ye cevirir.
# (Eski objcopy tarifi yalnizca .text yazardi - veri bolgesi flash'a girmez,
# string'li firmware kartta NUL basardi. Tek dogru kaynak build/flash.hex'tir.)
flash-bin: flash-image
	python3 scripts/flash_hex2bin.py build/flash.hex rtl/fpga/firmware_flash.bin

# M3 sim kaniti: rodata'li GERCEK C firmware flash'tan boot eder (ayni TB).
# Negatif kontrol: make boot-real FLASH_DATA=/dev/null -> FAIL beklenir (veri bolgesi bos).
boot-real:
	$(MAKE) flash-image FW_SRC=sw/tests/boot_flash_hello.c
	rm -rf $(BOOT_DIR)
	verilator --binary $(TBCOV) +define+BOOTROM_CONTENT --timing --top-module boot_flow_test_tb \
	    -Mdir $(BOOT_DIR) -o boot_flow_test_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f verif/models/spi_flash_model.sv verif/tb/boot_flow_test_tb.sv
	cp sw/bootloader/bootrom.hex $(BOOT_DIR)/
	cp build/flash.hex $(BOOT_DIR)/flash.hex
	echo "00000000" > $(BOOT_DIR)/firmware.hex
	echo "00000000" > $(BOOT_DIR)/data_mem.hex
	echo "00000000" > $(BOOT_DIR)/ai_sram_init.hex
	cd $(BOOT_DIR) && ./boot_flow_test_sim 2>&1 | tee boot_real_run.log
	@python3 scripts/test_report.py boot-real $(BOOT_DIR) --log $(BOOT_DIR)/boot_real_run.log || true
	@grep -aq "TEST SUCCESS" $(BOOT_DIR)/boot_real_run.log \
	    && echo "[BOOT-REAL] PASS: a C program boots from flash and its .rodata is copied to the data SRAM (log: $(BOOT_DIR)/boot_real_run.log)" \
	    || { echo "[BOOT-REAL] FAIL (log: $(BOOT_DIR)/boot_real_run.log)"; exit 1; }

# SRAM makrolarinin TESLIM EDILEN Verilog modelleriyle islevsel dogrulama
# (DDK Bolum 1.3: zorunlu SRAM makrosu fonksiyonel dogrulamada kullanilmali).
# Boot akisi secildi cunku uc SRAM'i de (ISRAM/DSRAM/AI) bus uzerinden
# YAZIP OKUR: $readmemh on-yuklemesi yoktur, firmware + veri + YZ agirliklari
# QSPI'dan kopyalanir ve "Hello World" makro iceriginden kosar.
# +define+ASIC_SRAM_MACRO axi_sram_wrapper/ai_accelerator'i makro dalina
# gecirir; sram_macro_bank + asic/macros/*/verilog modelleri derlemeye girer
# (sram_macro_blackbox.sv GIRMEZ - gercek modeller var).
# OpenRAM modeli VERBOSE=1 ile her erisimde $display basar; teslim gorunumu
# degistirilemeyecegi icin (Bolum 1.3) Reading/Writing satirlari boru hattinda
# filtrelenir, model WARNING'leri gorunur kalir.
asic-sram-sim:
	rm -rf $(BOOT_DIR)_macro
	verilator --binary +define+BOOTROM_CONTENT +define+ASIC_SRAM_MACRO --timing \
	    --top-module boot_flow_test_tb \
	    -Mdir $(BOOT_DIR)_macro -o boot_flow_macro_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f rtl/asic/sram_macro_bank.sv \
	    asic/macros/sky130_sram_2kbyte_1rw1r_32x512_8/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v \
	    asic/macros/sky130_sram_1kbyte_1rw1r_32x256_8/verilog/sky130_sram_1kbyte_1rw1r_32x256_8.v \
	    verif/models/spi_flash_model.sv verif/tb/boot_flow_test_tb.sv
	cp sw/bootloader/bootrom.hex $(BOOT_DIR)_macro/
	@python3 scripts/gen_flash_image.py --fw sw/bootloader/flash_helloworld.hex \
	    --out $(BOOT_DIR)_macro/flash.hex
	echo "00000000" > $(BOOT_DIR)_macro/firmware.hex
	echo "00000000" > $(BOOT_DIR)_macro/data_mem.hex
	echo "00000000" > $(BOOT_DIR)_macro/ai_sram_init.hex
	cd $(BOOT_DIR)_macro && ./boot_flow_macro_sim 2>&1 | grep -vaE 'Reading|Writing' | tee macro_boot_run.log
	@python3 scripts/test_report.py asic-sram-sim $(BOOT_DIR)_macro --log $(BOOT_DIR)_macro/macro_boot_run.log || true
	@grep -aq "TEST SUCCESS" $(BOOT_DIR)_macro/macro_boot_run.log \
	    && echo "[ASIC-SRAM-SIM] PASS: flash boot and Hello World running from the delivered OpenRAM SRAM macro models (log: $(BOOT_DIR)_macro/macro_boot_run.log)" \
	    || { echo "[ASIC-SRAM-SIM] FAIL (log: $(BOOT_DIR)_macro/macro_boot_run.log)"; exit 1; }

# TAM-YIGIN ISLEVSEL SIMULASYON (ASIC ust modulu + teslim edilen SRAM makro
# modelleri). DIKKAT - kapsam siniri: bu hedef RTL derler (soc_files.f +
# rtl/asic/asic_top.sv) ve saticinin OpenRAM DAVRANISSAL Verilog modellerini
# kullanir; yerlesim sonrasi netlist ya da SDF gecikmeli benzetim DEGILDIR.
# Kanitladigi sey islevsellik ve makro okuma-yazma sozlesmesidir, yerlesim
# sonrasi zamanlama degil - onun kaniti STA (asic/reports/timing) ve teslim
# netlistinin TT SDF'li kapi seviyesi benzetimidir (verif/gls, 12 Eylul 2026
# PASS; Questa gerektirir, bu yuzden make hedefi degil). DUT olarak GDS'in gercek ust modulu
# asic_top (soc_top DEGIL) + ASIC_SRAM_MACRO + teslim edilen OpenRAM
# modelleri; firmware flash'tan boot eder ve YZ CIKARIMI kosar. Boylece:
#   1) asic_top port baglantilari YURUTULEREK dogrulanir (LVS baglantiyi
#      kanitlar, davranisi kanitlamaz - baska hicbir kosum asic_top'u
#      simule etmiyordu),
#   2) hizlandiricinin IC makrolari (input/conv_w/conv_out) da cikarimla
#      egzersiz edilir (asic-sram-sim'de boot YZ kosmuyordu),
#   3) 27 makro orneginin TAMAMI islevsel olarak calismis olur.
# Girdi flash 0x10000'deki yes_real vektoru; firmware conv_out bolgesini
# (1000 word) altin vektorun FNV-1a sagtoplamiyla karsilastirir, EK OLARAK
# (CHECK_ARGMAX) FC argmax'inin 2 ("yes") ve sonuc word'unun beklenen degerde
# oldugunu dogrular; yalniz hepsi tutarsa "Hello World!" basar (self-checking).
# Tarihce: bu hedef FC-1 erratasini BULDU (FC, conv_out okumasini >=3 cevrim
# gec tuketiyordu; OpenRAM modeli dout'u her posedge X'ledigi icin makro simde
# FC bozuluyordu). Duzeltme (ai_accelerator.sv ST_FC_FETCH_W_WAIT boyunca
# co_re ayni adresle surulur, FC1_FIX) teslim yapilandirmasinda ACIKTIR
# (soc_files.f / asic/config.yaml); argmax kontrolu bu duzeltmenin kanitidir.
# Negatif kontrol (6 Eylul 2026): ayni TB +CHECK_ARGMAX ile FC1_FIX'siz RTL'de
# "FAIL: alinan=AI ARGMAX BA" verir - kapi vakumda degildir.
# EXTRA_CFLAGS komut satirindan flash-image -> Makefile.verilator zincirine
# MAKEFLAGS ile gecer.
asic-top-sim:
	$(MAKE) flash-image FW_SRC=sw/tests/ai_boot_macro_test.c EXTRA_CFLAGS=-DCHECK_ARGMAX
	rm -rf $(BOOT_DIR)_asictop
	verilator --binary +define+BOOTROM_CONTENT +define+ASIC_SRAM_MACRO +define+CHECK_ARGMAX --timing \
	    --top-module asic_top_boot_tb \
	    -Mdir $(BOOT_DIR)_asictop -o asic_top_boot_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f rtl/asic/asic_top.sv rtl/asic/sram_macro_bank.sv \
	    asic/macros/sky130_sram_2kbyte_1rw1r_32x512_8/verilog/sky130_sram_2kbyte_1rw1r_32x512_8.v \
	    asic/macros/sky130_sram_1kbyte_1rw1r_32x256_8/verilog/sky130_sram_1kbyte_1rw1r_32x256_8.v \
	    verif/models/spi_flash_model.sv verif/tb/asic_top_boot_tb.sv
	cp sw/bootloader/bootrom.hex $(BOOT_DIR)_asictop/
	cp build/flash.hex $(BOOT_DIR)_asictop/flash.hex
	echo "00000000" > $(BOOT_DIR)_asictop/firmware.hex
	echo "00000000" > $(BOOT_DIR)_asictop/data_mem.hex
	echo "00000000" > $(BOOT_DIR)_asictop/ai_sram_init.hex
	cd $(BOOT_DIR)_asictop && ./asic_top_boot_sim 2>&1 | grep -vaE 'Reading|Writing' | tee asictop_run.log
	@python3 scripts/test_report.py asic-top-sim $(BOOT_DIR)_asictop --log $(BOOT_DIR)_asictop/asictop_run.log || true
	@grep -aq "TEST SUCCESS" $(BOOT_DIR)_asictop/asictop_run.log \
	    && echo "[ASIC-TOP-SIM] PASS: ASIC top level with all 27 SRAM macro models, flash boot and one bit-exact inference, class 2 (log: $(BOOT_DIR)_asictop/asictop_run.log)" \
	    || { echo "[ASIC-TOP-SIM] FAIL (log: $(BOOT_DIR)_asictop/asictop_run.log)"; exit 1; }

# JTAG debug altsistemi (JTAG_DEBUG; TESLIM YAPILANDIRMASINDA ACIK - soc_files.f
# ve asic/config.yaml tanimlar; gelistirme gunlugu rtl/debug/JTAG_DENEME_PLANI.md):
# riscv-dbg TAP/DTM/DM + crossbar DM bolgesi (0x0004_0000) + axi_dm_slave
# koprusu. Kaynaklar soc_files.f'tedir; bu TB saf-SV bit-bang ile
# IDCODE/DTMCS/DMI/halt/resume kosar.
# 17 asama: 1-9 temel akis, 10-17 hata/kose yollari (G-01..G-04, G-05, G-07,
# G-10, G-11): DMI busy + dmireset/dmihardreset, cmderr 2/3/4, SBA tie-off,
# DM kesif yazmaclari, TAP BYPASS/Pause/TLR, ISRAM yazma + ebreak, DM bolgesi.
JTAG_DIR = obj_dir_jtag
jtag-sim:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=sw/tests/uart_hello.c
	rm -rf $(JTAG_DIR)
	verilator --binary $(TBCOV) --timing --top-module jtag_smoke_tb \
	    -Mdir $(JTAG_DIR) -o jtag_smoke_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f \
	    verif/tb/jtag_smoke_tb.sv verif/jtag_cov_waivers.vlt
	cp build/instr_mem.hex $(JTAG_DIR)/firmware.hex
	cp build/data_mem.hex $(JTAG_DIR)/data_mem.hex
	cp sw/bootloader/bootrom.hex $(JTAG_DIR)/
	echo "00000000" > $(JTAG_DIR)/ai_sram_init.hex
	cd $(JTAG_DIR) && ./jtag_smoke_sim 2>&1 | tee jtag_run.log
	@python3 scripts/test_report.py jtag-sim $(JTAG_DIR) --log $(JTAG_DIR)/jtag_run.log || true
	@grep -aq "TEST SUCCESS" $(JTAG_DIR)/jtag_run.log \
	    && echo "[JTAG-SIM] PASS: 17 of 17 debug stages over JTAG (TAP, DMI, halt, resume, step, triggers, abstract commands, program buffer, reset, error paths) (log: $(JTAG_DIR)/jtag_run.log)" \
	    || { echo "[JTAG-SIM] FAIL (log: $(JTAG_DIR)/jtag_run.log)"; exit 1; }

# OpenOCD koprusu (JTAG_DEBUG secenegi, Gun 2): ayni soc_top+riscv-dbg derlemesi, ama
# JTAG pinlerini SimJTAG (vendor tb) + rtl/debug/tb/jtag_dpi.cpp (DPI-C,
# OpenOCD remote_bitbang TCP :9999 sunucusu) surer. Bu hedef YALNIZ derler ve
# hex'leri Mdir'e kopyalar (sim Mdir icinden kosulmali); kosum:
#   cd $(JTAG_OCD_DIR) && ./jtag_openocd_sim        (terminal 1)
#   openocd -f rtl/debug/openocd/blogic_sim.cfg      (terminal 2; cfg init+halt yapar)
# Kaynaklar soc_files.f'ten, sonra SimJTAG, TB, DPI .cpp (g++ ile derlenir).
JTAG_OCD_DIR = obj_dir_jtag_ocd
jtag-openocd-build:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=sw/tests/uart_hello.c
	rm -rf $(JTAG_OCD_DIR)
	verilator --binary $(TBCOV) --timing --top-module jtag_openocd_tb \
	    -Mdir $(JTAG_OCD_DIR) -o jtag_openocd_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f \
	    rtl/debug/vendor/riscv-dbg/tb/SimJTAG.sv verif/tb/jtag_openocd_tb.sv \
	    rtl/debug/tb/jtag_dpi.cpp
	cp build/instr_mem.hex $(JTAG_OCD_DIR)/firmware.hex
	cp build/data_mem.hex $(JTAG_OCD_DIR)/data_mem.hex
	cp sw/bootloader/bootrom.hex $(JTAG_OCD_DIR)/
	echo "00000000" > $(JTAG_OCD_DIR)/ai_sram_init.hex
	@echo "[JTAG-OPENOCD] Build done. Run: cd $(JTAG_OCD_DIR) && ./jtag_openocd_sim ; in a second terminal: openocd -f rtl/debug/openocd/blogic_sim.cfg"

# OpenOCD ucdan-uca demo (JTAG_DEBUG secenegi, Gun 2): scripts/run_jtag_openocd.sh simi
# arka planda baslatir (binary yoksa once jtag-openocd-build), TCP 9999 dinlenince
# openocd'yi blogic_sim.cfg + demo_halt_regs_mem.tcl ile kosar (halt, reg pc/a0
# yaz-oku, progbuf ile 0x2_1000 mww/mdw, resume/halt), loglari logs/jtag/ altina
# yazar, 'Q' ile simin bitmesini bekler ve VERDICT PASS/FAIL (cikis 0/1) verir.
jtag-openocd:
	bash scripts/run_jtag_openocd.sh

# gdb demosu (JTAG_DEBUG secenegi, Gun 3): scripts/run_jtag_gdb.sh simi ve openocd'yi
# (yalniz blogic_sim.cfg: init + halt, gdb sunucusu :3333) arka planda baslatir,
# gdb-multiarch -batch -x rtl/debug/openocd/demo_gdb.gdb build/test.elf kosar
# (reset halt, break main + continue, x/i, stepi, register/bellek yaz-oku,
# monitor resume/halt, monitor shutdown -> sim 'Q' ile biter), loglar logs/jtag/
# (gdb.log, openocd_gdb.log, sim_gdb.log), VERDICT PASS/FAIL (cikis 0/1).
jtag-gdb:
	bash scripts/run_jtag_gdb.sh

# GERCEK KARTTA OpenOCD demosu (6 Eylul 2026 PASS). Onkosul: kartta fpga_top.bit
# (BSCANE2 TAP) yuklu, FT2232H usbipd ile WSL'e verilmis (scripts/jtag_kart_wsl.ps1),
# Vivado hw_server kapali. Kanit: rtl/debug/openocd/demo_run_board_<tarih>.log
jtag-board:
	bash scripts/run_jtag_board.sh

# JTAG kapsama raporu (JTAG_DEBUG secenegi, bosluk G-14). README 10.10 tablosundaki
# kapsama satirinin COMMIT'LI kaniti: jtag-sim'i --coverage-line ile kosar,
# LCOV bilgisini ve modul bazli satir ozetini rtl/debug/sim/ altina yazar.
# Kosu logunun tarihli kopyasi logs/jtag/ altina gider (izlenmez; *.log
# .gitignore'da - rapor dosyalari izlenir, log izlenmez).
JTAG_COV_DIR = rtl/debug/sim
jtag-cov:
	@mkdir -p $(JTAG_COV_DIR)
	# The waiver file is already on the jtag-sim command line.
	$(MAKE) jtag-sim TBCOV=--coverage-line
	verilator_coverage --write-info $(JTAG_COV_DIR)/jtag_cov.info $(JTAG_DIR)/coverage.dat
	@awk -F'[:,]' '/^SF:/ { f = $$2; next } \
	    /^DA:/ { tot[f]++; if ($$3 > 0) hit[f]++ } \
	    END { printf "%-58s %6s %6s %7s\n", "file", "hit", "lines", "percent"; \
	          for (k in tot) printf "%-58s %6d %6d %6.1f%%\n", k, hit[k], tot[k], 100.0*hit[k]/tot[k] }' \
	    $(JTAG_COV_DIR)/jtag_cov.info | sort > $(JTAG_COV_DIR)/jtag_cov_summary.txt
	@mkdir -p logs/jtag && cp $(JTAG_DIR)/jtag_run.log logs/jtag/jtag_cov_run_$$(date +%Y-%m-%d).log
	@echo "--- line coverage per module ($(JTAG_COV_DIR)/jtag_cov_summary.txt) ---"
	@grep -E 'axi_dm_slave|soc_axi_interconnect|soc_top|dmi_jtag|dmi_cdc|dm_csrs|dm_mem|dm_sba|dm_top' \
	    $(JTAG_COV_DIR)/jtag_cov_summary.txt || true
	@echo "[JTAG-COV] Report only, not a pass/fail check: $(JTAG_COV_DIR)/jtag_cov_summary.txt (run log, not committed: logs/jtag/jtag_cov_run_*.log)"

# axi_dm_slave YONLU birim testi (JTAG_DEBUG secenegi, bosluk G-08). Kopru bugune
# kadar yalniz uctan uca dogrulandi; bugunku master (obi_to_axi) r_ready/
# b_ready'yi hep yuksek tuttugu icin "yanit tuketilmeden bekleme" (resp_pending)
# hic olusmadi -> ilgili SVA vakumda geciyordu. Bu TB r_ready/b_ready'yi ayri
# kontrol eder, w_strb != 1111 yazar, ayni cevrimde veri+buyruk istegi surer ve
# ucustaki istegi resetler. dm_top gercek ornekle baglidir (soc_top parametreleri).
JTAG_BRIDGE_DIR = obj_dir_jtag_bridge
jtag-bridge-sim:
	rm -rf $(JTAG_BRIDGE_DIR)
	verilator --binary $(TBCOV) --timing --top-module axi_dm_slave_tb \
	    -Mdir $(JTAG_BRIDGE_DIR) -o axi_dm_slave_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f rtl/debug/jtag_files.f \
	    +incdir+rtl/bus/axi/include \
	    +incdir+rtl/core/cv32e40p/rtl/vendor/pulp_platform_common_cells/include \
	    rtl/core/cv32e40p/rtl/vendor/pulp_platform_common_cells/src/cf_math_pkg.sv \
	    rtl/core/cv32e40p/rtl/vendor/pulp_platform_common_cells/src/fifo_v3.sv \
	    rtl/bus/axi/src/axi_pkg.sv rtl/bus/axi/src/axi_intf.sv \
	    rtl/debug/axi_dm_slave.sv verif/sva/tb_log_pkg.sv verif/tb/axi_dm_slave_tb.sv
	cd $(JTAG_BRIDGE_DIR) && ./axi_dm_slave_sim 2>&1 | tee bridge_run.log
	@python3 scripts/test_report.py jtag-bridge-sim $(JTAG_BRIDGE_DIR) --log $(JTAG_BRIDGE_DIR)/bridge_run.log || true
	@grep -aq "TEST SUCCESS" $(JTAG_BRIDGE_DIR)/bridge_run.log \
	    && echo "[JTAG-BRIDGE-SIM] PASS: 6 of 6 scenarios of the debug module AXI bridge (arbitration, response hold, byte strobes, reset during a request) (log: $(JTAG_BRIDGE_DIR)/bridge_run.log)" \
	    || { echo "[JTAG-BRIDGE-SIM] FAIL (log: $(JTAG_BRIDGE_DIR)/bridge_run.log)"; exit 1; }

# FPGA ust modulunun lint kapisi. Kartta TAP dmi_bscane_tap.sv'dir (Xilinx
# BSCANE2); build_genesys2.tcl onu dmi_jtag_tap.sv YERINE okur, bu yuzden
# hicbir simulasyon hedefi onu gormez. verif/tb/xilinx_prim_stubs.sv yalniz
# lint icin bos primitif kabuklari verir (BSCANE2/IBUFDS/BUFG/MMCME2_BASE/
# STARTUPE2); sentez akisina GIRMEZ. Ayni modul adi (dmi_jtag_tap) iki kez
# derlenmesin diye soc_files.f'ten dmi_jtag_tap.sv satiri cikarilarak gecici
# liste uretilir (yollar depo kokune gore, -f ile CWD'den cozulur).
LINT_DIR = build/lint
LINT_W = -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
         -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-UNOPTFLAT
lint-fpga:
	@command -v verilator >/dev/null 2>&1 || { echo "[LINT-FPGA] FAIL: verilator was not found on PATH"; exit 1; }
	@mkdir -p $(LINT_DIR)
	@grep -v 'dmi_jtag_tap\.sv' soc_files.f > $(LINT_DIR)/soc_files_fpga.f
	-@verilator --lint-only $(LINT_W) -Wno-DECLFILENAME -Wno-VARHIDDEN \
	    --top-module fpga_top -f $(LINT_DIR)/soc_files_fpga.f \
	    rtl/debug/vendor/riscv-dbg/src/dmi_bscane_tap.sv \
	    verif/tb/xilinx_prim_stubs.sv rtl/fpga_top.sv \
	    > $(LINT_DIR)/lint_fpga.log 2>&1
	@grep -oE '%(Error|Warning)[-A-Za-z]*' $(LINT_DIR)/lint_fpga.log | sort | uniq -c > $(LINT_DIR)/hist_fpga.txt || true
	@echo "--- fpga_top lint warnings by type (with the BSCANE2 JTAG TAP) ---"; cat $(LINT_DIR)/hist_fpga.txt
	@if grep -q "%Error" $(LINT_DIR)/lint_fpga.log; then \
	    echo "[LINT-FPGA] FAIL, first errors:"; grep -m5 "%Error" $(LINT_DIR)/lint_fpga.log; exit 1; \
	 else echo "[LINT-FPGA] PASS: fpga_top has no lint errors (MODDUP is the latch/flip-flop pair of cv32e40p_register_file; the FPGA build uses the flip-flop one) (log: $(LINT_DIR)/lint_fpga.log)"; fi

# "JTAG_DEBUG tanimsizken main ile ozdes" iddiasinin betiklenmis kaniti
# (JTAG_DEBUG secenegi, bosluk G-13): referans dosyalari 'git show 73d8dcd:<yol>'
# ile alir (73d8dcd = imzali kosunun RTL'ini tasiyan son main commit'i; birlesme
# sonrasi 'main' HEAD ile ayni oldugu icin sabit commit kullanilir, EQUIV_REF=...
# ile degistirilebilir),
# her iki surumu define VERMEDEN 'verilator -E -P' ile onisler, sabit katlama
# normalizasyonundan sonra kalan diff'i, scripts/jtag_equiv_expected_diffs/
# altindaki SAKLANAN beklenen diff ile BIREBIR karsilastirir. Bir satir bile
# sapma FAIL'dir. Beklenen diff'i bilerek guncellemek icin: '--kaydet'.
jtag-equiv:
	bash scripts/jtag_define_off_equiv.sh

# ASIC lint kapisi: teslim yapilandirmasi (asic/filelist.f = config.yaml ile
# birebir; JTAG_DEBUG/FC1_FIX/I2C_SDA_SYNC tanimlari listenin icinde).
# DIKKAT: sim waiver seti KOPYALANMAZ.
# -Wno-MODDUP ve -Wno-PINMISSING kasitli olarak YOK: modul duplikasyonunu ve
# baglanmamis pinleri yakalamasi gereken tam da bu iki uyaridir (3 PINMISSING
# = cv32e40p debug_halted_o/running_o/havereset_o, kullanilmayan cikislar).
# 3 Eylul gozden gecirme: cikis kodu '| tail -25'ten geliyordu, yani bu hedef
# HICBIR ZAMAN basarisiz olamiyordu (ustelik son 25 satir disindaki %Error
# gorunmuyordu). Artik tam cikti loga yazilir, kapi %Error aramasidir.
# verilator yoksa sahte PASS vermez.
lint:
	@command -v verilator >/dev/null 2>&1 || { echo "[LINT] FAIL: verilator was not found on PATH"; exit 1; }
	@mkdir -p logs/lint
	@cd asic && verilator --lint-only -DSYNTHESIS -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND \
	    -Wno-WIDTHTRUNC -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-UNOPTFLAT \
	    --top-module asic_top -f filelist.f > ../logs/lint/asic_lint.log 2>&1 || true
	@tail -25 logs/lint/asic_lint.log
	@if grep -q '%Error' logs/lint/asic_lint.log; then \
	    echo "[LINT] FAIL: lint errors found (log: logs/lint/asic_lint.log)"; exit 1; \
	 else echo "[LINT] PASS: asic_top, delivered configuration, no lint errors (log: logs/lint/asic_lint.log)"; fi

# SAFE_FSM kaniti: Yosys'un FSM'leri one-hot'a yeniden kodlamasi RTL'deki default
# dalini siler; netlist'e gecersiz durum zorlanip SAFE_FSM'li ve SAFE_FSM'siz
# davranis karsilastirilir (yosys + iverilog gerekir). Ayrinti: docs/SAFE_FSM.md
fsm-safety:
	@bash scripts/fsm_safety_check.sh

# sv2v -> yosys elaborasyon kapisi: sentez oncesi erken uyari
asic-elab:
	@bash scripts/asic_elab.sh

# hizlanma olcumu: HW vs SW referans
soc-perf:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/ai_sw_reference.c SIM_PLUSARGS=+MAX_CYCLES=25000000 $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/ai_sw_reference/result.log \
	    && echo "[SOC-PERF] PASS: inference on the accelerator and in software on the same core (summary: verif/perf_summary.txt, log: logs/sim/ai_sw_reference/)" \
	    || { echo "[SOC-PERF] FAIL (log: logs/sim/ai_sw_reference/)"; exit 1; }
	@python3 scripts/gen_perf_report.py

# --- KF5: UART demo yolu (sartname bolum 5.2 ilk odul kriteri) ---------------
# Gorulmemis bir oznitelik vektorunu host gibi UART0'a surer, firmware'in
# dogru sinifi raporlamasini bekler. Vektor sabit cekirdek 40 kumesinin
# disindan secilir; beklenen sinif sw/ai_model kosimulasyonundan gelir.
AI_UART_INDEX ?= 784
AI_UART_CPB   ?= 64
AI_UART_MAXCYC ?= 6000000

ai-uart-load:
	# Clean first: the frame is generated under build/.
	rm -rf obj_dir build
	@python3 sw/ai_model/make_uart_frame.py --index $(AI_UART_INDEX) --outdir build/uart_demo
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/ai_uart_load_test.c \
	    EXTRA_CFLAGS="-DAI_UART_CPB=$(AI_UART_CPB)" \
	    SIM_PLUSARGS="+CPB=$(AI_UART_CPB) +UART_RX_FILE=../build/uart_demo/frame.bin \
	                  +UART_RX_TRIGGER_FILE=../build/uart_demo/trigger.txt \
	                  +UART_RX_DELAY=20000 +GOLDEN_FILE=../build/uart_demo/golden.txt \
	                  +AI_SRAM_DUMP=../build/uart_demo/ai_sram.hex \
	                  +MAX_CYCLES=$(AI_UART_MAXCYC)"
	@python3 sw/ai_model/check_ai_sram.py build/uart_demo/frame.bin build/uart_demo/ai_sram.hex
	@grep -E "^result=|^uart_rx_" logs/sim/ai_uart_load_test/result.log
	@grep -q "^result=PASS" logs/sim/ai_uart_load_test/result.log \
	    && echo "[UART-DEMO] PASS: a feature vector not used in training was sent over UART_0 and classified correctly (log: logs/sim/ai_uart_load_test/)" \
	    || { echo "[UART-DEMO] FAIL (log: logs/sim/ai_uart_load_test/)"; exit 1; }

# Saha zamanlamasiyla ayni kosu (CPB=434). Yavas: ~10 M cevrim.
# TEKNOFEST demo test harness'inin STREAM yolu (UART1, Pmod JA) simulasyonda:
# demo firmware v2 (sw/demo/demo_main.c) + harness cercevesi (sw/demo/team_icd.json:
# "BLG1" + len16 + 1960 int8 + CRC16-CCITT, sw/demo/harness_frames.py = harness
# FrameBuilder ile bayt-bayt ayni) UART1'e 230400 (CPB 216 = sw2 yukari hizi, kartin en yuksek stream hizi) ARASIZ surulur; 13 senaryo: gecerli
# cerceveler, sifir / doygun / almasik vektorler, kesik cerceve + gecerli, fazla
# baytli cerceve, bozuk CRC, preamble taklidi, arasiz 3 cerceve. Firmware'in
# core UART'a bastigi "RESULT: <sinif>" satirlari bit-exact SW referansinin
# etiketleriyle sirayla karsilastirilir. PASS = [HARNESS-SIM] PASS. (1 Mbps'de
# UART1'in tek baytlik RDR'si CPU gecikmesine yenik dusuyor - o hiz sunulmuyor;
# arasiz akis harness'ten daha zorludur: harness her cerceveden sonra RESULT bekler.
# +UART1_GAPS/+UART1_GAP_CYC ile o bekleme de modellenebilir.)
demo-harness-sim:
	rm -rf obj_dir build logs/sim/demo_main
	@python3 sw/demo/harness_frames.py sim --outdir build/harness_sim
	@printf r > build/harness_sim/r.txt   # 'r' at the end of the run writes the stream counters to the log
	-$(MAKE) -f Makefile.verilator sim FW_SRC=sw/demo/demo_main.c \
	    EXTRA_CFLAGS="-DDEMO_STREAM_CPB=216" \
	    SIM_PLUSARGS="+UART1_RX_FILE=../build/harness_sim/uart1_rx.bin +UART1_CPB=216 \
	                  +UART1_RX_DELAY=8000000 +UART_RX_FILE=../build/harness_sim/r.txt +UART_RX_DELAY=92000000 +MAX_CYCLES=100000000 +RTL_TRACE=0"
	@python3 sw/demo/harness_frames.py check build/harness_sim/expect.txt logs/sim/demo_main/uart.log
	@# (b) UART1 loopback oz-testi ('l'): sim UART1 TX->RX loopback'tedir (enjeksiyon yok);
	@#     firmware kendi cercevesini yollar, RX'ten alir, RESULT basar -> kartta JA1-JA2 jumper ile ayni test
	@printf l > build/harness_sim/l.txt
	-$(MAKE) -f Makefile.verilator sim FW_SRC=sw/demo/demo_main.c \
	    SIM_PLUSARGS="+UART_RX_FILE=../build/harness_sim/l.txt +UART_RX_DELAY=9000000 +MAX_CYCLES=24000000 +RTL_TRACE=0"
	@grep -q "loopback frame received" logs/sim/demo_main/uart.log && [ "$$(grep -c '^RESULT: yes' logs/sim/demo_main/uart.log)" -ge 2 ] \
	    && echo "[HARNESS-SIM] Loopback self-test PASS: a frame sent on UART_1 TX came back on RX and was classified (RESULT: yes) (log: logs/sim/demo_main/uart.log)" \
	    || { echo "[HARNESS-SIM] Loopback self-test FAIL (log: logs/sim/demo_main/uart.log)"; exit 1; }

# Juri araci biciminde rastgele regresyon seti (manifest.csv + vectors/*.bin + dataset_summary.json):
# kart_sweep.py / panel RANDOM SWEEP ureteci (40 adli aile + 8 aileli tohumlu uzatma) +
# bit-exact SW referansindan golden sinif (saf Python, ~0.3 s/vektor). Aracla kosu:
#   python demo_harness.py run -c team_icd.json --manifest <DS_OUT>/manifest.csv
DS_N    ?= 200
DS_SEED ?= 31082026
DS_OUT  ?= build/harness_dataset
DS_K    ?= 10
demo-harness-dataset:
	@python3 sw/demo/make_harness_dataset.py --n $(DS_N) --seed $(DS_SEED) --out $(DS_OUT)

# Ayni setin DS_K vektorluk tohumlu alt kumesi simulasyonda stream yolundan (UART1 230400,
# team_icd.json cercevesi, her cerceveden sonra harness gibi ara) surulur; RESULT
# satirlari manifest'in golden sutunuyla sirayla karsilastirilir -> [HARNESS-SIM] PASS.
# Set yoksa DS_N ornekle uretilir. Firmware DEMO_STREAM_CPB=216 ile yeniden derlenir
# (EXTRA_CFLAGS damgaya girmez), verilated model (obj_dir) korunur.
demo-harness-sim-dataset:
	rm -rf build/harness_sim_ds build/test.elf build/fw_src.stamp logs/sim/demo_main
	@[ -f $(DS_OUT)/manifest.csv ] || python3 sw/demo/make_harness_dataset.py --n $(DS_N) --seed $(DS_SEED) --out $(DS_OUT)
	@python3 sw/demo/harness_frames.py sim --outdir build/harness_sim_ds --manifest $(DS_OUT)/manifest.csv --count $(DS_K)
	@printf r > build/harness_sim_ds/r.txt
	-$(MAKE) -f Makefile.verilator sim FW_SRC=sw/demo/demo_main.c \
	    EXTRA_CFLAGS="-DDEMO_STREAM_CPB=216" \
	    SIM_PLUSARGS="+UART1_RX_FILE=../build/harness_sim_ds/uart1_rx.bin +UART1_CPB=216 +UART1_RX_DELAY=8000000 \
	                  +UART1_GAPS=../build/harness_sim_ds/gaps.txt +UART1_GAP_CYC=600000 \
	                  +UART_RX_FILE=../build/harness_sim_ds/r.txt +UART_RX_DELAY=$$((10000000 + $(DS_K) * 5600000)) \
	                  +MAX_CYCLES=$$((14000000 + $(DS_K) * 5600000)) +RTL_TRACE=0"
	@python3 sw/demo/harness_frames.py check build/harness_sim_ds/expect.txt logs/sim/demo_main/uart.log

ai-uart-load-field:
	$(MAKE) ai-uart-load AI_UART_CPB=434 AI_UART_MAXCYC=16000000

# --- RX enjeksiyonu teshis: uart_loopback.c'yi BIZIM baytimizla besle -------
# uart_loopback.c normalde TX->RX tel loopback'iyle calisir. Burada loopback
# kapali; 'B' baytini surucu veriyor. Gecerse enjeksiyon+RTL RX saglam
# demektir ve hata ai_uart_load_test.c'dedir.
uart-rx-bisect:
	rm -rf obj_dir build
	@mkdir -p build/rxbisect
	@if [ -n "$(BISECT_FRAME)" ]; then cp $(BISECT_FRAME) build/rxbisect/frame.bin; echo "[BISECT] Frame: $(BISECT_FRAME)"; else printf 'B' > build/rxbisect/frame.bin; fi
	@printf 'B'                 > build/rxbisect/trigger.txt
	@printf 'LOOPBACK SUCCESS'  > build/rxbisect/golden.txt
	@echo "[BISECT] Injecting 1 byte ('B'), expected output: LOOPBACK SUCCESS"
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/uart_loopback.c \
	    SIM_PLUSARGS="+CPB=434 +UART_RX_FILE=../build/rxbisect/frame.bin \
	                  +UART_RX_TRIGGER_FILE=../build/rxbisect/trigger.txt \
	                  +UART_RX_DELAY=5000 +GOLDEN_FILE=../build/rxbisect/golden.txt \
	                  +MAX_CYCLES=600000"
	@grep -E "^result=|^uart_rx_" logs/sim/uart_loopback/result.log
	@echo "--- MCU output ---" && cat logs/sim/uart_loopback/uart.log

# ISA uyumluluk C testi (self-checking, DTR bolum 4)
isa-compliance:
	# Rebuild the model, so that RTL changes are picked up.
	rm -rf obj_dir build
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/isa_compliance_test.c $(PASSTHROUGH)
	@grep -q "^result=PASS" logs/sim/isa_compliance_test/result.log \
	    && grep -q ">>> ISA COMPLIANCE PASSED <<<" logs/sim/isa_compliance_test/uart.log \
	    && echo "[ISA-C] PASS: self-checking RV32IMC instruction test (log: logs/sim/isa_compliance_test/)" \
	    || { echo "[ISA-C] FAIL (log: logs/sim/isa_compliance_test/)"; exit 1; }

# riscv-arch-test (ISA uyumluluk)
arch-test:
	@test -d verif/arch_tests/suite/rv32i_m \
	    || { echo "[ARCH] The riscv-arch-test sources are missing: verif/arch_tests/suite/"; \
	         exit 1; }
	bash verif/arch_tests/run_arch_test.sh "$(ARCH_EXT)"

# K3: 1000 ornekli dogruluk penceresi (~4 dk). make ai varsayilan 40'ta kalir.
ai-batch1000:
	python3 sw/ai_model/run_accuracy_window.py --n=1000
	rm -rf obj_dir_ai
	verilator --binary $(TBCOV) -j 0 -Wno-fatal -Wno-WIDTH -Wno-UNUSED -Wno-CASEINCOMPLETE \
	    -GBATCH_N=1000 -GSIM_TIMEOUT_MS=20000 --top-module ai_accel_tb \
	    -Mdir obj_dir_ai -o ai_accel_tb_sim \
	    verif/sva/tb_log_pkg.sv verif/tb/ai_accel_tb.sv rtl/ai_accelerator/ai_accelerator.sv
	./obj_dir_ai/ai_accel_tb_sim +LOGDIR=obj_dir_ai > obj_dir_ai/ai_run.log 2>&1 || true
	@grep -E "class match|BATCH\] (PASS|FAIL)|WATCHDOG" obj_dir_ai/ai_run.log
	python3 sw/ai_model/run_accuracy_window.py --n=1000 --ingest-rtl obj_dir_ai/ai_run.log
	@cp sw/ai_model/accuracy_report.txt sw/ai_model/accuracy_report_n1000.txt
	@echo "[AI-BATCH1000] Written: sw/ai_model/accuracy_report_n1000.txt (1000 samples)"
	@echo "[AI-BATCH1000] Restoring the 40-sample set that make ai expects"
	@python3 sw/ai_model/run_accuracy_window.py > /dev/null
	@rm -rf obj_dir_ai && $(MAKE) ai > /dev/null 2>&1 || true
	@echo "[AI-BATCH1000] accuracy_report.txt is back to 40 samples"
	@grep -q "^SW-RTL class match *: 1000/1000" sw/ai_model/accuracy_report_n1000.txt \
	    || { echo "[AI-BATCH1000] FAIL: software and RTL classes differ (sw/ai_model/accuracy_report_n1000.txt)"; exit 1; }
	@echo "[AI-BATCH1000] PASS: software and RTL give the same class for 1000 of 1000 inputs"

# line coverage: test seti + rapor
coverage:
	bash scripts/run_coverage.sh

# QSPI hata ve sinir yollari: FIFO tasma, flush, status temizleme, geri okuma
# UART yalniz raporlama kanali; CPB=64 sim suresi icin, olculen yollar
# UART hizina bagli degil.
QSPI_ERR_CPB ?= 64
qspi-err:
	rm -rf obj_dir build
	@mkdir -p build/qspi_err
	@printf '[QSPI-ERR] passed=37 failed=0  RESULT: PASS' > build/qspi_err/golden.txt
	$(MAKE) -f Makefile.verilator sim FW_SRC=sw/tests/qspi_fifo_err_test.c \
	    EXTRA_CFLAGS="-DQSPI_ERR_CPB=$(QSPI_ERR_CPB)" \
	    SIM_PLUSARGS="+CPB=$(QSPI_ERR_CPB) \
	                  +GOLDEN_FILE=../build/qspi_err/golden.txt \
	                  +MAX_CYCLES=3000000"
	@grep -E "PASS|FAIL" logs/sim/qspi_fifo_err_test/uart.log | tail -16

# QSPI mod testi: x1/x2/x4 + 4-bayt adres
MODES_DIR = obj_dir_qspi_modes
qspi-modes:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=sw/tests/qspi_modes_test.c
	rm -rf $(MODES_DIR)
	verilator --binary $(TBCOV) --timing --top-module qspi_modes_tb \
	    -Mdir $(MODES_DIR) -o qspi_modes_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f verif/models/spi_flash_model.sv verif/tb/qspi_modes_tb.sv
	cp build/instr_mem.hex $(MODES_DIR)/firmware.hex
	cp build/data_mem.hex  $(MODES_DIR)/data_mem.hex
	cp sw/bootloader/bootrom.hex $(MODES_DIR)/
	echo "00000000" > $(MODES_DIR)/ai_sram_init.hex
	python3 -c "print(chr(10).join(format(i%256,'02x') for i in range(8192)))" > $(MODES_DIR)/flash.hex
	cd $(MODES_DIR) && ./qspi_modes_sim 2>&1 | tee modes_run.log
	@python3 scripts/test_report.py qspi-modes $(MODES_DIR) --log $(MODES_DIR)/modes_run.log || true
	@grep -aq "TEST SUCCESS" $(MODES_DIR)/modes_run.log \
	    && echo "[QSPI-MODES] PASS: x1, x2 and x4 data phases and 4-byte addressing against a flash model (log: $(MODES_DIR)/modes_run.log)" \
	    || { echo "[QSPI-MODES] FAIL (log: $(MODES_DIR)/modes_run.log)"; exit 1; }

# I2C sistem testi: CPU -> AXI -> i2c_master + echo slave
I2C_DIR = obj_dir_i2c_sys
# I2C master blok TB: 6 transfer senaryosu + Fast-mode zamanlama monitoru
I2CM_DIR = obj_dir_i2c_master
i2c-master:
	rm -rf $(I2CM_DIR)
	verilator --binary $(TBCOV) --timing --top-module i2c_master_tb \
	    -Mdir $(I2CM_DIR) -o i2c_master_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    rtl/peripherals/i2c_master_axil.sv verif/tb/i2c_master_tb.sv
	cd $(I2CM_DIR) && ./i2c_master_sim 2>&1 | tee i2c_master_run.log
	@python3 scripts/test_report.py i2c-master $(I2CM_DIR) --log $(I2CM_DIR)/i2c_master_run.log || true
	@grep -aq "\[I2C\] PASS" $(I2CM_DIR)/i2c_master_run.log \
	    && echo "[I2C-MASTER] PASS: I2C master block, 6 transfer scenarios and Fast-mode timing (tLOW, tHIGH, 400 kHz, START/STOP) (log: $(I2CM_DIR)/i2c_master_run.log)" \
	    || { echo "[I2C-MASTER] FAIL (log: $(I2CM_DIR)/i2c_master_run.log)"; exit 1; }

i2c-sys:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=sw/tests/i2c_system_test.c
	rm -rf $(I2C_DIR)
	verilator --binary $(TBCOV) --timing --top-module i2c_system_tb \
	    -Mdir $(I2C_DIR) -o i2c_sys_sim \
	    -Wno-fatal -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
	    -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-MODDUP -Wno-PINMISSING -Wno-UNOPTFLAT \
	    -f soc_files.f verif/models/i2c_slave_model.sv verif/tb/i2c_system_tb.sv
	cp build/instr_mem.hex $(I2C_DIR)/firmware.hex
	cp build/data_mem.hex  $(I2C_DIR)/data_mem.hex
	cp sw/bootloader/bootrom.hex $(I2C_DIR)/
	echo "00000000" > $(I2C_DIR)/ai_sram_init.hex
	cd $(I2C_DIR) && ./i2c_sys_sim 2>&1 | tee i2c_run.log
	@python3 scripts/test_report.py i2c-sys $(I2C_DIR) --log $(I2C_DIR)/i2c_run.log || true
	@grep -aq "TEST SUCCESS" $(I2C_DIR)/i2c_run.log \
	    && echo "[I2C-SYS] PASS: CPU drives the I2C master against an echo slave (write, read, NACK) (log: $(I2C_DIR)/i2c_run.log)" \
	    || { echo "[I2C-SYS] FAIL (log: $(I2C_DIR)/i2c_run.log)"; exit 1; }

# UVM testleri: GPIO + Timer + UART_0 + I2C + YZ hizlandirici (10 test).
# Kisitli rastgele testler z3 ister (Makefile.uvm check_solver kapisi).
uvm:
	$(MAKE) -f Makefile.uvm all

# hepsi: ilk hatada durmaz, sonda ozet basar
test-all:
	@overall=0; rm -f logs/report_index.txt; \
	r=PASS; $(MAKE) regression || { r=FAIL; overall=1; }; \
	ub=PASS; $(MAKE) uart-baud || { ub=FAIL; overall=1; }; \
	us=PASS; $(MAKE) uart-stp  || { us=FAIL; overall=1; }; \
	uf=PASS; $(MAKE) uart-fifo || { uf=FAIL; overall=1; }; \
	uh=PASS; $(MAKE) uart-hispeed || { uh=FAIL; overall=1; }; \
	ubf=PASS; $(MAKE) uart-baud-fast || { ubf=FAIL; overall=1; }; \
	ut=PASS; $(MAKE) uart-stream || { ut=FAIL; overall=1; }; \
	b=PASS; $(MAKE) boot       || { b=FAIL; overall=1; }; \
	q=PASS; $(MAKE) qspi-modes || { q=FAIL; overall=1; }; \
	qe=PASS; $(MAKE) qspi-err || { qe=FAIL; overall=1; }; \
	i2=PASS; $(MAKE) i2c-sys   || { i2=FAIL; overall=1; }; \
	im=PASS; $(MAKE) i2c-master || { im=FAIL; overall=1; }; \
	a=PASS; $(MAKE) ai         || { a=FAIL; overall=1; }; \
	s=PASS; $(MAKE) soc-ai     || { s=FAIL; overall=1; }; \
	p=PASS; $(MAKE) soc-perf   || { p=FAIL; overall=1; }; \
	ir=PASS; $(MAKE) soc-ai-irq || { ir=FAIL; overall=1; }; \
	aa=PASS; $(MAKE) ai-arb || { aa=FAIL; overall=1; }; \
	as=PASS; $(MAKE) soc-ai-strm || { as=FAIL; overall=1; }; \
	st=PASS; $(MAKE) soc-timer || { st=FAIL; overall=1; }; \
	ss=PASS; $(MAKE) soc-strm  || { ss=FAIL; overall=1; }; \
	c=PASS; $(MAKE) arch-test  || { c=FAIL; overall=1; }; \
	u=PASS; $(MAKE) uvm        || { u=FAIL; overall=1; }; \
	js=PASS; $(MAKE) jtag-sim  || { js=FAIL; overall=1; }; \
	jb=PASS; $(MAKE) jtag-bridge-sim || { jb=FAIL; overall=1; }; \
	echo ""; \
	echo "====================================================="; \
	echo " TEST-ALL SUMMARY"; \
	echo "-----------------------------------------------------"; \
	echo "  regression       UART x3, Spike lockstep, QSPI boot     : $$r"; \
	echo "  uart-baud        115200 / 1M / 9600 baud               : $$ub"; \
	echo "  uart-stp         1 / 1.5 / 2 stop bits                 : $$us"; \
	echo "  uart-fifo        UART_0 TX/RX FIFOs, 6 scenarios       : $$uf"; \
	echo "  uart-hispeed     CPB divider, 115200 to 6.25 Mbps      : $$uh"; \
	echo "  uart-baud-fast   SoC at 2 / 2.94 / 6.25 Mbps           : $$ubf"; \
	echo "  uart-stream      UART_1 DMA into AI SRAM               : $$ut"; \
	echo "  boot             boot from QSPI flash                  : $$b"; \
	echo "  qspi-modes       x1/x2/x4, 4-byte addresses            : $$q"; \
	echo "  qspi-err         FIFO, flush and status errors         : $$qe"; \
	echo "  i2c-sys          I2C write/read against a slave        : $$i2"; \
	echo "  i2c-master       I2C block, Fast-mode SCL timing       : $$im"; \
	echo "  ai               accelerator alone, 6 scenarios        : $$a"; \
	echo "  soc-ai           inference from C, polling             : $$s"; \
	echo "  soc-perf         accelerator vs software speed-up      : $$p"; \
	echo "  soc-ai-irq       inference with interrupt              : $$ir"; \
	echo "  ai-arb           AI SRAM arbiter, 6 scenarios          : $$aa"; \
	echo "  soc-ai-strm      inference + stream DMA together       : $$as"; \
	echo "  soc-timer        timer and interrupt                   : $$st"; \
	echo "  soc-strm         UART_1 stream in the SoC              : $$ss"; \
	echo "  arch-test        riscv-arch-test $(ARCH_EXT) vs Spike         : $$c"; \
	echo "  uvm              5 blocks, 10 tests, 20 seeded runs    : $$u"; \
	echo "  jtag-sim         JTAG debug, 17 stages                 : $$js"; \
	echo "  jtag-bridge-sim  debug module bus bridge, 6 scenarios  : $$jb"; \
	echo "  OpenOCD/gdb demos and lint: make jtag-gates, make lint, make lint-fpga"; \
	echo "-----------------------------------------------------"; \
	echo "  What each test checked and which registers it accessed:"; \
	echo "  see logs/report_index.txt (bus_trace.log is next to each report.txt)"; \
	echo "====================================================="; \
	exit $$overall

# TEK KOMUTLA YEREL HER SEY: test-all (18) + kapilar + fiziksel simler + KF5/M3
# kanitlari. Kart (jtag-board) ve VM (asic_run) adimlari disarida kalir;
# jtag-gates icindeki OpenOCD/gdb demolari arac yoksa SKIP der. Sure ~40 dk.
# test-all'in 18 bilesenlik anlami degismez (README 9.2 / dogrulama plani 6).
test-full:
	@overall=0; \
	ta=PASS; $(MAKE) test-all      || { ta=FAIL; overall=1; }; \
	l=PASS;  $(MAKE) lint          || { l=FAIL;  overall=1; }; \
	lf=PASS; $(MAKE) lint-fpga     || { lf=FAIL; overall=1; }; \
	jg=PASS; $(MAKE) jtag-gates    || { jg=FAIL; overall=1; }; \
	as=PASS; $(MAKE) asic-sram-sim || { as=FAIL; overall=1; }; \
	at=PASS; $(MAKE) asic-top-sim  || { at=FAIL; overall=1; }; \
	br=PASS; $(MAKE) boot-real     || { br=FAIL; overall=1; }; \
	ic=PASS; $(MAKE) isa-compliance || { ic=FAIL; overall=1; }; \
	au=PASS; $(MAKE) ai-uart-load  || { au=FAIL; overall=1; }; \
	echo ""; \
	echo "====================================================="; \
	echo " TEST-FULL SUMMARY"; \
	echo "-----------------------------------------------------"; \
	echo "  test-all         18 components, summary above          : $$ta"; \
	echo "  lint             asic_top, delivered configuration     : $$l"; \
	echo "  lint-fpga        fpga_top with the BSCANE2 TAP         : $$lf"; \
	echo "  jtag-gates       JTAG package, OpenOCD and gdb demos   : $$jg"; \
	echo "  asic-sram-sim    boot with the OpenRAM macro models    : $$as"; \
	echo "  asic-top-sim     ASIC top level, 27 macros, inference  : $$at"; \
	echo "  boot-real        C program booted from flash           : $$br"; \
	echo "  isa-compliance   self-checking instruction test        : $$ic"; \
	echo "  ai-uart-load     feature vector over UART, classified  : $$au"; \
	echo "  Not included: make jtag-board (needs the FPGA board), make -C asic asic_run (ASIC flow)"; \
	echo "====================================================="; \
	exit $$overall

# JTAG demo paketi: test-all'daki iki JTAG simulasyonu + lint-fpga + define-off
# izolasyon kaniti (jtag-equiv) + arac varsa OpenOCD/gdb ucdan-uca demolari
# (openocd / gdb-multiarch yoksa SKIP). Ilk hatada durmaz, sonda ozet basar.
jtag-gates:
	@overall=0; \
	js=PASS; $(MAKE) jtag-sim  || { js=FAIL; overall=1; }; \
	jb=PASS; $(MAKE) jtag-bridge-sim || { jb=FAIL; overall=1; }; \
	jlf=PASS; $(MAKE) lint-fpga || { jlf=FAIL; overall=1; }; \
	je=PASS; $(MAKE) jtag-equiv || { je=FAIL; overall=1; }; \
	if command -v openocd >/dev/null 2>&1; then \
	    jo=PASS; $(MAKE) jtag-openocd || { jo=FAIL; overall=1; }; \
	else jo="SKIP (openocd not installed)"; fi; \
	if command -v openocd >/dev/null 2>&1 && command -v $${GDB:-gdb-multiarch} >/dev/null 2>&1; then \
	    jg=PASS; $(MAKE) jtag-gdb || { jg=FAIL; overall=1; }; \
	else jg="SKIP (openocd or $${GDB:-gdb-multiarch} not installed)"; fi; \
	echo ""; \
	echo "====================================================="; \
	echo " JTAG-GATES SUMMARY"; \
	echo "-----------------------------------------------------"; \
	echo "  jtag-sim         17 debug stages, SystemVerilog TAP driver : $$js"; \
	echo "  jtag-bridge-sim  debug module bus bridge                  : $$jb"; \
	echo "  lint-fpga        fpga_top with the BSCANE2 TAP             : $$jlf"; \
	echo "  jtag-equiv       JTAG disabled == RTL of commit 73d8dcd    : $$je"; \
	echo "  jtag-openocd     OpenOCD end-to-end demo                   : $$jo"; \
	echo "  jtag-gdb         $${GDB:-gdb-multiarch} source-level demo        : $$jg"; \
	echo "====================================================="; \
	exit $$overall

# DIKKAT: ELF'te HTIF (tohost/fromhost) yok -> spike KENDI KENDINE CIKMAZ (Ctrl+C).
# Otomatik spike kaniti: make test-all (lockstep TEST 4 + arch-test imzalari).
spike:
	rm -rf build
	$(MAKE) -f Makefile.verilator sw FW_SRC=$(FW_SRC)
	spike --isa=rv32imc -m0x10000:0x2000,0x20000:0x2000 build/test.elf

clean:
	$(MAKE) -f Makefile.verilator clean

logs-clean:
	$(MAKE) -f Makefile.verilator logs-clean

help:
	@printf '%s\n' 'BLogic MCU: make targets'
	@printf '%s\n' 'Logs are written under logs/ and next to each build directory; every test prints the path of its log.'
	@printf '%s\n' 'After a test, its log directory holds:'
	@printf '%s\n' '  report.txt     what the test proves, the checks it made, the registers it accessed, the result'
	@printf '%s\n' '  bus_trace.log  every register access (cycle, address, register, value) and every check, in order'
	@printf '%s\n' 'make sim MEM_TRACE=1 also writes mem_trace.log with every CPU load and store. Test list: docs/TESTS.md'
	@printf '%s\n' ''
	@printf '%s\n' 'Getting started'
	@printf '%s\n' '  make sim                 Build a program (FW_SRC, default sw/tests/uart_hello.c) and run it on the SoC model'
	@printf '%s\n' '  make sim TRACE=1         Same, and write a waveform (VCD) of the run'
	@printf '%s\n' '  make compile             Build the program only'
	@printf '%s\n' '  make verilate            Build the Verilator model of the SoC only'
	@printf '%s\n' '  make test-all            Run the 18 main verification components and print a summary   (about 1 hour)'
	@printf '%s\n' '  make test-full           test-all plus lint, JTAG, ASIC-model and extra SoC tests        (about 1.5 hours)'
	@printf '%s\n' ''
	@printf '%s\n' 'SoC regression'
	@printf '%s\n' '  make regression          UART output at 3 baud rates, Spike lockstep (2 programs), boot from QSPI flash'
	@printf '%s\n' '  make uart-baud           UART_0 at 115200 baud, 1 Mbps and 9600 baud in one run'
	@printf '%s\n' '  make isa-compliance      Self-checking RV32IMC instruction test running on the SoC'
	@printf '%s\n' '  make arch-test           Official riscv-arch-test (RV32I, M, C), signatures compared with Spike   (needs Spike)'
	@printf '%s\n' '  make spike               Run FW_SRC on the Spike ISS (interactive, stop with Ctrl+C)'
	@printf '%s\n' ''
	@printf '%s\n' 'Peripherals'
	@printf '%s\n' '  make uart-stp            UART with 1, 1.5 and 2 stop bits (UART testbench)'
	@printf '%s\n' '  make uart-stream         UART_1 stream DMA into the AI SRAM, stop bits and FIFOs, 7 scenarios (UART_1 testbench)'
	@printf '%s\n' '  make soc-strm            UART_1 stream in the SoC, with interrupt 18'
	@printf '%s\n' '  make soc-timer           Timer count, reload, prescaler and interrupt 16'
	@printf '%s\n' '  make soc-addr-guard      XBAR_DECERR option: unmapped addresses no longer alias a memory'
	@printf '%s\n' '  make i2c-sys             I2C master against an echo slave (write, read, NACK)'
	@printf '%s\n' '  make i2c-master          I2C master block TB with a Fast-mode timing monitor'
	@printf '%s\n' '  make qspi-modes          QSPI x1, x2 and x4 data phases and 4-byte addressing against a flash model'
	@printf '%s\n' '  make qspi-err            QSPI FIFO overflow, flush and status error paths'
	@printf '%s\n' '  make boot                Boot ROM loads a program from QSPI flash and runs it'
	@printf '%s\n' '  make boot-real           Same with a C program whose read-only data is copied from flash'
	@printf '%s\n' ''
	@printf '%s\n' 'AI accelerator'
	@printf '%s\n' '  make ai                  Accelerator alone: 6 scenarios (2 recorded audio inputs, 4 synthetic), bit-exact'
	@printf '%s\n' '  make soc-ai              One inference started from C, result read by polling'
	@printf '%s\n' '  make soc-ai-irq          One inference, completion signalled by interrupt 17'
	@printf '%s\n' '  make ai-arb              AI SRAM arbiter block test (owner changes between transactions)'
	@printf '%s\n' '  make soc-ai-strm         Inference and UART_1 stream DMA at the same time'
	@printf '%s\n' '  make soc-perf            Same inference on the accelerator and in software; writes verif/perf_summary.txt'
	@printf '%s\n' '  make soc-sysinfo         BLOGIC_SYSINFO option: identity block at 0x4000_0700 (make sysinfo regenerates it)'
	@printf '%s\n' '  make ai-uart-load        A feature vector sent over UART_0 is loaded and classified'
	@printf '%s\n' '  make ai-acc              Regenerate the 40-sample accuracy check and report   (needs TensorFlow)'
	@printf '%s\n' '  make ai-batch1000        The same check with 1000 samples   (needs TensorFlow, about 4 minutes)'
	@printf '%s\n' ''
	@printf '%s\n' 'Competition demo (UART_1 stream path used by the jury tool)'
	@printf '%s\n' '  make demo-harness-sim          Jury frame format in simulation: 13 stream scenarios and a loopback test'
	@printf '%s\n' '  make demo-harness-dataset      Generate a test set in the jury tool format (DS_N, DS_SEED, DS_OUT)'
	@printf '%s\n' '  make demo-harness-sim-dataset  Stream DS_K vectors of that set through the simulation and check the results'
	@printf '%s\n' ''
	@printf '%s\n' 'UVM'
	@printf '%s\n' '  make uvm                 GPIO, timer, UART_0, I2C and AI accelerator: 10 tests, 20 seeded runs   (needs z3)'
	@printf '%s\n' ''
	@printf '%s\n' 'JTAG debug'
	@printf '%s\n' '  make jtag-sim            17 debug stages driven over the JTAG TAP from SystemVerilog'
	@printf '%s\n' '  make jtag-bridge-sim     Bus bridge of the debug module, 6 scenarios'
	@printf '%s\n' '  make jtag-openocd        OpenOCD connected to the simulation: halt, registers, memory, breakpoint, reset   (needs OpenOCD)'
	@printf '%s\n' '  make jtag-gdb            gdb over OpenOCD: breakpoint on main, step, registers, memory   (needs OpenOCD, gdb-multiarch)'
	@printf '%s\n' '  make jtag-gates          jtag-sim, jtag-bridge-sim, lint-fpga, jtag-equiv and, if installed, the OpenOCD and gdb demos'
	@printf '%s\n' '  make jtag-equiv          With the JTAG option disabled, the RTL equals that of the August 14 signed run (commit 73d8dcd)'
	@printf '%s\n' '  make jtag-cov            Line coverage of jtag-sim; report in rtl/debug/sim/'
	@printf '%s\n' '  make jtag-openocd-build  Only build the OpenOCD-connected simulation'
	@printf '%s\n' '  make jtag-board          OpenOCD on the Genesys 2 board over its USB-JTAG   (needs the board)'
	@printf '%s\n' ''
	@printf '%s\n' 'ASIC'
	@printf '%s\n' '  make lint                Lint of the ASIC top level in the delivered configuration'
	@printf '%s\n' '  make fsm-safety          SAFE_FSM: illegal-state injection into Yosys netlists with and without the option   (needs yosys, iverilog)'
	@printf '%s\n' '  make lint-fpga           Lint of the FPGA top level'
	@printf '%s\n' '  make asic-sram-sim       Boot from flash with the delivered OpenRAM SRAM macro models'
	@printf '%s\n' '  make asic-top-sim        ASIC top level with all 27 SRAM macro models: boot and one inference'
	@printf '%s\n' '  make asic-elab           Elaboration check with sv2v and yosys   (needs sv2v, yosys)'
	@printf '%s\n' ''
	@printf '%s\n' 'Coverage'
	@printf '%s\n' '  make coverage            Line and branch coverage of the SoC tests; report in logs/coverage/'
	@printf '%s\n' '  make coverage-tb         Line coverage of the block testbenches'
	@printf '%s\n' ''
	@printf '%s\n' 'Images and utilities'
	@printf '%s\n' '  make flash-image         Flash image: program at 0x0, data at 0x8000, AI weights at 0x10000 (FW_SRC, FLASH_DATA)'
	@printf '%s\n' '  make flash-bin           The same image as a binary for programming the board'
	@printf '%s\n' '  make bootrom             Regenerate the boot ROM contents from bootrom.hex'
	@printf '%s\n' '  make questa-pack         Program bundles for the Questa waveform flow (verif/questa/README.md)'
	@printf '%s\n' '  make clean               Remove obj_dir/ and build/'
	@printf '%s\n' '  make logs-clean          Remove logs/'

# Questa / ModelSim dalga-formu akisi (verif/questa/README.md): her testin
# firmware/hex paketini verif/questa/fw/<test>/ altina uretir (WSL/Linux,
# RISC-V toolchain gerekir); paketler commit'lenir, Questa makinesinde
# yalniz verif/questa/wave.bat <test> (ya da wave.sh) kosturulur.
questa-pack:
	bash scripts/questa_pack.sh
