// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_rx_core.sv  -  8N1 alici, bit suresi = CPB saat cevrimi
// ============================================
`timescale 1ns / 1ps

// rxd_i 2 flop ile senkronlanir (eski cekirdekte tek flop vardi). Dusen
// kenardan CPB/2 sonra start biti tekrar orneklenir (1 ise gurultu, iptal),
// sonra her CPB cevrimde bir bit, bit ortasindan orneklenir. Stop biti 1 ise
// valid_o, 0 ise frame_err_o tek cevrim verilir; cerceve hatasinda hat 1'e
// donene kadar yeni start aranmaz. CPB siniri uart_tx_core ile aynidir.
//
// Tolerans: kenar yakalama belirsizligi 1 cevrim. Son ornek (stop) baslangictan
// 9.5 bit sonra oldugundan kabul edilen baud farki yaklasik
// +-(0.5 - 1/CPB) / 9.5: CPB = 8 icin %3.9, CPB >= 50 icin %5'e yakin.
module uart_rx_core #(
    parameter int unsigned MIN_CPB = 8
)(
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic [31:0] cpb_i,
    input  logic        rxd_i,
    output logic [ 7:0] data_o,
    output logic        valid_o,
    output logic        frame_err_o,
    output logic        busy_o
);

    logic [19:0] cpb_eff;
    always_comb begin
        if (cpb_i < 32'(MIN_CPB))      cpb_eff = 20'(MIN_CPB);
        else if (|cpb_i[31:20])        cpb_eff = 20'hF_FFFF;
        else                           cpb_eff = cpb_i[19:0];
    end

    logic rxd_s1, rxd_s2;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rxd_s1 <= 1'b1;
            rxd_s2 <= 1'b1;
        end else begin
            rxd_s1 <= rxd_i;
            rxd_s2 <= rxd_s1;
        end
    end

    typedef enum logic [2:0] { S_IDLE, S_START, S_DATA, S_STOP, S_WAIT_HIGH } st_t;
    st_t         st;
    logic [19:0] cnt;
    logic [ 2:0] bit_idx;
    logic [ 7:0] shreg;

    assign busy_o = (st != S_IDLE);

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            st          <= S_IDLE;
            cnt         <= 20'd0;
            bit_idx     <= 3'd0;
            shreg       <= 8'd0;
            data_o      <= 8'd0;
            valid_o     <= 1'b0;
            frame_err_o <= 1'b0;
        end else begin
            valid_o     <= 1'b0;
            frame_err_o <= 1'b0;
            case (st)
                S_IDLE: if (!rxd_s2) begin
                    st  <= S_START;
                    cnt <= {1'b0, cpb_eff[19:1]} - 20'd1;   // yarim bit
                end
                S_START: if (cnt != 20'd0) cnt <= cnt - 20'd1;
                    else if (rxd_s2) st <= S_IDLE;           // gurultu
                    else begin
                        st      <= S_DATA;
                        cnt     <= cpb_eff - 20'd1;
                        bit_idx <= 3'd0;
                    end
                S_DATA: if (cnt != 20'd0) cnt <= cnt - 20'd1;
                    else begin
                        shreg <= {rxd_s2, shreg[7:1]};
                        cnt   <= cpb_eff - 20'd1;
                        if (bit_idx == 3'd7) st <= S_STOP;
                        bit_idx <= bit_idx + 3'd1;
                    end
                S_STOP: if (cnt != 20'd0) cnt <= cnt - 20'd1;
                    else if (rxd_s2) begin
                        data_o  <= shreg;
                        valid_o <= 1'b1;
                        st      <= S_IDLE;
                    end else begin
                        frame_err_o <= 1'b1;
                        st          <= S_WAIT_HIGH;
                    end
                S_WAIT_HIGH: if (rxd_s2) st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
