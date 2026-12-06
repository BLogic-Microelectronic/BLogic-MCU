/*
 * SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
 * SPDX-License-Identifier: GPL-3.0-only
 * Licensed under the GNU General Public License version 3 only.
 * See the LICENSE file in the repository root for the full license text.
 */

/* ============================================
   Ostim BLogic Mikroelektronik
   sysinfo_test.c  -  BLOGIC_SYSINFO identity block test (make soc-sysinfo)
   ============================================
   Only meaningful on a model built with +define+BLOGIC_SYSINFO. In the
   delivered configuration slot 0x7 has no device and every read returns
   0xDEADBEEF, so this test fails there.

   1. the 14 SYSINFO words match sw/drivers/sysinfo_expected.h, which
      scripts/gen_sysinfo.py generates together with the RTL content
   2. the name words read back as the string "BLogic MCU"
   3. the rest of the slot (words 14..63) reads as 0, so there are no aliases
      inside the slot
   4. the block is read only: a write to it changes nothing
   The SHA-256 body is printed so it can be compared with
   'python3 scripts/gen_sysinfo.py --print' or a sha256sum of the sources.
   ============================================ */
#include "../drivers/blogic_mcu.h"
#include "../drivers/sysinfo_expected.h"

#define SYSINFO_BASE 0x40000700U
#define SYSINFO(i)   (*(volatile uint32_t *)(SYSINFO_BASE + 4U * (uint32_t)(i)))

static const uint32_t expected[SYSINFO_EXP_WORDS] = SYSINFO_EXP_REGS;
static int ok = 1;

static void put_hex(uint32_t v) {
    static const char h[] = "0123456789abcdef";
    for (int i = 28; i >= 0; i -= 4) uart_putc(UART0, h[(v >> i) & 0xFU]);
}

static void check(const char *what, uint32_t got, uint32_t want) {
    if (got != want) {
        uart_puts(UART0, "[SYSINFO]   FAIL ");
        uart_puts(UART0, what);
        uart_puts(UART0, ": 0x");
        put_hex(got);
        uart_puts(UART0, ", expected 0x");
        put_hex(want);
        uart_puts(UART0, "\n");
        ok = 0;
    }
}

int main(void) {
    UART0->CPB = 434;
    uart_puts(UART0, "\n[SYSINFO] BLogic MCU - SYSINFO identity block test\n");

    /* 1. every word matches the generated expectation */
    for (uint32_t i = 0; i < SYSINFO_EXP_WORDS; i++) check("word", SYSINFO(i), expected[i]);

    /* 2. the name words form a NUL-terminated string */
    char name[17];
    for (uint32_t i = 0; i < 16U; i++) name[i] = (char)(SYSINFO(2U + i / 4U) >> (8U * (i % 4U)));
    name[16] = '\0';
    uart_puts(UART0, "[SYSINFO]   magic   : 0x");
    put_hex(SYSINFO(0));
    uart_puts(UART0, "\n[SYSINFO]   version : 0x");
    put_hex(SYSINFO(1));
    uart_puts(UART0, "\n[SYSINFO]   name    : ");
    uart_puts(UART0, name);
    uart_puts(UART0, "\n[SYSINFO]   sha256  : ");
    for (uint32_t i = 6; i < 14U; i++) put_hex(SYSINFO(i));
    uart_puts(UART0, "\n");
    const char *want = SYSINFO_EXP_NAME;
    for (uint32_t i = 0; want[i] != '\0' || name[i] != '\0'; i++) {
        if (want[i] != name[i]) { check("name character", (uint32_t)name[i], (uint32_t)want[i]); break; }
    }

    /* 3. no aliases inside the slot */
    check("word 14", SYSINFO(14), 0U);
    check("word 63 (0x4000_07FC)", SYSINFO(63), 0U);

    /* 4. read only */
    SYSINFO(0) = 0U;
    SYSINFO(6) = 0U;
    check("magic after write", SYSINFO(0), expected[0]);
    check("sha256[0] after write", SYSINFO(6), expected[6]);

    if (ok) {
        uart_puts(UART0, "[SYSINFO] PASS\n");
        uart_puts(UART0, "Hello World from BLogic MCU!\n");   /* golden */
    } else {
        uart_puts(UART0, "[SYSINFO] FAIL\n");
    }
    while (1) { __asm__ volatile("nop"); }
    return 0;
}
