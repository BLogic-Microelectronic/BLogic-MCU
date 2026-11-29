// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_tx_core.sv  -  8N1 verici, bit suresi = CPB saat cevrimi
// ============================================
`timescale 1ns / 1ps

// Sartname EK-2: baud = f_clk / UART_CPB. Eski cekirdek (uart_tx.v) bit
// suresini 8'in katina yuvarliyordu (prescale = CPB[18:3]); burada her bit
// tam CPB cevrimdir. CPB, MIN_CPB'den kucukse MIN_CPB, 2^20-1'den buyukse
// 2^20-1 kullanilir. Cerceve: start (0), 8 veri biti LSB once, 1 stop biti.
// Ek stop suresi (1.5 / 2) ust modulde uretilir; busy_o stop biti bitince duser.
module uart_tx_core #(
    parameter int unsigned MIN_CPB = 8
)(
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic [31:0] cpb_i,
    input  logic [ 7:0] data_i,
    input  logic        valid_i,   // busy_o = 0 iken tek cevrim: cerceveyi baslat
    output logic        busy_o,
    output logic        txd_o,
    output logic [19:0] cpb_eff_o   // kullanilan bit suresi (stop uzatmasi icin)
);

    logic [19:0] cpb_eff;
    always_comb begin
        if (cpb_i < 32'(MIN_CPB))      cpb_eff = 20'(MIN_CPB);
        else if (|cpb_i[31:20])        cpb_eff = 20'hF_FFFF;
        else                           cpb_eff = cpb_i[19:0];
    end

    logic [ 9:0] shreg;     // {stop, veri, start}; bosta hepsi 1
    logic [ 3:0] bits_left;
    logic [19:0] cnt;

    assign txd_o     = shreg[0];
    assign cpb_eff_o = cpb_eff;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            shreg     <= '1;
            bits_left <= 4'd0;
            cnt       <= 20'd0;
            busy_o    <= 1'b0;
        end else if (!busy_o) begin
            if (valid_i) begin
                shreg     <= {1'b1, data_i, 1'b0};
                bits_left <= 4'd10;
                cnt       <= cpb_eff - 20'd1;
                busy_o    <= 1'b1;
            end
        end else if (cnt != 20'd0) begin
            cnt <= cnt - 20'd1;
        end else if (bits_left == 4'd1) begin
            busy_o <= 1'b0;                   // stop biti bitti, hat 1'de kalir
        end else begin
            shreg     <= {1'b1, shreg[9:1]};
            bits_left <= bits_left - 4'd1;
            cnt       <= cpb_eff - 20'd1;
        end
    end

endmodule
