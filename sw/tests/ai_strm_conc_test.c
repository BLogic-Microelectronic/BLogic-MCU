/*
 * SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
 * SPDX-License-Identifier: GPL-3.0-only
 * Licensed under the GNU General Public License version 3 only.
 * See the LICENSE file in the repository root for the full license text.
 */

// ============================================
// Ostim BLogic Mikroelektronik
// ai_strm_conc_test.c  -  AI cikarimi ve UART_1 stream DMA ayni anda
// ============================================
// DOCUMENTATION.md 5.7 madde 12: eski hakem sahipligi kombinasyonel
// seciyordu; AI calisirken stream DMA hic yazamiyor, tek-word kuyrugu
// tasip baytlar kayboluyordu, B yaniti beklerken START gelirse AI
// kilitleniyordu. Yeni hakemde sahip yalniz islemler arasinda degisir ve
// AI + stream birlikte aktifken stream'in bekleyen yazmasi onceliklidir.
//
// Akis: stream DMA 256 bayt icin kurulur (UART_1 TB'de TX->RX loopback,
// CPB 50 = 1 Mbps). 8. bayttan sonra AI START yazilir; kalan baytlar
// cikarim surerken gelir (256 bayt ~128 k cevrim, cikarim ~460 k).
// Kontrol: iki is de biter, tum baytlar DMA tamponunda dogru sirada,
// tampon sonundaki bekci word'u bozulmamis, argmax = 2 (yes_real).
#include "../drivers/blogic_mcu.h"

#define STRM_SADR (*(volatile uint32_t *)(UART1_BASE + 0x14U))
#define STRM_SLEN (*(volatile uint32_t *)(UART1_BASE + 0x18U))
#define STRM_SCTL (*(volatile uint32_t *)(UART1_BASE + 0x1CU))
#define STRM_SSTA (*(volatile uint32_t *)(UART1_BASE + 0x20U))
#define SSTA_BUSY  (1U << 0)
#define SSTA_DONE  (1U << 1)

#define AI_SRAM_BASE   0x00030000U
#define AI_RESULT_OFF  0x00005A58U
#define CTRL_START     (1U << 0)
#define CTRL_CLEAR     (1U << 1)
#define STATUS_BUSY    (1U << 0)
#define STATUS_DONE    (1U << 1)

// AI'nin kullandigi bolgenin (<= 0x0003_5A5B) disinda, uart1_strm_test ile ayni
#define DMA_DST   0x00037000U
#define N_BYTES   256U
#define N_WORDS   (N_BYTES / 4U)
#define SENTINEL  0xA5A5A5A5U
static volatile uint32_t * const dma_buf = (volatile uint32_t *)DMA_DST;

static uint8_t pat(uint32_t i) { return (uint8_t)((i * 37U) ^ 0x5AU); }

static void put_u(uint32_t v) {
    char b[12];
    int  n = 0;
    if (v == 0U) { uart_putc(UART0, '0'); return; }
    while (v != 0U) { b[n++] = (char)('0' + (v % 10U)); v /= 10U; }
    while (n--) uart_putc(UART0, b[n]);
}

int main(void) {
    UART0->CPB = 434;   // rapor kanali
    UART1->CPB = 50;    // stream kanali, 1 Mbps
    uint32_t ok = 1U;

    uart_puts(UART0, "\n[AI-STRM] inference and UART_1 stream DMA at the same time\n");

    // tamponu ve bekci word'unu hazirla (AI bosta, CPU yazabilir)
    for (uint32_t i = 0U; i < N_WORDS; i++) dma_buf[i] = 0xFFFFFFFFU;
    dma_buf[N_WORDS] = SENTINEL;

    AI_ACC->DATA_ADDR = AI_SRAM_BASE;
    AI_ACC->OUT_ADDR  = AI_SRAM_BASE + AI_RESULT_OFF;

    STRM_SADR = DMA_DST;
    STRM_SLEN = N_BYTES;
    STRM_SCTL = 1U;     // start

    uint32_t ai_started_busy = 0U;
    for (uint32_t i = 0U; i < N_BYTES; i++) {
        uart_write(UART1, (char)pat(i));     // TX FIFO doluysa bekler
        if (i == 8U) {
            AI_ACC->CTRL = CTRL_START;
            ai_started_busy = AI_ACC->STATUS & STATUS_BUSY;
        }
    }

    // stream bitsin (cikarim hala suruyor olmali)
    uint32_t tmo = 2000000U;
    while (((STRM_SSTA & SSTA_DONE) == 0U) && (tmo != 0U)) tmo--;
    uint32_t ai_busy_at_strm_done = AI_ACC->STATUS & STATUS_BUSY;
    if (tmo == 0U) { uart_puts(UART0, "[AI-STRM] FAIL: stream DMA did not finish\n"); ok = 0U; }
    else           { uart_puts(UART0, "[AI-STRM] stream DMA done\n"); }

    if (ai_started_busy == 0U) {
        uart_puts(UART0, "[AI-STRM] FAIL: accelerator not busy after START\n"); ok = 0U;
    }
    if (ai_busy_at_strm_done == 0U) {
        // test kurgusu: stream'in tamami cikarim surerken gelmeli
        uart_puts(UART0, "[AI-STRM] FAIL: inference ended before the stream (no overlap)\n"); ok = 0U;
    } else {
        uart_puts(UART0, "[AI-STRM] all 256 bytes arrived while the inference was running\n");
    }

    // AI bitsin
    tmo = 4000000U;
    while (((AI_ACC->STATUS & STATUS_DONE) == 0U) && (tmo != 0U)) tmo--;
    uint32_t st = AI_ACC->STATUS;
    if (tmo == 0U) {
        uart_puts(UART0, "[AI-STRM] FAIL: inference did not finish\n"); ok = 0U;
    } else {
        uint32_t argmax = (st >> 4) & 0xFU;
        uart_puts(UART0, "[AI-STRM] inference done, argmax=");
        put_u(argmax);
        uart_puts(UART0, "\n");
        if (argmax != 2U) { uart_puts(UART0, "[AI-STRM] FAIL: argmax != 2 (yes)\n"); ok = 0U; }
        AI_ACC->CTRL = CTRL_CLEAR;
    }

    // DMA tamponu
    uint32_t bad = 0U;
    for (uint32_t i = 0U; i < N_BYTES; i++) {
        uint8_t b = (uint8_t)(dma_buf[i >> 2] >> ((i & 3U) * 8U));
        if (b != pat(i)) bad++;
    }
    if (dma_buf[N_WORDS] != SENTINEL) {
        uart_puts(UART0, "[AI-STRM] FAIL: sentinel word after the buffer overwritten\n"); ok = 0U;
    }
    if (bad != 0U) {
        uart_puts(UART0, "[AI-STRM] FAIL: wrong bytes in the DMA buffer: ");
        put_u(bad);
        uart_puts(UART0, "\n");
        ok = 0U;
    } else {
        uart_puts(UART0, "[AI-STRM] DMA buffer: 256 of 256 bytes correct\n");
    }

    if (ok != 0U) {
        uart_puts(UART0, "[AI-STRM] PASS\n");
        uart_puts(UART0, "Hello World from BLogic MCU!\n");  // golden
    } else {
        uart_puts(UART0, "[AI-STRM] FAIL\n");
    }
    while (1) { __asm__ volatile("nop"); }
    return 0;
}
