/*
 * SPDX-FileCopyrightText: 2026 BLogic Mikroelektronik - Berk Muammer Kuzu and Berkin Demircan
 * SPDX-License-Identifier: GPL-3.0-only
 * Licensed under the GNU General Public License version 3 only.
 * See the LICENSE file in the repository root for the full license text.
 */

/* ============================================
   Ostim BLogic Mikroelektronik
   addr_guard_test.c  -  XBAR_DECERR address guard test (make soc-addr-guard)
   ============================================
   Only meaningful on a model built with +define+XBAR_DECERR. In the
   delivered configuration unmapped addresses alias a memory (see
   docs/XBAR_DECERR.md) and this test fails.

   Phase 1: data SRAM aliases (0x0002_2000 and up, 0x1002_xxxx) - writes must
            not corrupt the target variable, reads must return 0xDEADBEEF
   Phase 2: peripheral alias 0x4000_1000 (used to reach UART_0.CPB) - the
            write must not break the UART, the read must return 0xDEADBEEF
   Phase 3: the instruction SRAM is not readable from the data port
   Phase 4: AI SRAM boundary: the last word (0x0003_77FC) is read and written,
            the next one (0x0003_7800) is outside the map
   Phase 5: instruction fetch from an unmapped address (0x0005_0000) returns
            0x0000_0000, an illegal instruction, so the core traps. crt0
            restarts the program on a trap; .data is not reloaded, so g_phase
            survives and the second entry checks mcause=2 and mepc=0x0005_0000.
   ============================================ */
#include "../drivers/blogic_mcu.h"

#define BAD_RDATA   0xDEADBEEFU
#define FETCH_ADDR  0x00050000U

/* initialised, so placed in .data: survives the restart after the trap */
static volatile uint32_t g_phase  = 0xA5A5A5A5U;
static volatile uint32_t g_ok     = 0xA5A5A5A5U;
static volatile uint32_t g_target = 0x11111111U;

#define REG32(a) (*(volatile uint32_t *)(uint32_t)(a))

static void put_hex(uint32_t v) {
    static const char h[] = "0123456789ABCDEF";
    uart_puts(UART0, "0x");
    for (int i = 28; i >= 0; i -= 4) uart_putc(UART0, h[(v >> i) & 0xFU]);
}

static void check(const char *what, uint32_t got, uint32_t want) {
    uart_puts(UART0, "[GUARD]   ");
    uart_puts(UART0, what);
    uart_puts(UART0, ": ");
    put_hex(got);
    if (got == want) {
        uart_puts(UART0, " - ok\n");
    } else {
        uart_puts(UART0, " - FAIL, expected ");
        put_hex(want);
        uart_puts(UART0, "\n");
        g_ok = 0U;
    }
}

static uint32_t read_mcause(void) {
    uint32_t v;
    __asm__ volatile(".option push\n.option arch, +zicsr\ncsrr %0, mcause\n.option pop" : "=r"(v));
    return v;
}

static uint32_t read_mepc(void) {
    uint32_t v;
    __asm__ volatile(".option push\n.option arch, +zicsr\ncsrr %0, mepc\n.option pop" : "=r"(v));
    return v;
}

int main(void) {
    UART0->CPB = 434;

    if (g_phase == 1U) {
        /* ---- Phase 5, second entry: after the trap ---- */
        uart_puts(UART0, "[GUARD] phase 5: restarted after the trap\n");
        check("mcause (2 = illegal instruction)", read_mcause(), 2U);
        check("mepc (fetch address)", read_mepc(), FETCH_ADDR);
        g_phase = 2U;
        if (g_ok != 0U) {
            uart_puts(UART0, "[GUARD] PASS\n");
            uart_puts(UART0, "Hello World from BLogic MCU!\n");   /* golden */
        } else {
            uart_puts(UART0, "[GUARD] FAIL\n");
        }
        while (1) { __asm__ volatile("nop"); }
    }
    if (g_phase != 0xA5A5A5A5U) {           /* unexpected second trap */
        uart_puts(UART0, "[GUARD] FAIL: unexpected restart\n");
        while (1) { __asm__ volatile("nop"); }
    }

    g_ok = 1U;
    uart_puts(UART0, "\n[GUARD] BLogic MCU - address guard (XBAR_DECERR) test\n");

    /* ---- Phase 1: data SRAM aliases ---- */
    uint32_t t = (uint32_t)&g_target;
    uart_puts(UART0, "[GUARD] phase 1: data SRAM aliases, target at ");
    put_hex((uint32_t)t);
    uart_puts(UART0, "\n");
    REG32(t + 0x2000U)      = 0xBAD0BAD0U;  /* beyond the 8 KB of the SRAM */
    REG32(t | 0x10000000U)  = 0xBAD1BAD1U;  /* top nibble 1 */
    check("target after alias writes", g_target, 0x11111111U);
    check("read target + 0x2000", REG32(t + 0x2000U), BAD_RDATA);
    check("read target | 0x1000_0000", REG32(t | 0x10000000U), BAD_RDATA);

    /* ---- Phase 2: peripheral alias ---- */
    uart_puts(UART0, "[GUARD] phase 2: peripheral alias 0x4000_1000\n");
    REG32(0x40001000U) = 0U;                /* used to clear UART_0.CPB */
    check("UART_0.CPB after alias write", UART0->CPB, 434U);
    check("read 0x4000_1000", REG32(0x40001000U), BAD_RDATA);

    /* ---- Phase 3: instruction SRAM through the data port ---- */
    uart_puts(UART0, "[GUARD] phase 3: instruction SRAM through the data port\n");
    check("read 0x0001_0000", REG32(0x00010000U), BAD_RDATA);

    /* ---- Phase 4: AI SRAM boundary ---- */
    uart_puts(UART0, "[GUARD] phase 4: AI SRAM boundary\n");
    REG32(0x000377FCU) = 0x5A5A1234U;
    check("last AI SRAM word 0x0003_77FC", REG32(0x000377FCU), 0x5A5A1234U);
    check("read 0x0003_7800 (outside)", REG32(0x00037800U), BAD_RDATA);

    /* ---- Phase 5: instruction fetch from an unmapped address ---- */
    uart_puts(UART0, "[GUARD] phase 5: jump to ");
    put_hex(FETCH_ADDR);
    uart_puts(UART0, " (unmapped)\n");
    g_phase = 1U;
    void (*f)(void) = (void (*)(void))(uint32_t)FETCH_ADDR;
    f();

    uart_puts(UART0, "[GUARD] FAIL: execution returned from the unmapped address\n");
    while (1) { __asm__ volatile("nop"); }
    return 0;
}
