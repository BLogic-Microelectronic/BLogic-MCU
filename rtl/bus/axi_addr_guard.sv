// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// axi_addr_guard.sv  -  address guard for a CPU port (XBAR_DECERR)
// ============================================
// Only built with +define+XBAR_DECERR, where soc_top places it between an
// OBI-to-AXI bridge and the crossbar. The delivered (certified v1.1)
// configuration does not contain it.
//
// WHY: soc_axi_interconnect decodes only the top and middle address nibbles
// and sends every other address to a memory ("data_sram = kalan default"):
//   - 0x1002_0000, 0xF000_0000, 0x0002_2000 ... alias the data SRAM
//     (a write silently corrupts a variable),
//   - 0x4000_1000 and up alias UART_0 (periph_decoder looks at addr[11:8]),
//   - on the instruction port every address outside the boot ROM reaches
//     the instruction SRAM.
// The guard checks the exact ranges of the memory map. A request outside
// them never reaches the crossbar; the guard completes it itself:
//   write -> data dropped, B response DECERR
//   read  -> R response DECERR with data ERR_RDATA (0xDEADBEEF on the data
//            port, as periph_decoder returns; 0x0000_0000 on the instruction
//            port, an illegal instruction, so the core takes a trap)
// CV32E40P has no bus error input (obi_to_axi ignores resp), so what the
// software sees is the data, not the response code.
//
// Assumes a single-outstanding master (obi_to_axi). A local response is
// only produced while nothing is pending in the crossbar, so the order of
// responses is preserved.

