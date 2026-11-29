// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_hispeed_tb.sv  -  UART_0 bolucu ve yuksek hiz dogrulamasi (make uart-hispeed)
// ============================================
// 50 MHz saatte her CPB icin:
//   1  bit suresi: 0x55 cercevesinde ilk dusen kenardan son yukselen kenara
//      9 bit = tam 9 x CPB cevrim (eski cekirdek 8'in katina yuvarliyordu)
//   2  TX: 16 rastgele bayt poll'suz yazilir, TB alicisi hepsini dogru cozer
//   3  RX: 16 rastgele bayt arka arkaya (1 stop biti) gonderilir; verici
//      saati -2 %, 0 ve +2 % kaydirilir (gercek zaman gecikmesiyle, saatten
//      bagimsiz); 16 bayt sirayla, tasma ve cerceve hatasi olmadan okunur
// Bir kez: CPB = 3 en kucuk deger 8'e sabitlenir; stop biti 0 olan cerceve
// FSTA[7]'yi kurar ve FIFO'ya girmez; yarim bitten kisa bir 0 darbesi bayt
// uretmez.
`timescale 1ns/1ps
module uart_hispeed_tb;
    import tb_log_pkg::*;
    BusLog blog;

    localparam logic [5:0] A_CPB  = 6'h00;
    localparam logic [5:0] A_RDR  = 6'h08;
    localparam logic [5:0] A_TDR  = 6'h0C;
    localparam logic [5:0] A_CFG  = 6'h10;
    localparam logic [5:0] A_FSTA = 6'h28;
    localparam logic [5:0] A_FCTL = 6'h2C;
    localparam real    CLK_NS = 20.0;            // 50 MHz

    function automatic string reg_name(input logic [5:0] a);
        case (a)
            6'h00: return "UART0.CPB";
            6'h08: return "UART0.RDR";
            6'h0C: return "UART0.TDR";
            6'h10: return "UART0.CFG";
            6'h28: return "UART0.FSTA";
            6'h2C: return "UART0.FCTL";
            default: return $sformatf("UART0+0x%02h", a);
        endcase
    endfunction

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk;

    logic [31:0] awaddr = '0, wdata = '0, araddr = '0;
    logic        awvalid = 1'b0, wvalid = 1'b0, arvalid = 1'b0;
    logic        bready = 1'b1, rready = 1'b1;
    logic [ 3:0] wstrb = 4'hF;
    logic        awready, wready, bvalid, arready, rvalid;
    logic [ 1:0] bresp, rresp;
    logic [31:0] rdata;
    logic        txd;
    logic        rxd = 1'b1;

    uart_axil i_dut (
        .clk_i(clk), .rst_ni(rst_n),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .rxd_i(rxd), .txd_o(txd)
    );

    longint unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- TXD: kenar zamanlari ve cozucu (ideal, CPB cevrimlik bit) ----
    int unsigned  mon_cpb = 434;
    logic [7:0]   tx_bytes [$];
    int unsigned  tx_stop_err = 0;
    longint unsigned fall_t [$];
    longint unsigned rise_t [$];
    logic txd_q = 1'b1;
    always @(posedge clk) begin
        txd_q <= txd;
        if (txd_q && !txd) fall_t.push_back(cyc);
        if (!txd_q && txd) rise_t.push_back(cyc);
    end
    initial begin
        logic [7:0] b;
        forever begin
            @(negedge txd);
            repeat (mon_cpb / 2) @(posedge clk);
            if (txd !== 1'b0) continue;
            for (int i = 0; i < 8; i++) begin
                repeat (mon_cpb) @(posedge clk);
                b[i] = txd;
            end
            repeat (mon_cpb) @(posedge clk);
            if (txd !== 1'b1) tx_stop_err++;
            tx_bytes.push_back(b);
        end
    end

    // ---- RXD surucusu: bit suresi ns cinsinden (saatten bagimsiz) ----
    task automatic drive_byte(input logic [7:0] b, input real bit_ns, input logic stop = 1'b1);
        rxd = 1'b0; #(bit_ns);
        for (int i = 0; i < 8; i++) begin rxd = b[i]; #(bit_ns); end
        rxd = stop; #(bit_ns);
        rxd = 1'b1;
    endtask

    // ---- AXI-Lite (uart_fifo_tb ile ayni) ----
    task automatic axi_write(input logic [5:0] addr, input logic [31:0] data);
        @(negedge clk);
        awaddr <= {26'd0, addr}; wdata <= data; awvalid <= 1'b1; wvalid <= 1'b1;
        do @(negedge clk); while (!(awready && wready));
        @(posedge clk);
        @(negedge clk);
        awvalid <= 1'b0; wvalid <= 1'b0;
        while (!bvalid) @(negedge clk);
        blog.access(cyc, 1'b1, {26'd0, addr}, reg_name(addr), data, 4'hF, bresp);
        @(posedge clk);
    endtask

    task automatic axi_read(input logic [5:0] addr, output logic [31:0] data);
        @(negedge clk);
        araddr <= {26'd0, addr}; arvalid <= 1'b1;
        do @(negedge clk); while (!arready);
        @(posedge clk);
        @(negedge clk);
        arvalid <= 1'b0;
        while (!rvalid) @(negedge clk);
        data = rdata;
        blog.access(cyc, 1'b0, {26'd0, addr}, reg_name(addr), data, 4'hF, rresp);
        @(posedge clk);
    endtask

    task automatic wait_tx_idle();
        logic [31:0] v;
        do axi_read(A_FSTA, v); while (!(v[0] && !v[6]));
        repeat (mon_cpb) @(posedge clk);
    endtask

    // Bir CPB icin 1-3. adimlar
    task automatic run_cpb(input int unsigned cpb, input int unsigned eff);
        logic [31:0] v;
        logic [7:0]  pat [16];
        int unsigned base, n9;
        string tag;
        tag = $sformatf("CPB=%0d (%0.0f baud)", cpb, 50.0e6 / eff);
        blog.note(cyc, tag);
        axi_write(A_CPB, cpb);
        mon_cpb = eff;
        axi_write(A_FCTL, 32'h7);               // FIFO'lari ve bayraklari temizle

        // 1) bit suresi
        fall_t.delete(); rise_t.delete();
        base = tx_bytes.size();
        axi_write(A_TDR, 32'h55);
        wait_tx_idle();
        // 0x55: kenarlar start(0) 1 0 1 0 1 0 1 0 stop(1); ilk dusen -> son yukselen = 9 bit
        n9 = int'(rise_t[rise_t.size() - 1] - fall_t[0]);
        blog.require(cyc, n9 == 9 * eff, $sformatf("%s: 9 bits of 0x55 last exactly 9 x %0d clocks", tag, eff),
                     $sformatf("%0d clocks", n9));
        blog.require(cyc, tx_bytes.size() == base + 1 && tx_bytes[base] == 8'h55,
                     $sformatf("%s: 0x55 decoded", tag), $sformatf("%0d frames", tx_bytes.size() - base));

        // 2) TX patlamasi
        for (int i = 0; i < 16; i++) pat[i] = 8'($urandom);
        base = tx_bytes.size();
        for (int i = 0; i < 16; i++) axi_write(A_TDR, {24'd0, pat[i]});
        wait_tx_idle();
        blog.require(cyc, tx_bytes.size() == base + 16, $sformatf("%s: 16 frames sent", tag),
                     $sformatf("%0d frames", tx_bytes.size() - base));
        for (int i = 0; i < 16; i++)
            if (tx_bytes[base + i] != pat[i])
                blog.require(cyc, 1'b0, $sformatf("%s: TX byte %0d", tag, i),
                             $sformatf("got 0x%02h, sent 0x%02h", tx_bytes[base + i], pat[i]));
        blog.check(cyc, $sformatf("%s: 16 TX bytes decoded in order", tag), 1'b1);
        blog.require(cyc, tx_stop_err == 0, $sformatf("%s: TX stop bits valid", tag));

        // 3) RX, baud farki -2 %, 0, +2 %
        foreach (pat[i]) pat[i] = 8'($urandom);
        for (int k = -1; k <= 1; k++) begin
            real bit_ns;
            bit_ns = real'(eff) * CLK_NS * (1.0 + 0.02 * k);
            for (int i = 0; i < 16; i++) drive_byte(pat[i], bit_ns);
            #(2.0 * bit_ns);
            axi_read(A_FSTA, v);
            blog.require(cyc, v[20:16] == 5'd16 && v[5] == 1'b0 && v[7] == 1'b0,
                         $sformatf("%s, sender %s %%: 16 bytes in the RX FIFO, no overrun or framing error", tag, k < 0 ? "-2" : (k > 0 ? "+2" : "0")),
                         $sformatf("FSTA = 0x%08h", v));
            for (int i = 0; i < 16; i++) begin
                axi_read(A_RDR, v);
                if (v[7:0] != pat[i])
                    blog.require(cyc, 1'b0, $sformatf("%s, sender %s %%: RX byte %0d", tag, k < 0 ? "-2" : (k > 0 ? "+2" : "0"), i),
                                 $sformatf("got 0x%02h, sent 0x%02h", v[7:0], pat[i]));
                axi_write(A_FCTL, 32'h8);
            end
            blog.check(cyc, $sformatf("%s, sender %s %%: 16 RX bytes in order", tag, k < 0 ? "-2" : (k > 0 ? "+2" : "0")), 1'b1);
        end
        $display("[HS] PASS: %s: bit time %0d clocks, TX and RX at -2/0/+2 %%", tag, eff);
    endtask

    int unsigned cpbs [] = '{434, 217, 108, 54, 50, 33, 25, 17, 13, 10, 8};

    initial begin
        string pfx;
        logic [31:0] v;
        int unsigned base;
        pfx = "";
        void'($value$plusargs("LOGDIR=%s", pfx));
        blog = new(pfx, "uart_hispeed_tb register accesses (make uart-hispeed)",
                   "testbench AXI-Lite master -> uart_axil (UART_0 divider and high baud rates)", "cycle");
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        foreach (cpbs[i]) run_cpb(cpbs[i], cpbs[i]);

        // CPB < 8 -> 8
        run_cpb(3, 8);
        $display("[HS] PASS: CPB below 8 runs at 8 clocks per bit");

        // cerceve hatasi ve gurultu, CPB = 25 (2 Mbps)
        axi_write(A_CPB, 25);
        mon_cpb = 25;
        axi_write(A_FCTL, 32'h7);
        drive_byte(8'hA5, 25 * CLK_NS, 1'b0);   // stop biti 0
        #(25 * CLK_NS * 2);
        axi_read(A_FSTA, v);
        blog.require(cyc, v[7] && v[2], "framing error: FSTA[7] set and the byte is not stored",
                     $sformatf("FSTA = 0x%08h", v));
        axi_write(A_FCTL, 32'h4);
        axi_read(A_FSTA, v);
        blog.require(cyc, !v[7], "framing error: FCTL[2] clears FSTA[7]", $sformatf("FSTA = 0x%08h", v));
        rxd = 1'b0; #(25 * CLK_NS * 0.3); rxd = 1'b1;   // yarim bitten kisa darbe
        #(25 * CLK_NS * 12);
        axi_read(A_FSTA, v);
        blog.require(cyc, v[2] && !v[7], "a low pulse shorter than half a bit gives no byte",
                     $sformatf("FSTA = 0x%08h", v));
        drive_byte(8'h3C, 25 * CLK_NS);
        #(25 * CLK_NS * 2);
        axi_read(A_RDR, v);
        blog.require(cyc, v[7:0] == 8'h3C, "receiver recovers after the error and the glitch",
                     $sformatf("RDR = 0x%02h", v[7:0]));
        $display("[HS] PASS: framing error flag, glitch rejection and recovery");

        blog.close();
        $display("");
        $display("*** TEST SUCCESS *** UART high speed: %0d divider settings up to 6.25 Mbps passed", cpbs.size() + 1);
        $finish;
    end

    initial begin
        #200ms;
        blog.fail(cyc, "test finished within 200 ms of simulated time");
        $fatal(1, "[HS] TIMEOUT");
    end

endmodule
