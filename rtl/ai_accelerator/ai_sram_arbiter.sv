// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// ai_sram_arbiter.sv  -  AI SRAM 3:1 AXI4 hakem (islem sonunda sahip degisimi)
// ============================================
`timescale 1ns / 1ps

module ai_sram_arbiter (
    input  logic clk_i,
    input  logic rst_ni,
    input  logic ai_active,
    input  logic strm_active,

    // CPU yolu (crossbar çıkışı)
    AXI_BUS.Slave  cpu,

    // AI accelerator master
    input  logic [ 3:0] ai_awid,
    input  logic [31:0] ai_awaddr,
    input  logic [ 7:0] ai_awlen,
    input  logic [ 2:0] ai_awsize,
    input  logic [ 1:0] ai_awburst,
    input  logic        ai_awvalid,
    output logic        ai_awready,
    input  logic [31:0] ai_wdata,
    input  logic [ 3:0] ai_wstrb,
    input  logic        ai_wlast,
    input  logic        ai_wvalid,
    output logic        ai_wready,
    output logic [ 3:0] ai_bid,
    output logic [ 1:0] ai_bresp,
    output logic        ai_bvalid,
    input  logic        ai_bready,
    input  logic [ 3:0] ai_arid,
    input  logic [31:0] ai_araddr,
    input  logic [ 7:0] ai_arlen,
    input  logic [ 2:0] ai_arsize,
    input  logic [ 1:0] ai_arburst,
    input  logic        ai_arvalid,
    output logic        ai_arready,
    output logic [ 3:0] ai_rid,
    output logic [31:0] ai_rdata,
    output logic [ 1:0] ai_rresp,
    output logic        ai_rlast,
    output logic        ai_rvalid,
    input  logic        ai_rready,

    // UART-stream DMA master (yalnız yazma)
    input  logic [ 3:0] strm_awid,
    input  logic [31:0] strm_awaddr,
    input  logic [ 7:0] strm_awlen,
    input  logic [ 2:0] strm_awsize,
    input  logic [ 1:0] strm_awburst,
    input  logic        strm_awvalid,
    output logic        strm_awready,
    input  logic [31:0] strm_wdata,
    input  logic [ 3:0] strm_wstrb,
    input  logic        strm_wlast,
    input  logic        strm_wvalid,
    output logic        strm_wready,
    output logic [ 3:0] strm_bid,
    output logic [ 1:0] strm_bresp,
    output logic        strm_bvalid,
    input  logic        strm_bready,

    // SRAM yolu
    AXI_BUS.Master sram
);

    // ------------------------------------------------------------
    // Sahiplik: kayitli owner_q, yalniz SRAM bostayken degisir
    // ------------------------------------------------------------
    // Eskiden sahip ai_active / strm_active seviyelerinden kombinasyonel
    // seciliyordu. Stream DMA yazma yaniti (B) beklerken AI START gelirse
    // B accelerator'a gidiyor, SRAM wrapper b_valid dusmedigi icin yeni
    // yazma kabul etmiyor ve accelerator ilk write-back'te kilitleniyordu
    // (DOCUMENTATION.md 5.7 madde 12).
    //
    // Simdi:
    // * Isteyen (want) : AI ve stream ayni anda aktifse stream'in bekleyen
    //   yazmasi (strm_awvalid) oncelikli, yoksa AI; ikisi de aktif degilse
    //   CPU. CPU, AI ya da stream aktifken eskisi gibi bekler.
    // * want != owner_q iken mevcut sahibin YENI adres el sikismalari
    //   kesilir (drain), ucustaki yazma (AW..B) ve okuma (AR..R last)
    //   sayaclari sifira inince owner_q = want olur. Yanitlar her zaman
    //   istegi yapan sahibe gider.
    // * Kesilen valid'in SRAM tarafinda el sikismadan dusmesi
    //   axi_sram_wrapper icin zararsizdir: ready'leri valid'e bagli degil
    //   ve el sikisma olmadan durum tutmaz. Master tarafinda valid yuksek
    //   kalir (AXI uyumlu), ready sahiplik geri gelince verilir.
    // * Stream onceligi: DMA 4 baytta bir tek yazma yapar; AI'nin araya
    //   girmesi en fazla birkac cevrim surer, boylece AI calisirken de
    //   stream'in tek-word kuyrugu tasmaz.
    typedef enum logic [1:0] { OWN_CPU = 2'd0, OWN_AI = 2'd1, OWN_STRM = 2'd2 } own_t;

    own_t owner_q, want;
    always_comb begin
        if (strm_active && (strm_awvalid || !ai_active)) want = OWN_STRM;
        else if (ai_active)                              want = OWN_AI;
        else                                             want = OWN_CPU;
    end

    wire drain = (want != owner_q);

    wire own_cpu  = (owner_q == OWN_CPU);
    wire own_strm = (owner_q == OWN_STRM);
    wire own_ai   = (owner_q == OWN_AI);

    // Ucustaki islem sayaclari (SRAM tarafi el sikismalari)
    logic [1:0] wr_out, rd_out;
    wire aw_hs = sram.aw_valid && sram.aw_ready;
    wire b_hs  = sram.b_valid  && sram.b_ready;
    wire ar_hs = sram.ar_valid && sram.ar_ready;
    wire r_hs  = sram.r_valid  && sram.r_ready && sram.r_last;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            owner_q <= OWN_CPU;
            wr_out  <= 2'd0;
            rd_out  <= 2'd0;
        end else begin
            wr_out <= wr_out + {1'b0, aw_hs} - {1'b0, b_hs};
            rd_out <= rd_out + {1'b0, ar_hs} - {1'b0, r_hs};
            if (drain && (wr_out == 2'd0) && (rd_out == 2'd0) && !aw_hs && !ar_hs)
                owner_q <= want;
        end
    end

    // Yeni istek kapisi: sahip ve drain yok
    wire go_cpu  = own_cpu  && !drain;
    wire go_ai   = own_ai   && !drain;
    wire go_strm = own_strm && !drain;

    // AW kanalı
    assign sram.aw_id     = own_ai ? ai_awid    : own_strm ? strm_awid    : cpu.aw_id;
    assign sram.aw_addr   = own_ai ? ai_awaddr  : own_strm ? strm_awaddr  : cpu.aw_addr;
    assign sram.aw_len    = own_ai ? ai_awlen   : own_strm ? strm_awlen   : cpu.aw_len;
    assign sram.aw_size   = own_ai ? ai_awsize  : own_strm ? strm_awsize  : cpu.aw_size;
    assign sram.aw_burst  = own_ai ? ai_awburst : own_strm ? strm_awburst : cpu.aw_burst;
    assign sram.aw_lock   = own_cpu ? cpu.aw_lock   : 1'b0;
    assign sram.aw_cache  = own_cpu ? cpu.aw_cache  : 4'b0011;
    assign sram.aw_prot   = own_cpu ? cpu.aw_prot   : 3'b000;
    assign sram.aw_qos    = own_cpu ? cpu.aw_qos    : 4'b0000;
    assign sram.aw_region = own_cpu ? cpu.aw_region : 4'b0000;
    assign sram.aw_atop   = own_cpu ? cpu.aw_atop   : 6'b000000;
    assign sram.aw_user   = own_cpu ? cpu.aw_user   : 1'b0;
    assign sram.aw_valid  = go_ai ? ai_awvalid : go_strm ? strm_awvalid : go_cpu ? cpu.aw_valid : 1'b0;

    assign cpu.aw_ready   = go_cpu  && sram.aw_ready;
    assign ai_awready     = go_ai   && sram.aw_ready;
    assign strm_awready   = go_strm && sram.aw_ready;

    // W kanalı
    assign sram.w_data    = own_ai ? ai_wdata : own_strm ? strm_wdata : cpu.w_data;
    assign sram.w_strb    = own_ai ? ai_wstrb : own_strm ? strm_wstrb : cpu.w_strb;
    assign sram.w_last    = own_ai ? ai_wlast : own_strm ? strm_wlast : cpu.w_last;
    assign sram.w_user    = own_cpu ? cpu.w_user : 1'b0;
    // W, AW ile ayni cevrimde gider (wrapper yalniz AW+W birlikteyken yazar)
    assign sram.w_valid   = go_ai ? ai_wvalid : go_strm ? strm_wvalid : go_cpu ? cpu.w_valid : 1'b0;

    assign cpu.w_ready    = go_cpu  && sram.w_ready;
    assign ai_wready      = go_ai   && sram.w_ready;
    assign strm_wready    = go_strm && sram.w_ready;

    // B kanalı
    assign cpu.b_id       = sram.b_id;
    assign cpu.b_resp     = sram.b_resp;
    assign cpu.b_user     = sram.b_user;
    assign cpu.b_valid    = own_cpu && sram.b_valid;

    assign ai_bid         = sram.b_id;
    assign ai_bresp       = sram.b_resp;
    assign ai_bvalid      = own_ai && sram.b_valid;

    assign strm_bid       = sram.b_id;
    assign strm_bresp     = sram.b_resp;
    assign strm_bvalid    = own_strm && sram.b_valid;

    assign sram.b_ready   = own_ai ? ai_bready : own_strm ? strm_bready : cpu.b_ready;

    // AR kanalı (CPU/AI; stream okumaz)
    assign sram.ar_id     = own_ai ? ai_arid    : cpu.ar_id;
    assign sram.ar_addr   = own_ai ? ai_araddr  : cpu.ar_addr;
    assign sram.ar_len    = own_ai ? ai_arlen   : cpu.ar_len;
    assign sram.ar_size   = own_ai ? ai_arsize  : cpu.ar_size;
    assign sram.ar_burst  = own_ai ? ai_arburst : cpu.ar_burst;
    assign sram.ar_lock   = own_ai ? 1'b0      : cpu.ar_lock;
    assign sram.ar_cache  = own_ai ? 4'b0011   : cpu.ar_cache;
    assign sram.ar_prot   = own_ai ? 3'b000    : cpu.ar_prot;
    assign sram.ar_qos    = own_ai ? 4'b0000   : cpu.ar_qos;
    assign sram.ar_region = own_ai ? 4'b0000   : cpu.ar_region;
    assign sram.ar_user   = own_ai ? 1'b0      : cpu.ar_user;
    // stream sahipken CPU okuması bloklanır
    assign sram.ar_valid  = go_ai ? ai_arvalid : (go_cpu ? cpu.ar_valid : 1'b0);

    assign cpu.ar_ready   = go_cpu && sram.ar_ready;
    assign ai_arready     = go_ai  && sram.ar_ready;

    // R kanalı
    assign cpu.r_id       = sram.r_id;
    assign cpu.r_data     = sram.r_data;
    assign cpu.r_resp     = sram.r_resp;
    assign cpu.r_last     = sram.r_last;
    assign cpu.r_user     = sram.r_user;
    assign cpu.r_valid    = own_cpu && sram.r_valid;

    assign ai_rid         = sram.r_id;
    assign ai_rdata       = sram.r_data;
    assign ai_rresp       = sram.r_resp;
    assign ai_rlast       = sram.r_last;
    assign ai_rvalid      = own_ai && sram.r_valid;

    assign sram.r_ready   = own_ai ? ai_rready : cpu.r_ready;

endmodule
