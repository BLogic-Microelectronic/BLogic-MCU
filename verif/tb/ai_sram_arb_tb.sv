// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// ai_sram_arb_tb.sv  -  AI SRAM hakemi dogrulamasi (make ai-arb)
// ============================================
// ai_sram_arbiter + axi_sram_wrapper (REG_RDATA=1, SoC'deki AI SRAM ayari).
// Uc master (CPU, AI, stream DMA) TB gorevleriyle surulur. Her master'in
// bekleyen istek sayaci tutulur; istegi olmayan bir master'a B ya da R
// gelirse hata (yanlis yonlendirme). Her okuma bir model bellekle
// karsilastirilir; her islem zaman asimiyla korunur.
//
// Senaryolar:
//   A  bosta CPU yazma / okuma
//   B  5.7 madde 12 yarisi: stream yazmasinin B'si beklerken AI START
//      (ai_active=1) ve AI hemen yazar + okur. B stream'e gitmeli, AI'nin
//      islemleri tamamlanmali (eski hakemde B AI'ye gidiyor, SRAM kilitleniyordu)
//   C  CPU okumasi ucusta (rready tutulu) iken AI aktif olur: R CPU'ya gider,
//      AI ancak sonra baslar
//   D  AI aktifken CPU erisimi AI bitene kadar bekler (eski davranis korunur)
//   E  AI arka arkaya erisirken stream yazmasi araya girer: stream yazmasi
//      sinirli surede (< 16 cevrim) biter, AI devam eder
//   F  rastgele yuk: AI ve stream aktiflik pencereleri, ayrik adres bolgeleri,
//      3000 islem; tum okumalar modelle ayni, yanlis yonlendirme yok
`timescale 1ns/1ps
module ai_sram_arb_tb;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk;

    int unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    int unsigned errors = 0;
    int unsigned checks = 0;
    task automatic check(input bit ok, input string what);
        checks++;
        if (!ok) begin
            errors++;
            $display("[AI-ARB] FAIL @%0d: %s", cyc, what);
        end
    endtask

    AXI_BUS #(.AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(32),
              .AXI_ID_WIDTH(4), .AXI_USER_WIDTH(1)) cpu_bus(), sram_bus();

    logic ai_active = 1'b0, strm_active = 1'b0;

    // AI master
    logic [31:0] ai_awaddr = '0, ai_wdata = '0, ai_araddr = '0;
    logic        ai_awvalid = 1'b0, ai_wvalid = 1'b0, ai_arvalid = 1'b0;
    logic        ai_bready = 1'b1, ai_rready = 1'b1;
    logic        ai_awready, ai_wready, ai_bvalid, ai_arready, ai_rvalid, ai_rlast;
    logic [ 3:0] ai_bid, ai_rid;
    logic [ 1:0] ai_bresp, ai_rresp;
    logic [31:0] ai_rdata;

    // Stream master (yalniz yazma)
    logic [31:0] st_awaddr = '0, st_wdata = '0;
    logic        st_awvalid = 1'b0, st_wvalid = 1'b0, st_bready = 1'b1;
    logic        st_awready, st_wready, st_bvalid;
    logic [ 3:0] st_bid;
    logic [ 1:0] st_bresp;

    ai_sram_arbiter i_dut (
        .clk_i(clk), .rst_ni(rst_n),
        .ai_active(ai_active), .strm_active(strm_active),
        .cpu(cpu_bus),
        .ai_awid(4'd1), .ai_awaddr(ai_awaddr), .ai_awlen(8'd0), .ai_awsize(3'd2),
        .ai_awburst(2'b01), .ai_awvalid(ai_awvalid), .ai_awready(ai_awready),
        .ai_wdata(ai_wdata), .ai_wstrb(4'hF), .ai_wlast(1'b1),
        .ai_wvalid(ai_wvalid), .ai_wready(ai_wready),
        .ai_bid(ai_bid), .ai_bresp(ai_bresp), .ai_bvalid(ai_bvalid), .ai_bready(ai_bready),
        .ai_arid(4'd1), .ai_araddr(ai_araddr), .ai_arlen(8'd0), .ai_arsize(3'd2),
        .ai_arburst(2'b01), .ai_arvalid(ai_arvalid), .ai_arready(ai_arready),
        .ai_rid(ai_rid), .ai_rdata(ai_rdata), .ai_rresp(ai_rresp), .ai_rlast(ai_rlast),
        .ai_rvalid(ai_rvalid), .ai_rready(ai_rready),
        .strm_awid(4'd2), .strm_awaddr(st_awaddr), .strm_awlen(8'd0), .strm_awsize(3'd2),
        .strm_awburst(2'b01), .strm_awvalid(st_awvalid), .strm_awready(st_awready),
        .strm_wdata(st_wdata), .strm_wstrb(4'hF), .strm_wlast(1'b1),
        .strm_wvalid(st_wvalid), .strm_wready(st_wready),
        .strm_bid(st_bid), .strm_bresp(st_bresp), .strm_bvalid(st_bvalid), .strm_bready(st_bready),
        .sram(sram_bus)
    );

    axi_sram_wrapper #(.AXI_ID_WIDTH(4), .SRAM_BYTES(4096), .REG_RDATA(1'b1))
        i_sram (.clk_i(clk), .rst_ni(rst_n), .slv(sram_bus));

    // CPU master sabitleri
    initial begin
        cpu_bus.aw_id = 4'd0; cpu_bus.aw_addr = '0; cpu_bus.aw_len = '0; cpu_bus.aw_size = 3'd2;
        cpu_bus.aw_burst = 2'b01; cpu_bus.aw_lock = 1'b0; cpu_bus.aw_cache = '0; cpu_bus.aw_prot = '0;
        cpu_bus.aw_qos = '0; cpu_bus.aw_region = '0; cpu_bus.aw_atop = '0; cpu_bus.aw_user = '0;
        cpu_bus.aw_valid = 1'b0;
        cpu_bus.w_data = '0; cpu_bus.w_strb = 4'hF; cpu_bus.w_last = 1'b1; cpu_bus.w_user = '0;
        cpu_bus.w_valid = 1'b0; cpu_bus.b_ready = 1'b1;
        cpu_bus.ar_id = 4'd0; cpu_bus.ar_addr = '0; cpu_bus.ar_len = '0; cpu_bus.ar_size = 3'd2;
        cpu_bus.ar_burst = 2'b01; cpu_bus.ar_lock = 1'b0; cpu_bus.ar_cache = '0; cpu_bus.ar_prot = '0;
        cpu_bus.ar_qos = '0; cpu_bus.ar_region = '0; cpu_bus.ar_user = '0;
        cpu_bus.ar_valid = 1'b0; cpu_bus.r_ready = 1'b1;
    end

    // ---------------- model bellek ve yonlendirme denetcisi ----------------
    logic [31:0] model [0:1023];
    initial for (int i = 0; i < 1024; i++) model[i] = 32'h0;

    localparam int M_CPU = 0, M_AI = 1, M_ST = 2;
    int pend_b [3] = '{0, 0, 0};
    int pend_r [3] = '{0, 0, 0};
    int unsigned misroute = 0;

    // negedge: el sikisma bir sonraki posedge'de olur, pend_* ise yalniz
    // posedge'de degisir (ayni zaman adiminda yaris yok)
    always @(negedge clk) if (rst_n) begin
        if (cpu_bus.b_valid && cpu_bus.b_ready && pend_b[M_CPU] == 0) begin misroute++; $display("[AI-ARB] FAIL @%0d: B to CPU with no CPU write pending", cyc); end
        if (ai_bvalid && ai_bready && pend_b[M_AI] == 0)              begin misroute++; $display("[AI-ARB] FAIL @%0d: B to AI with no AI write pending", cyc); end
        if (st_bvalid && st_bready && pend_b[M_ST] == 0)              begin misroute++; $display("[AI-ARB] FAIL @%0d: B to stream with no stream write pending", cyc); end
        if (cpu_bus.r_valid && cpu_bus.r_ready && pend_r[M_CPU] == 0) begin misroute++; $display("[AI-ARB] FAIL @%0d: R to CPU with no CPU read pending", cyc); end
        if (ai_rvalid && ai_rready && pend_r[M_AI] == 0)              begin misroute++; $display("[AI-ARB] FAIL @%0d: R to AI with no AI read pending", cyc); end
    end

    localparam int unsigned TMO = 4000;

    // ---------------- master gorevleri ----------------
    // Not: her master en fazla bir islem tasir (SoC'deki master'lar gibi).
    task automatic m_write(input int m, input logic [31:0] addr, input logic [31:0] data,
                           output bit ok, input int hold_bready = 0);
        int unsigned t0 = cyc;
        ok = 1'b0;
        @(posedge clk); #1;
        case (m)
            M_CPU: begin cpu_bus.aw_addr = addr; cpu_bus.w_data = data; cpu_bus.aw_valid = 1; cpu_bus.w_valid = 1; end
            M_AI:  begin ai_awaddr = addr; ai_wdata = data; ai_awvalid = 1; ai_wvalid = 1; end
            default: begin st_awaddr = addr; st_wdata = data; st_awvalid = 1; st_wvalid = 1; end
        endcase
        if (hold_bready != 0) begin
            case (m) M_CPU: cpu_bus.b_ready = 0; M_AI: ai_bready = 0; default: st_bready = 0; endcase
        end
        forever begin
            bit hs;
            @(posedge clk);
            case (m)
                M_CPU:   hs = cpu_bus.aw_ready && cpu_bus.w_ready;
                M_AI:    hs = ai_awready && ai_wready;
                default: hs = st_awready && st_wready;
            endcase
            if (hs) break;
            if (cyc - t0 > TMO) begin
                $display("[AI-ARB] FAIL @%0d: master %0d write 0x%08h: AW/W never accepted", cyc, m, addr);
                errors++;
                return;
            end
        end
        pend_b[m]++;
        model[addr[11:2]] = data;
        #1;
        case (m)
            M_CPU: begin cpu_bus.aw_valid = 0; cpu_bus.w_valid = 0; end
            M_AI:  begin ai_awvalid = 0; ai_wvalid = 0; end
            default: begin st_awvalid = 0; st_wvalid = 0; end
        endcase
        if (hold_bready != 0) begin
            repeat (hold_bready) @(posedge clk);
            #1;
            case (m) M_CPU: cpu_bus.b_ready = 1; M_AI: ai_bready = 1; default: st_bready = 1; endcase
        end
        forever begin
            bit bv;
            case (m)
                M_CPU:   bv = cpu_bus.b_valid && cpu_bus.b_ready;
                M_AI:    bv = ai_bvalid && ai_bready;
                default: bv = st_bvalid && st_bready;
            endcase
            @(posedge clk);
            if (bv) break;
            if (cyc - t0 > TMO) begin
                $display("[AI-ARB] FAIL @%0d: master %0d write 0x%08h: no B response", cyc, m, addr);
                errors++;
                return;
            end
        end
        pend_b[m]--;
        ok = 1'b1;
    endtask

    task automatic m_read(input int m, input logic [31:0] addr, output logic [31:0] data,
                          output bit ok, input int hold_rready = 0);
        int unsigned t0 = cyc;
        ok = 1'b0;
        data = 'x;
        @(posedge clk); #1;
        case (m)
            M_CPU: begin cpu_bus.ar_addr = addr; cpu_bus.ar_valid = 1; end
            default: begin ai_araddr = addr; ai_arvalid = 1; end
        endcase
        if (hold_rready != 0) begin
            case (m) M_CPU: cpu_bus.r_ready = 0; default: ai_rready = 0; endcase
        end
        forever begin
            bit hs;
            @(posedge clk);
            hs = (m == M_CPU) ? cpu_bus.ar_ready : ai_arready;
            if (hs) break;
            if (cyc - t0 > TMO) begin
                $display("[AI-ARB] FAIL @%0d: master %0d read 0x%08h: AR never accepted", cyc, m, addr);
                errors++;
                return;
            end
        end
        pend_r[m]++;
        #1;
        case (m) M_CPU: cpu_bus.ar_valid = 0; default: ai_arvalid = 0; endcase
        if (hold_rready != 0) begin
            repeat (hold_rready) @(posedge clk);
            #1;
            case (m) M_CPU: cpu_bus.r_ready = 1; default: ai_rready = 1; endcase
        end
        forever begin
            bit rv;
            logic [31:0] d;
            rv = (m == M_CPU) ? (cpu_bus.r_valid && cpu_bus.r_ready) : (ai_rvalid && ai_rready);
            d  = (m == M_CPU) ? cpu_bus.r_data : ai_rdata;
            @(posedge clk);
            if (rv) begin data = d; break; end
            if (cyc - t0 > TMO) begin
                $display("[AI-ARB] FAIL @%0d: master %0d read 0x%08h: no R response", cyc, m, addr);
                errors++;
                return;
            end
        end
        pend_r[m]--;
        ok = 1'b1;
    endtask

    task automatic rd_check(input int m, input logic [31:0] addr, input string what);
        logic [31:0] d; bit ok;
        m_read(m, addr, d, ok);
        check(ok && d === model[addr[11:2]],
              $sformatf("%s: read 0x%08h = 0x%08h, expected 0x%08h", what, addr, d, model[addr[11:2]]));
    endtask

    task automatic wr_check(input int m, input logic [31:0] addr, input logic [31:0] data,
                            input string what, input int hold = 0);
        bit ok;
        m_write(m, addr, data, ok, hold);
        check(ok, $sformatf("%s: write 0x%08h completes", what, addr));
    endtask

    // ---------------- senaryolar ----------------
    int unsigned n_rand = 0;
    int unsigned n_done = 0;

    initial begin
        bit ok;
        logic [31:0] d;
        int unsigned t;

        repeat (5) @(posedge clk);
        #1 rst_n = 1'b1;
        repeat (3) @(posedge clk);

        // A
        $display("[AI-ARB] A: idle CPU write / read");
        wr_check(M_CPU, 32'h000, 32'hC0DE_0001, "A");
        rd_check(M_CPU, 32'h000, "A");

        // B: yaris
        $display("[AI-ARB] B: AI START while the stream write response is pending");
        #1 strm_active = 1'b1;
        fork
            wr_check(M_ST, 32'h400, 32'h5757_0001, "B stream", 6);   // B 6 cevrim tutulur
            begin
                // stream AW kabul edilir edilmez AI aktif olur ve hemen yazar
                @(posedge clk iff (st_awvalid && st_awready));
                #1 ai_active = 1'b1;
                wr_check(M_AI, 32'h800, 32'hA1A1_0001, "B AI");
                rd_check(M_AI, 32'h800, "B AI");
                rd_check(M_AI, 32'h400, "B AI sees the stream word");
            end
        join
        #1 ai_active = 1'b0; strm_active = 1'b0;
        rd_check(M_CPU, 32'h400, "B CPU after");
        rd_check(M_CPU, 32'h800, "B CPU after");

        // C: CPU okumasi ucusta
        $display("[AI-ARB] C: CPU read in flight when the accelerator starts");
        wr_check(M_CPU, 32'h004, 32'hC0DE_0004, "C");
        fork
            begin
                m_read(M_CPU, 32'h004, d, ok, 8);   // rready 8 cevrim tutulur
                check(ok && d == 32'hC0DE_0004, $sformatf("C: CPU read gets its own data (0x%08h)", d));
            end
            begin
                @(posedge clk iff (cpu_bus.ar_valid && cpu_bus.ar_ready));
                #1 ai_active = 1'b1;
                wr_check(M_AI, 32'h804, 32'hA1A1_0004, "C AI");
                rd_check(M_AI, 32'h804, "C AI");
            end
        join
        #1 ai_active = 1'b0;

        // D: AI aktifken CPU bekler
        $display("[AI-ARB] D: CPU access waits while the accelerator is active");
        #1 ai_active = 1'b1;
        t = cyc;
        fork
            begin
                m_read(M_CPU, 32'h804, d, ok);
                check(ok && d == 32'hA1A1_0004, "D: CPU read completes after the accelerator");
                check(cyc - t >= 40, $sformatf("D: CPU read waited for the accelerator (%0d cycles)", cyc - t));
            end
            begin
                for (int i = 0; i < 6; i++) wr_check(M_AI, 32'h808 + 4*i, 32'hA1A1_0100 + i, "D AI");
                repeat (20) @(posedge clk);
                #1 ai_active = 1'b0;
            end
        join

        // E: AI yukte, stream araya girer
        $display("[AI-ARB] E: stream write cuts in while the accelerator is busy");
        #1 ai_active = 1'b1; strm_active = 1'b1;
        fork
            begin
                for (int i = 0; i < 40; i++) begin
                    wr_check(M_AI, 32'h900 + 4*(i%16), 32'hA1A1_0200 + i, "E AI");
                    rd_check(M_AI, 32'h900 + 4*(i%16), "E AI");
                end
            end
            begin
                for (int i = 0; i < 6; i++) begin
                    int unsigned t1;
                    repeat (7 + 3*i) @(posedge clk);
                    t1 = cyc;
                    wr_check(M_ST, 32'h500 + 4*i, 32'h5757_0100 + i, "E stream");
                    check(cyc - t1 < 16, $sformatf("E: stream write %0d done in %0d cycles (< 16)", i, cyc - t1));
                end
            end
        join
        #1 ai_active = 1'b0; strm_active = 1'b0;
        for (int i = 0; i < 6; i++) rd_check(M_CPU, 32'h500 + 4*i, "E CPU after");

        // F: rastgele yuk
        $display("[AI-ARB] F: random traffic, 3000 transactions");
        fork
            // aktiflik penceresi ureteci: master'lar bitene kadar
            begin
                while (n_done < 3) begin
                    repeat ($urandom_range(5, 60)) @(posedge clk);
                    #1 ai_active = $urandom_range(0, 1); strm_active = $urandom_range(0, 1);
                end
                #1 ai_active = 1'b0; strm_active = 1'b0;
            end
            // CPU: 0x000-0x0FC
            begin
                for (int i = 0; i < 1000; i++) begin
                    logic [31:0] a = {20'd0, 4'h0, 6'($urandom_range(0, 63)), 2'b00};
                    if ($urandom_range(0, 1)) wr_check(M_CPU, a, $urandom, "F CPU");
                    else                      rd_check(M_CPU, a, "F CPU");
                    n_rand++;
                end
                n_done++;
            end
            // AI: 0x800-0x8FC, yalniz aktifken
            begin
                for (int i = 0; i < 1000; i++) begin
                    logic [31:0] a = {20'd0, 4'h8, 6'($urandom_range(0, 63)), 2'b00};
                    wait (ai_active);
                    if ($urandom_range(0, 1)) wr_check(M_AI, a, $urandom, "F AI");
                    else                      rd_check(M_AI, a, "F AI");
                    n_rand++;
                end
                n_done++;
            end
            // stream: 0x400-0x4FC, yalniz aktifken
            begin
                for (int i = 0; i < 1000; i++) begin
                    logic [31:0] a = {20'd0, 4'h4, 6'($urandom_range(0, 63)), 2'b00};
                    wait (strm_active);
                    wr_check(M_ST, a, $urandom, "F stream", $urandom_range(0, 1) ? 0 : 3);
                    n_rand++;
                end
                n_done++;
            end
        join
        for (int i = 0; i < 64; i++) begin
            rd_check(M_CPU, 32'h800 + 4*i, "F final AI region");
            rd_check(M_CPU, 32'h400 + 4*i, "F final stream region");
        end

        repeat (10) @(posedge clk);
        check(misroute == 0, $sformatf("no misrouted responses (%0d)", misroute));
        $display("[AI-ARB] %0d checks, %0d errors, %0d random transactions", checks, errors, n_rand);
        if (errors == 0) $display("*** TEST SUCCESS ***");
        else             $display("*** TEST FAILED ***");
        $finish;
    end

    initial begin
        #(20 * 400000);
        $display("[AI-ARB] FAIL: global timeout");
        $display("*** TEST FAILED ***");
        $finish;
    end

endmodule
