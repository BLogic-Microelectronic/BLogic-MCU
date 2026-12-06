// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// fsm_inject_tb.v  -  SAFE_FSM kaniti: Yosys netlist'inde gecersiz durum enjeksiyonu
// ============================================
// scripts/fsm_safety_check.sh tarafindan Icarus ile kosulur. DUT, Yosys'un
// urettigi i2c_master_axil netlist'idir (SAFE_FSM tanimli ya da tanimsiz).
// Reset sonrasi 'state' register'ina tek cevrimlik gecersiz bir deger zorlanir
// (bit hatasi / glitch modeli), sonra FSM'in IDLE'a donup donmedigine bakilir.
//   W        : netlist'teki state genisligi (one-hot ise 5, SAFE_FSM ise 3)
//   INJ_LIST : virgulle ayrilmis enjeksiyon degerleri (makro)
//   IDLE_VAL : IDLE kodu (one-hot: 1, ikili: 0)
`timescale 1ns/1ps
module fsm_inject_tb;
    reg clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    wire        scl, sda_oe;
    wire [31:0] rdata;
    wire [ 1:0] bresp, rresp;
    wire        awr, wr, bv, arr, rv;

    i2c_master_axil dut (
        .clk_i(clk), .rst_ni(rst_n),
        .s_axi_awaddr(32'd0), .s_axi_awvalid(1'b0), .s_axi_awready(awr),
        .s_axi_wdata(32'd0), .s_axi_wstrb(4'd0), .s_axi_wvalid(1'b0), .s_axi_wready(wr),
        .s_axi_bresp(bresp), .s_axi_bvalid(bv), .s_axi_bready(1'b1),
        .s_axi_araddr(32'd0), .s_axi_arvalid(1'b0), .s_axi_arready(arr),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rv), .s_axi_rready(1'b1),
        .scl_o(scl), .sda_i(1'b1), .sda_oe_o(sda_oe));

    // Icarus acilmis (unpacked) localparam dizisi desteklemez -> paketli birlestirme;
    // ilk eleman en ust bitlerde durur.
    localparam [`INJ_N*`W-1:0] INJ = {`INJ_LIST};
    reg [`W-1:0] v;
    integer i, fails = 0;

    initial begin
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (100) @(posedge clk);
        for (i = 0; i < `INJ_N; i = i + 1) begin
            v = INJ[(`INJ_N-1-i)*`W +: `W];
            @(negedge clk) force dut.state = v;
            @(negedge clk) release dut.state;
            repeat (20000) @(posedge clk);
            if (dut.state == `IDLE_VAL)
                $display("[FSM-INJ] inject %b -> state %b after 20000 cycles: recovered to IDLE", v, dut.state);
            else begin
                $display("[FSM-INJ] inject %b -> state %b after 20000 cycles: LOCKED", v, dut.state);
                fails = fails + 1;
            end
        end
        if (fails == 0) $display("[FSM-INJ] result=RECOVERS (0 of %0d injections locked the FSM)", `INJ_N);
        else            $display("[FSM-INJ] result=LOCKS (%0d of %0d injections locked the FSM)", fails, `INJ_N);
        $finish;
    end
endmodule
