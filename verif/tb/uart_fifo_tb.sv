// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_fifo_tb.sv  -  UART_0 TX/RX FIFO dogrulamasi (make uart-fifo)
// ============================================
// Senaryolar:
//   A  reset: FSTA = TX bos + RX bos, seviyeler 0
//   B  TX patlamasi: 18 TDR yazmasi poll'suz; 17'si sirayla, aralarinda bosluk
//      olmadan gider, 18.si dolu FIFO'ya duser (TX_OVF), CFG[2] ancak son
//      cerceveden sonra kurulur, FCTL[2] TX_OVF'yi temizler
//   C  RX: CPU okumadan 20 bayt gelir; ilk 16'si FIFO'da, RX_FULL ve RX_OVR
//      kurulu; eski yol (CFG[1] bekle, RDR oku, CFG=0) 16 bayti sirayla verir,
//      FIFO bosalinca RDR son bayti gostermeye devam eder
//   D  FCTL[3] tek bayt atar, FCTL[1] RX FIFO'yu bosaltir
//   E  FCTL[0] TX FIFO'yu bosaltir; o an giden cerceve tamamlanir
//   F  sartname ornek akisi (teknotest helloworld.c): TDR + CFG|=1, CFG[2]
//      bekle, CFG&=~4; RX 'A', CFG[1] bekle, CFG&=~2, sonra RDR == 'A';
//      CFG[0] auto-clear
`timescale 1ns/1ps
module uart_fifo_tb;
    import tb_log_pkg::*;
    BusLog blog;

    localparam logic [5:0] A_CPB  = 6'h00;
    localparam logic [5:0] A_STP  = 6'h04;
    localparam logic [5:0] A_RDR  = 6'h08;
    localparam logic [5:0] A_TDR  = 6'h0C;
    localparam logic [5:0] A_CFG  = 6'h10;
    localparam logic [5:0] A_FSTA = 6'h28;
    localparam logic [5:0] A_FCTL = 6'h2C;

    // CPB 64 -> 64 clk/bit: 18 TDR yazmasi (~8 clk) bir cerceveden kisa surer
    localparam int unsigned CPB   = 64;
    localparam int unsigned BITC  = 64;
    localparam int unsigned FRAME = 10 * BITC;   // 1 stop bit
    localparam int unsigned DEPTH = 16;

    function automatic string reg_name(input logic [5:0] a);
        case (a)
            6'h00: return "UART0.CPB";
            6'h04: return "UART0.STP";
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

    int unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- TX hat monitoru: cerceveleri cozer ----
    logic [7:0]  rx_bytes [$];
    int unsigned rx_start [$];
    int unsigned stop_err = 0;
    initial begin
        logic [7:0] b;
        int unsigned s;
        forever begin
            @(negedge txd);
            s = cyc;
            repeat (BITC / 2) @(posedge clk);
            if (txd !== 1'b0) continue;          // sahte kenar
            for (int i = 0; i < 8; i++) begin
                repeat (BITC) @(posedge clk);
                b[i] = txd;
            end
            repeat (BITC) @(posedge clk);
            if (txd !== 1'b1) stop_err++;
            rx_bytes.push_back(b);
            rx_start.push_back(s);
        end
    end

    // ---- RXD surucusu ----
    task automatic drive_byte(input logic [7:0] b);
        rxd <= 1'b0; repeat (BITC) @(posedge clk);
        for (int i = 0; i < 8; i++) begin rxd <= b[i]; repeat (BITC) @(posedge clk); end
        rxd <= 1'b1; repeat (BITC) @(posedge clk);
    endtask

    // ---- AXI-Lite gorevleri (uart_stp_tb ile ayni el sikisma) ----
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

    task automatic expect_reg(input logic [5:0] addr, input logic [31:0] mask,
                              input logic [31:0] exp, input string what);
        logic [31:0] v;
        axi_read(addr, v);
        blog.require(cyc, (v & mask) == exp, what,
                     $sformatf("%s = 0x%08h, masked 0x%08h, expected 0x%08h", reg_name(addr), v, v & mask, exp));
    endtask

    // FSTA bitleri
    localparam logic [31:0] TXE = 32'h01, TXF = 32'h02, RXE = 32'h04, RXF = 32'h08;
    localparam logic [31:0] TXO = 32'h10, RXO = 32'h20, TXB = 32'h40;
    localparam logic [31:0] LVL = 32'h001F_1F00;

    initial begin
        string pfx;
        logic [31:0] v;
        int unsigned base, n_at_done;
        pfx = "";
        void'($value$plusargs("LOGDIR=%s", pfx));
        blog = new(pfx, "uart_fifo_tb register accesses (make uart-fifo)",
                   "testbench AXI-Lite master -> uart_axil (UART_0 with TX/RX FIFO)", "cycle");
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        // ---------------- A ----------------
        blog.note(cyc, "A: reset state");
        expect_reg(A_FSTA, 32'hFFFF_FFFF, TXE | RXE, "A: FSTA after reset is TX empty + RX empty");
        expect_reg(A_CFG,  32'h7, 32'h0, "A: CFG after reset is 0");
        expect_reg(6'h14,  32'hFFFF_FFFF, 32'h0, "A: unmapped 0x14 reads 0");
        axi_write(A_CPB, CPB);
        $display("[A] PASS: reset state of FSTA and CFG");

        // ---------------- B ----------------
        blog.note(cyc, "B: 18 TDR writes without polling");
        base = rx_bytes.size();
        for (int i = 0; i < DEPTH + 2; i++) axi_write(A_TDR, 32'h30 + i);
        expect_reg(A_FSTA, TXF | TXE | TXO | (32'h1F << 8), TXF | TXO | (32'(DEPTH) << 8),
                   "B: after 18 writes the TX FIFO is full (16), one frame is on the line, TX_OVF set");
        expect_reg(A_CFG, 32'h4, 32'h0, "B: CFG[2] TX_DONE not set while the queue is not empty");
        // CFG[2] bekle; kurulduginda tum cerceveler gitmis olmali
        do axi_read(A_CFG, v); while (!v[2]);
        n_at_done = rx_bytes.size() - base;
        repeat (BITC) @(posedge clk);
        blog.require(cyc, n_at_done == DEPTH + 1, "B: CFG[2] sets only after the last of the 17 frames",
                     $sformatf("%0d frames decoded when TX_DONE was seen", n_at_done));
        blog.require(cyc, rx_bytes.size() - base == DEPTH + 1, "B: exactly 17 frames sent, the 18th byte was dropped",
                     $sformatf("%0d frames", rx_bytes.size() - base));
        for (int i = 0; i < DEPTH + 1; i++)
            blog.require(cyc, rx_bytes[base + i] == 8'(32'h30 + i), $sformatf("B: frame %0d carries 0x%02h", i, 8'(32'h30 + i)),
                         $sformatf("got 0x%02h", rx_bytes[base + i]));
        for (int i = 1; i < DEPTH + 1; i++)
            if (rx_start[base + i] - rx_start[base + i - 1] > FRAME + 4)
                blog.require(cyc, 1'b0, "B: frames go back to back",
                             $sformatf("frame %0d started %0d clocks after the previous one, frame is %0d", i,
                                       rx_start[base + i] - rx_start[base + i - 1], FRAME));
        blog.check(cyc, "B: frames go back to back", 1'b1, $sformatf("start-to-start at most %0d clocks", FRAME + 4));
        blog.require(cyc, stop_err == 0, "B: every frame has a valid stop bit", $sformatf("%0d stop errors", stop_err));
        expect_reg(A_FSTA, TXE | TXB | TXO, TXE | TXO, "B: TX FIFO empty, not busy, TX_OVF still set");
        axi_write(A_FCTL, 32'h4);
        expect_reg(A_FSTA, TXO, 32'h0, "B: FCTL[2] clears TX_OVF");
        axi_write(A_CFG, 32'h2);             // TX_DONE temizle, RX'e dokunma
        $display("[B] PASS: 17 bytes back to back, overflow detected, TX_DONE after the last frame");

        // ---------------- C ----------------
        blog.note(cyc, "C: 20 bytes arrive without CPU reads");
        for (int i = 0; i < DEPTH + 4; i++) drive_byte(8'hA0 + 8'(i));
        repeat (4) @(posedge clk);
        expect_reg(A_FSTA, RXE | RXF | RXO | (32'h1F << 16), RXF | RXO | (32'(DEPTH) << 16),
                   "C: RX FIFO full with 16 bytes, RX_OVR set");
        for (int i = 0; i < DEPTH; i++) begin
            expect_reg(A_CFG, 32'h2, 32'h2, $sformatf("C: CFG[1] set before byte %0d", i));
            expect_reg(A_RDR, 32'hFF, 32'hA0 + i, $sformatf("C: RDR gives byte %0d in order", i));
            axi_write(A_CFG, 32'h0);         // eski "RX bayragini temizle" -> bayt atilir
        end
        expect_reg(A_CFG, 32'h2, 32'h0, "C: CFG[1] clear after 16 reads");
        expect_reg(A_FSTA, RXE | LVL, RXE, "C: RX FIFO empty, levels 0");
        expect_reg(A_RDR, 32'hFF, 32'hAF, "C: RDR keeps the last byte read when the FIFO is empty");
        axi_write(A_FCTL, 32'h4);
        expect_reg(A_FSTA, RXO, 32'h0, "C: FCTL[2] clears RX_OVR");
        $display("[C] PASS: 16 bytes buffered in order, overrun detected, legacy read loop works");

        // ---------------- D ----------------
        blog.note(cyc, "D: FCTL[3] pop and FCTL[1] RX flush");
        for (int i = 0; i < 3; i++) drive_byte(8'h51 + 8'(i));
        repeat (4) @(posedge clk);
        expect_reg(A_FSTA, 32'h1F << 16, 32'd3 << 16, "D: 3 bytes in the RX FIFO");
        axi_write(A_FCTL, 32'h8);
        expect_reg(A_RDR, 32'hFF, 32'h52, "D: after FCTL[3] the head is the second byte");
        axi_write(A_FCTL, 32'h2);
        expect_reg(A_FSTA, RXE | (32'h1F << 16), RXE, "D: FCTL[1] empties the RX FIFO");
        $display("[D] PASS: FCTL pop and RX flush");

        // ---------------- E ----------------
        blog.note(cyc, "E: FCTL[0] TX flush");
        base = rx_bytes.size();
        for (int i = 0; i < 5; i++) axi_write(A_TDR, 32'h61 + i);
        axi_write(A_FCTL, 32'h1);
        expect_reg(A_FSTA, TXE, TXE, "E: FCTL[0] empties the TX FIFO");
        do axi_read(A_CFG, v); while (!v[2]);
        repeat (2 * FRAME) @(posedge clk);
        blog.require(cyc, rx_bytes.size() - base == 1 && rx_bytes[base] == 8'h61,
                     "E: only the frame already on the line is sent",
                     $sformatf("%0d frames, first 0x%02h", rx_bytes.size() - base, rx_bytes[base]));
        axi_write(A_CFG, 32'h2);
        $display("[E] PASS: TX flush keeps the frame in progress and drops the rest");

        // ---------------- F ----------------
        blog.note(cyc, "F: specification example flow (teknotest helloworld.c)");
        base = rx_bytes.size();
        axi_write(A_CFG, 32'h0);
        axi_write(A_TDR, 32'h52);            // 'R'
        axi_read(A_CFG, v); axi_write(A_CFG, v | 32'h1);
        do axi_read(A_CFG, v); while (!v[2]);
        blog.require(cyc, v[0] == 1'b0, "F: CFG[0] auto-clears when the transmission ends",
                     $sformatf("CFG = 0x%08h", v));
        axi_write(A_CFG, v & ~32'h4);
        fork drive_byte(8'h41); join_none   // 'A'
        do axi_read(A_CFG, v); while (!v[1]);
        axi_write(A_CFG, v & ~32'h2);
        expect_reg(A_RDR, 32'hFF, 32'h41, "F: RDR reads 'A' after CFG[1] was cleared");
        expect_reg(A_CFG, 32'h7, 32'h0, "F: CFG reads 0 at the end");
        blog.require(cyc, rx_bytes.size() - base == 1 && rx_bytes[base] == 8'h52, "F: 'R' sent once",
                     $sformatf("%0d frames", rx_bytes.size() - base));
        $display("[F] PASS: specification example flow unchanged");

        blog.close();
        $display("");
        $display("*** TEST SUCCESS *** UART FIFO: all 6 scenarios (A to F) passed");
        $finish;
    end

    initial begin
        #20ms;
        blog.fail(cyc, "test finished within 20 ms of simulated time");
        $fatal(1, "[UART-FIFO] TIMEOUT");
    end

endmodule