`timescale 1ns / 1ps

module axi_addr_guard #(
    parameter bit          IS_INSTR         = 1'b0,   // 1: instruction port (read only)
    parameter int unsigned INSTR_SRAM_BYTES = 8192,
    parameter int unsigned DATA_SRAM_BYTES  = 8192,
    parameter int unsigned AI_SRAM_BYTES    = 30720,
    parameter int unsigned BOOT_ROM_BYTES   = 1024,
    parameter bit          HAS_DM           = 1'b0    // JTAG_DEBUG: 0x0004_0000-0x0004_0FFF
)(
    input  logic   clk_i,
    input  logic   rst_ni,
    AXI_BUS.Slave  slv,
    AXI_BUS.Master mst
);

    localparam logic [31:0] BOOT_ROM_BASE   = 32'h0000_0000;
    localparam logic [31:0] INSTR_SRAM_BASE = 32'h0001_0000;
    localparam logic [31:0] DATA_SRAM_BASE  = 32'h0002_0000;
    localparam logic [31:0] AI_SRAM_BASE    = 32'h0003_0000;
    localparam logic [31:0] DM_BASE         = 32'h0004_0000;
    localparam logic [31:0] DM_BYTES        = 32'h0000_1000;
    localparam logic [31:0] PERIPH_BASE     = 32'h4000_0000;
    localparam logic [31:0] PERIPH_BYTES    = 32'h0000_1000;

    localparam logic [31:0] ERR_RDATA = IS_INSTR ? 32'h0000_0000 : 32'hDEAD_BEEF;
    localparam logic [ 1:0] RESP_DECERR = 2'b11;

    function automatic logic in_range(input logic [31:0] a, input logic [31:0] base,
                                      input logic [31:0] size);
        return (a >= base) && (a < base + size);
    endfunction

    // Readable ranges
    function automatic logic rd_legal(input logic [31:0] a);
        if (IS_INSTR)
            return in_range(a, BOOT_ROM_BASE,   BOOT_ROM_BYTES)
                || in_range(a, INSTR_SRAM_BASE, INSTR_SRAM_BYTES)
                || (HAS_DM && in_range(a, DM_BASE, DM_BYTES));
        // the data port cannot read the instruction SRAM or the boot ROM (crossbar design)
        return in_range(a, DATA_SRAM_BASE, DATA_SRAM_BYTES)
            || in_range(a, AI_SRAM_BASE,   AI_SRAM_BYTES)
            || (HAS_DM && in_range(a, DM_BASE, DM_BYTES))
            || in_range(a, PERIPH_BASE,    PERIPH_BYTES);
    endfunction

    // Writable ranges (the instruction port never writes: the crossbar already
    // refuses it, so the guard leaves its write channels untouched)
    function automatic logic wr_legal(input logic [31:0] a);
        if (IS_INSTR) return 1'b1;
        return in_range(a, INSTR_SRAM_BASE, INSTR_SRAM_BYTES)   // the bootloader writes the instruction SRAM
            || in_range(a, DATA_SRAM_BASE,  DATA_SRAM_BYTES)
            || in_range(a, AI_SRAM_BASE,    AI_SRAM_BYTES)
            || (HAS_DM && in_range(a, DM_BASE, DM_BYTES))
            || in_range(a, PERIPH_BASE,     PERIPH_BYTES);
    endfunction

    logic ar_ok, aw_ok;
    assign ar_ok = rd_legal(slv.ar_addr);
    assign aw_ok = wr_legal(slv.aw_addr);

    // ------------------------------------------------------------------
    // Read
    // ------------------------------------------------------------------
    logic                        rd_down_q;    // read pending in the crossbar
    logic                        rd_local_q;   // local DECERR response pending
    logic [$bits(slv.ar_id)-1:0] rd_id_q;

    logic ar_hs_down, ar_hs_local, r_hs_down, r_hs_local;
    assign ar_hs_down  = slv.ar_valid && ar_ok && !rd_local_q && mst.ar_ready;
    assign ar_hs_local = slv.ar_valid && !ar_ok && !rd_local_q && !rd_down_q;
    assign r_hs_down   = mst.r_valid && mst.r_ready && mst.r_last;
    assign r_hs_local  = rd_local_q && slv.r_ready;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rd_down_q  <= 1'b0;
            rd_local_q <= 1'b0;
            rd_id_q    <= '0;
        end else begin
            if (ar_hs_down)      rd_down_q <= 1'b1;
            else if (r_hs_down)  rd_down_q <= 1'b0;
            if (ar_hs_local) begin
                rd_local_q <= 1'b1;
                rd_id_q    <= slv.ar_id;
            end else if (r_hs_local) begin
                rd_local_q <= 1'b0;
            end
        end
    end

    assign mst.ar_id     = slv.ar_id;
    assign mst.ar_addr   = slv.ar_addr;
    assign mst.ar_len    = slv.ar_len;
    assign mst.ar_size   = slv.ar_size;
    assign mst.ar_burst  = slv.ar_burst;
    assign mst.ar_lock   = slv.ar_lock;
    assign mst.ar_cache  = slv.ar_cache;
    assign mst.ar_prot   = slv.ar_prot;
    assign mst.ar_qos    = slv.ar_qos;
    assign mst.ar_region = slv.ar_region;
    assign mst.ar_user   = slv.ar_user;
    assign mst.ar_valid  = slv.ar_valid && ar_ok && !rd_local_q;
    assign slv.ar_ready  = ar_ok ? (mst.ar_ready && !rd_local_q)
                                 : (!rd_local_q && !rd_down_q);

    assign slv.r_id    = rd_local_q ? rd_id_q     : mst.r_id;
    assign slv.r_data  = rd_local_q ? ERR_RDATA   : mst.r_data;
    assign slv.r_resp  = rd_local_q ? RESP_DECERR : mst.r_resp;
    assign slv.r_last  = rd_local_q ? 1'b1        : mst.r_last;
    assign slv.r_user  = rd_local_q ? '0          : mst.r_user;
    assign slv.r_valid = rd_local_q ? 1'b1        : mst.r_valid;
    assign mst.r_ready = slv.r_ready && !rd_local_q;

    // ------------------------------------------------------------------
    // Write
    // ------------------------------------------------------------------
    logic                        wr_down_q;    // write pending in the crossbar
    logic                        aw_got_q;     // AW of the local write accepted
    logic                        w_got_q;      // W of the local write accepted
    logic                        b_local_q;    // local DECERR B response pending
    logic [$bits(slv.aw_id)-1:0] wr_id_q;
    logic                        wr_local;     // current write is completed locally

    // Target of W: local once a local write has started; otherwise decided by
    // the address waiting on AW; with neither, the crossbar (obi_to_axi never
    // starts W without AW).
    assign wr_local = aw_got_q || w_got_q || b_local_q || (slv.aw_valid && !aw_ok);

    logic aw_hs_down, aw_hs_local, w_hs_local, b_hs_down, b_hs_local;
    assign aw_hs_down  = slv.aw_valid && aw_ok && !wr_local && mst.aw_ready;
    assign aw_hs_local = slv.aw_valid && !aw_ok && !aw_got_q && !b_local_q && !wr_down_q;
    assign w_hs_local  = slv.w_valid && wr_local && !w_got_q && !b_local_q && !wr_down_q;
    assign b_hs_down   = mst.b_valid && mst.b_ready;
    assign b_hs_local  = b_local_q && slv.b_ready;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            wr_down_q <= 1'b0;
            aw_got_q  <= 1'b0;
            w_got_q   <= 1'b0;
            b_local_q <= 1'b0;
            wr_id_q   <= '0;
        end else begin
            if (aw_hs_down)      wr_down_q <= 1'b1;
            else if (b_hs_down)  wr_down_q <= 1'b0;

            if (aw_hs_local) begin
                aw_got_q <= 1'b1;
                wr_id_q  <= slv.aw_id;
            end
            if (w_hs_local && slv.w_last) w_got_q <= 1'b1;

            // once AW and the last W are in, give the B response
            if ((aw_got_q || aw_hs_local) && (w_got_q || (w_hs_local && slv.w_last))
                    && !b_local_q) begin
                b_local_q <= 1'b1;
                aw_got_q  <= 1'b0;
                w_got_q   <= 1'b0;
            end else if (b_hs_local) begin
                b_local_q <= 1'b0;
            end
        end
    end

    assign mst.aw_id     = slv.aw_id;
    assign mst.aw_addr   = slv.aw_addr;
    assign mst.aw_len    = slv.aw_len;
    assign mst.aw_size   = slv.aw_size;
    assign mst.aw_burst  = slv.aw_burst;
    assign mst.aw_lock   = slv.aw_lock;
    assign mst.aw_cache  = slv.aw_cache;
    assign mst.aw_prot   = slv.aw_prot;
    assign mst.aw_qos    = slv.aw_qos;
    assign mst.aw_region = slv.aw_region;
    assign mst.aw_atop   = slv.aw_atop;
    assign mst.aw_user   = slv.aw_user;
    assign mst.aw_valid  = slv.aw_valid && aw_ok && !wr_local;
    assign slv.aw_ready  = aw_ok ? (mst.aw_ready && !wr_local)
                                 : (!aw_got_q && !b_local_q && !wr_down_q);

    assign mst.w_data   = slv.w_data;
    assign mst.w_strb   = slv.w_strb;
    assign mst.w_last   = slv.w_last;
    assign mst.w_user   = slv.w_user;
    assign mst.w_valid  = slv.w_valid && !wr_local;
    assign slv.w_ready  = wr_local ? (!w_got_q && !b_local_q && !wr_down_q) : mst.w_ready;

    assign slv.b_id    = b_local_q ? wr_id_q     : mst.b_id;
    assign slv.b_resp  = b_local_q ? RESP_DECERR : mst.b_resp;
    assign slv.b_user  = b_local_q ? '0          : mst.b_user;
    assign slv.b_valid = b_local_q ? 1'b1        : mst.b_valid;
    assign mst.b_ready = slv.b_ready && !b_local_q;

endmodule
