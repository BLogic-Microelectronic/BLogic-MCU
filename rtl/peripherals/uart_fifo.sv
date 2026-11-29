// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_fifo.sv  -  UART TX/RX icin senkron bayt FIFO
// ============================================
`timescale 1ns / 1ps

// Tek saatli FIFO. rdata_o bastaki elemani kombinasyonel verir (show-ahead),
// pop_i o elemani dusurur. Dolu iken push, bos iken pop yok sayilir; ayni
// cevrimde push+pop doluyken de calisir. flush_i her seyin onundedir.
// DEPTH 2'nin kuvveti olmalidir.
module uart_fifo #(
    parameter int unsigned DEPTH = 16,
    parameter int unsigned WIDTH = 8,
    localparam int unsigned AW   = $clog2(DEPTH)
)(
    input  logic             clk_i,
    input  logic             rst_ni,
    input  logic             flush_i,
    input  logic             push_i,
    input  logic [WIDTH-1:0] wdata_i,
    input  logic             pop_i,
    output logic [WIDTH-1:0] rdata_o,
    output logic             empty_o,
    output logic             full_o,
    output logic [AW:0]      level_o
);

    logic [WIDTH-1:0] mem [DEPTH];
    logic [AW:0]      wr_ptr, rd_ptr;   // MSB sarma biti

    assign level_o = wr_ptr - rd_ptr;
    assign empty_o = (wr_ptr == rd_ptr);
    assign full_o  = (wr_ptr[AW] != rd_ptr[AW]) && (wr_ptr[AW-1:0] == rd_ptr[AW-1:0]);
    assign rdata_o = mem[rd_ptr[AW-1:0]];

    wire do_pop  = pop_i && !empty_o;
    wire do_push = push_i && (!full_o || do_pop);

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else if (flush_i) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else begin
            if (do_push) wr_ptr <= wr_ptr + 1'b1;
            if (do_pop)  rd_ptr <= rd_ptr + 1'b1;
        end
    end

    // Veri dizisi resetsiz (alan); bos FIFO'nun icerigi okunmaz.
    always_ff @(posedge clk_i) begin
        if (do_push && !flush_i) mem[wr_ptr[AW-1:0]] <= wdata_i;
    end

endmodule
