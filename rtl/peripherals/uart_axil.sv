// SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License version 3 only.
// See the LICENSE file in the repository root for the full license text.

// ============================================
// Ostim BLogic Mikroelektronik
// uart_axil.sv  -  AXI-Lite UART cevre birimi
// ============================================
`timescale 1ns / 1ps

// CPB = clk/baud: her bit tam CPB saat cevrimi (uart_tx_core / uart_rx_core),
// en az 8 (50 MHz'te 6.25 Mbps). Eski cekirdek CPB'yi 8'in katina yuvarliyordu.
// STP[1:0]: 00=1 stop, 01=1.5, 1X=2. Ek sure asagidaki sayacla uretiliyor.
//
// TX ve RX FIFO (FIFO_DEPTH bayt, varsayilan 16). Eski tek baytlik
// tutucu yerine geldi; yazilim arayuzu sartname EK-2 ile uyumlu kaldi:
//   TDR yazmasi TX FIFO'ya iter; verici FIFO bos degilken kendiliginden
//     gonderir. CFG[2] TX_DONE, bir cerceve bitip TX FIFO bos kalinca kurulur.
//   CFG[1] RX_DONE = RX FIFO bos degil. RDR bastaki bayti gosterir (okumak
//     dusurmez). CFG'ye bit1=0 yazmak (eski "bayragi temizle") bastaki bayti
//     FIFO'dan atar; FIFO bosken RDR son atilan bayti gostermeye devam eder.
//   FSTA (0x28, RO) ve FCTL (0x2C, WO) FIFO durumunu ve kontrolunu verir.
//   FCTL: [0] TX FIFO bosalt, [1] RX FIFO bosalt, [2] tasma bayraklarini
//   temizle, [3] RX FIFO'nun bastaki baytini at. FIFO_DEPTH en fazla 128.
module uart_axil #(
    parameter int unsigned FIFO_DEPTH = 16
)(
    input  logic        clk_i,
    input  logic        rst_ni,
    
    // AXI4-Lite Slave Arayüzü
    input  logic [31:0] s_axi_awaddr,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [ 3:0] s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [ 1:0] s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    
    input  logic [31:0] s_axi_araddr,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [ 1:0] s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // Fiziksel Pinler
    input  logic        rxd_i,
    output logic        txd_o
);

    // Register adresleri
    localparam logic [5:0] ADDR_CPB  = 6'h00; // baud rate
    localparam logic [5:0] ADDR_STP  = 6'h04; // stop-bit
    localparam logic [5:0] ADDR_RDR  = 6'h08; // okuma verisi (RX FIFO basi)
    localparam logic [5:0] ADDR_TDR  = 6'h0C; // gonderme verisi (TX FIFO'ya iter)
    localparam logic [5:0] ADDR_CFG  = 6'h10; // konfigurasyon
    localparam logic [5:0] ADDR_FSTA = 6'h28; // FIFO durumu (RO)
    localparam logic [5:0] ADDR_FCTL = 6'h2C; // FIFO kontrol (WO, 0 okunur)

    localparam int unsigned LW = $clog2(FIFO_DEPTH) + 1;  // seviye genisligi

    logic [31:0] uart_cpb;
    logic [ 1:0] uart_stp;
    logic [ 7:0] uart_rdr;      // RDR okuma degeri
    logic [ 7:0] uart_tdr;      // son yazilan TDR (geri okuma)
    logic [ 7:0] rdr_last;      // FIFO bosken RDR'nin gosterdigi son bayt
    
    // CFG bayraklari
    logic cfg_tx_en;    // bit 0: TX baslat
    logic cfg_tx_done;  // bit 2: TX bitti (cerceve bitti ve TX FIFO bos)
                        // bit 1: RX hazir = RX FIFO bos degil (cfg_rx_done)

    logic        tx_busy;
    logic        rx_valid;
    logic [ 7:0] rx_data_out;

    logic prev_tx_busy;
    logic tx_start;

    // stop-bit uzatma sinyalleri
    logic [19:0] cpb_eff;      // kullanilan bit suresi (CPB, sinirlanmis)
    logic        rx_ferr;      // cerceve hatasi pulse'i
    logic [19:0] stp_ext_cnt;
    logic        stp_extending;
    logic        tx_done_set;
    logic        stp_ext_load;
    logic        stp_hold;

    logic        wr_cfg_hit;
    logic [31:0] wr_cfg_data;
    logic        wr_tdr_hit;
    logic        wr_fctl_hit;
    logic [ 3:0] wr_fctl_data;

    // FIFO sinyalleri
    logic          txf_empty, txf_full, rxf_empty, rxf_full;
    logic [LW-1:0] txf_level, rxf_level;
    logic [ 7:0]   txf_rdata, rxf_rdata;
    logic          rxf_pop;
    logic          rx_ferr_q;    // yapiskan cerceve hatasi
    logic          tx_ovf, rx_ovr;   // yapiskan tasma bayraklari
    logic          cfg_rx_done;

    // AXI-Lite yazma FSM
    logic aw_en;
    logic [5:0] write_addr;

    assign s_axi_bresp = 2'b00;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            s_axi_awready <= 1'b0;
            s_axi_wready  <= 1'b0;
            s_axi_bvalid  <= 1'b0;
            aw_en         <= 1'b1;
            write_addr    <= 6'd0;
            
            // 50MHz/115200 = 434
            uart_cpb      <= 32'd434;
            uart_stp      <= 2'b00;
            uart_tdr      <= 8'd0;
            wr_cfg_hit    <= 1'b0;
            wr_cfg_data   <= 32'd0;
            wr_tdr_hit    <= 1'b0;
            wr_fctl_hit   <= 1'b0;
            wr_fctl_data  <= 4'd0;
        end else begin
            wr_cfg_hit  <= 1'b0;
            wr_tdr_hit  <= 1'b0;
            wr_fctl_hit <= 1'b0;

            // adres + veri yakala
            if (s_axi_awvalid && s_axi_wvalid && aw_en) begin
                s_axi_awready <= 1'b1;
                s_axi_wready  <= 1'b1;
                write_addr    <= s_axi_awaddr[5:0];
                aw_en         <= 1'b0;
            end else begin
                s_axi_awready <= 1'b0;
                s_axi_wready  <= 1'b0;
            end

            // veri yaz
            if (s_axi_wready && s_axi_wvalid && s_axi_awready && s_axi_awvalid) begin
                case (write_addr)
                    ADDR_CPB: uart_cpb <= s_axi_wdata;
                    ADDR_STP: uart_stp <= s_axi_wdata[1:0];
                    ADDR_TDR: begin uart_tdr <= s_axi_wdata[7:0]; wr_tdr_hit <= 1'b1; end
                    ADDR_CFG: begin
                        wr_cfg_hit  <= 1'b1;
                        wr_cfg_data <= s_axi_wdata;
                    end
                    ADDR_FCTL: begin
                        wr_fctl_hit  <= 1'b1;
                        wr_fctl_data <= s_axi_wdata[3:0];
                    end
                    default: ;
                endcase
            end

            // yanit gonder
            if (s_axi_wready && s_axi_wvalid && s_axi_awready && s_axi_awvalid && !s_axi_bvalid) begin
                s_axi_bvalid <= 1'b1;
            end else if (s_axi_bready && s_axi_bvalid) begin
                s_axi_bvalid <= 1'b0;
                aw_en        <= 1'b1;
            end
        end
    end

    // AXI-Lite okuma FSM
    assign s_axi_rresp = 2'b00;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rdata   <= 32'd0;
        end else begin
            if (s_axi_arvalid && !s_axi_arready) begin
                s_axi_arready <= 1'b1;
            end else begin
                s_axi_arready <= 1'b0;
            end

            if (s_axi_arready && s_axi_arvalid && !s_axi_rvalid) begin
                s_axi_rvalid <= 1'b1;
                    case (s_axi_araddr[5:0])
                        ADDR_CPB:  s_axi_rdata <= uart_cpb;
                        ADDR_STP:  s_axi_rdata <= {30'd0, uart_stp};
                        ADDR_RDR:  s_axi_rdata <= {24'd0, uart_rdr};
                        ADDR_TDR:  s_axi_rdata <= {24'd0, uart_tdr};
                        ADDR_CFG:  s_axi_rdata <= {29'd0, cfg_tx_done, cfg_rx_done, cfg_tx_en};
                        ADDR_FSTA: s_axi_rdata <= fsta;
                        default:   s_axi_rdata <= 32'd0;
                    endcase
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

    // FSTA: [0] TX bos, [1] TX dolu, [2] RX bos, [3] RX dolu,
    //       [4] TX tasma (dolu FIFO'ya TDR yazildi, bayt atildi),
    //       [5] RX tasma (RX FIFO doluyken bayt geldi, bayt atildi),
    //       [6] TX mesgul (cerceve ya da stop uzatmasi suruyor),
    //       [7] RX cerceve hatasi (stop biti 0 geldi, bayt atildi; yapiskan),
    //       [12:8] TX seviye, [20:16] RX seviye.
    logic [31:0] fsta;
    always_comb begin
        fsta        = 32'd0;
        fsta[0]     = txf_empty;
        fsta[1]     = txf_full;
        fsta[2]     = rxf_empty;
        fsta[3]     = rxf_full;
        fsta[4]     = tx_ovf;
        fsta[5]     = rx_ovr;
        fsta[6]     = tx_busy || stp_extending;
        fsta[7]     = rx_ferr_q;
        fsta[8  +: LW] = txf_level;
        fsta[16 +: LW] = rxf_level;
    end

    // RX: CFG[1] = FIFO bos degil; RDR = bastaki bayt, FIFO bosken son atilan.
    // CFG'ye bit1=0 yazmak ya da FCTL[3] bastaki bayti atar.
    assign cfg_rx_done = !rxf_empty;
    assign uart_rdr    = rxf_empty ? rdr_last : rxf_rdata;
    assign rxf_pop     = (wr_cfg_hit && !wr_cfg_data[1]) || (wr_fctl_hit && wr_fctl_data[3]);

    wire txf_flush = wr_fctl_hit && wr_fctl_data[0];
    wire rxf_flush = wr_fctl_hit && wr_fctl_data[1];
    wire err_clr   = wr_fctl_hit && wr_fctl_data[2];

    // Bayrak kontrol
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cfg_tx_en    <= 1'b0;
            cfg_tx_done  <= 1'b0;
            prev_tx_busy <= 1'b0;
            rdr_last     <= 8'd0;
            tx_ovf       <= 1'b0;
            rx_ovr       <= 1'b0;
            rx_ferr_q    <= 1'b0;
        end else begin
            prev_tx_busy <= tx_busy;

            // son cerceve bitti, kuyruk bos
            if (tx_done_set) begin
                cfg_tx_done <= 1'b1;
            end

            // atilan bayt FIFO bosalinca RDR'de kalir
            if (rxf_pop && !rxf_empty) rdr_last <= rxf_rdata;

            // tasmalar: bayt atilir, bayrak FCTL[2] ile temizlenir
            if (err_clr) begin
                tx_ovf <= 1'b0;
                rx_ovr <= 1'b0;
                rx_ferr_q <= 1'b0;
            end
            if (rx_ferr) rx_ferr_q <= 1'b1;
            if (wr_tdr_hit && txf_full && !tx_start) tx_ovf <= 1'b1;
            if (rx_valid && rxf_full && !rxf_pop) rx_ovr <= 1'b1;

            // yazilim yazmasi
            // UART_CFG[0] auto-clear: gonderim bitince HW '0'a ceker (sartname EK-2, v1.3)
            if (tx_done_set) cfg_tx_en <= 1'b0;

            if (wr_cfg_hit) begin
                cfg_tx_en <= wr_cfg_data[0];
                if (!wr_cfg_data[2]) cfg_tx_done <= 1'b0;
            end
        end
    end

    uart_fifo #(.DEPTH(FIFO_DEPTH), .WIDTH(8)) i_tx_fifo (
        .clk_i   ( clk_i      ),
        .rst_ni  ( rst_ni     ),
        .flush_i ( txf_flush  ),
        .push_i  ( wr_tdr_hit ),
        .wdata_i ( uart_tdr   ),
        .pop_i   ( tx_start   ),
        .rdata_o ( txf_rdata  ),
        .empty_o ( txf_empty  ),
        .full_o  ( txf_full   ),
        .level_o ( txf_level  )
    );

    uart_fifo #(.DEPTH(FIFO_DEPTH), .WIDTH(8)) i_rx_fifo (
        .clk_i   ( clk_i       ),
        .rst_ni  ( rst_ni      ),
        .flush_i ( rxf_flush   ),
        .push_i  ( rx_valid    ),
        .wdata_i ( rx_data_out ),
        .pop_i   ( rxf_pop     ),
        .rdata_o ( rxf_rdata   ),
        .empty_o ( rxf_empty   ),
        .full_o  ( rxf_full    ),
        .level_o ( rxf_level   )
    );

    // Stop-bit uzatma: 00=1, 01=+0.5 bit, 1X=+1 bit.
    // Cekirdek busy dusunce sayac yuklenir, hat '1' kalir. Sure bitince
    // FIFO'da bayt varsa sonraki cerceve baslar, yoksa TX_DONE kurulur.
    assign stp_ext_load = prev_tx_busy && !tx_busy && (uart_stp != 2'b00);
    assign stp_hold     = stp_extending || stp_ext_load;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            stp_ext_cnt     <= 20'd0;
            stp_extending   <= 1'b0;
            tx_done_set     <= 1'b0;
        end else begin
            tx_done_set     <= 1'b0;

            if (stp_ext_load) begin
                // 1 stop biti bitti, ek sureyi baslat
                stp_extending <= 1'b1;
                if (uart_stp[1])
                    stp_ext_cnt <= cpb_eff;                      // +1 bit
                else
                    stp_ext_cnt <= {1'b0, cpb_eff[19:1]};        // +0.5 bit
            end else if (stp_extending) begin
                if (stp_ext_cnt > 20'd1) begin
                    stp_ext_cnt <= stp_ext_cnt - 20'd1;
                end else begin
                    stp_extending <= 1'b0;
                    stp_ext_cnt   <= 20'd0;
                    tx_done_set   <= txf_empty && !wr_tdr_hit;  // kuyruk bos: bitti
                end
            end else if (prev_tx_busy && !tx_busy) begin
                tx_done_set <= txf_empty && !wr_tdr_hit;  // 1 stop, kuyruk bos
            end
        end
    end

    // FIFO'da bayt varken ve hat bos (cekirdek bos, stop uzatmasi yok) iken
    // tek cevrimlik baslatma; ayni cevrim bayt FIFO'dan duser. Cekirdek
    // sonraki cevrimde busy olur, cift baslatma olmaz.
    assign tx_start = !txf_empty && !tx_busy && !stp_hold;

    // UART cekirdekleri: bit suresi tam CPB cevrimi (EK-2: baud = f_clk / CPB)
    uart_tx_core i_uart_tx (
        .clk_i     ( clk_i     ),
        .rst_ni    ( rst_ni    ),
        .cpb_i     ( uart_cpb  ),
        .data_i    ( txf_rdata ),
        .valid_i   ( tx_start  ),
        .busy_o    ( tx_busy   ),
        .txd_o     ( txd_o     ),
        .cpb_eff_o ( cpb_eff   )
    );

    uart_rx_core i_uart_rx (
        .clk_i       ( clk_i       ),
        .rst_ni      ( rst_ni      ),
        .cpb_i       ( uart_cpb    ),
        .rxd_i       ( rxd_i       ),
        .data_o      ( rx_data_out ),
        .valid_o     ( rx_valid    ),
        .frame_err_o ( rx_ferr     ),
        .busy_o      (             )
    );

endmodule
