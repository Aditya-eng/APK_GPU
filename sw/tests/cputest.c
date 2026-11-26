/* Differential CPU test: built for the RTL core (RV32IM) and for the host.
 * Both print the same FNV-style checksum if the core implements RV32IM
 * correctly. M-extension instructions are issued with inline asm on RISC-V
 * and modelled per the ISA spec (incl. /0 and overflow) on the host. */
#include <stdint.h>

/* RV32I-only cores (HAS_M = 0): skip the M instructions; the host build gets -DSKIP_M. */
#if defined(__riscv) && !defined(__riscv_mul)
#define SKIP_M
#endif

#ifdef __riscv
#include "tessera.h"
#define OUT_HEX(v) uart_puthex(v)
#define OUT_STR(s) uart_puts(s)
#else
#include <stdio.h>
#define OUT_HEX(v) printf("%08x", (unsigned)(v))
#define OUT_STR(s) fputs(s, stdout)
#endif

static uint32_t h = 2166136261u;
/* multiply-free mixing so RV32I builds (soft multiply) run as fast as RV32IM */
static void mix(uint32_t v) { h = (((h << 7) | (h >> 25)) ^ v) + 0x9E3779B9u; }
static uint32_t lcg = 12345u;
static uint32_t rnd(void) {
    lcg ^= lcg << 13; lcg ^= lcg >> 17; lcg ^= lcg << 5;  /* xorshift: no multiply */
    return lcg;
}

#ifdef SKIP_M
/* not used */
#elif defined(__riscv)
#define RV_OP(name, insn)                                                     \
    static uint32_t name(uint32_t a, uint32_t b) {                            \
        uint32_t r;                                                           \
        __asm__ volatile(insn " %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));      \
        return r;                                                             \
    }
RV_OP(rv_mul, "mul")
RV_OP(rv_mulh, "mulh")
RV_OP(rv_mulhsu, "mulhsu")
RV_OP(rv_mulhu, "mulhu")
RV_OP(rv_div, "div")
RV_OP(rv_divu, "divu")
RV_OP(rv_rem, "rem")
RV_OP(rv_remu, "remu")
#else
static uint32_t rv_mul(uint32_t a, uint32_t b) { return a * b; }
static uint32_t rv_mulh(uint32_t a, uint32_t b) {
    return (uint32_t)((int64_t)(int32_t)a * (int64_t)(int32_t)b >> 32);
}
static uint32_t rv_mulhsu(uint32_t a, uint32_t b) {
    return (uint32_t)((int64_t)(int32_t)a * (int64_t)(uint64_t)b >> 32);
}
static uint32_t rv_mulhu(uint32_t a, uint32_t b) { return (uint32_t)((uint64_t)a * b >> 32); }
static uint32_t rv_div(uint32_t a, uint32_t b) {
    if (b == 0) return 0xFFFFFFFFu;
    if (a == 0x80000000u && b == 0xFFFFFFFFu) return a;
    return (uint32_t)((int32_t)a / (int32_t)b);
}
static uint32_t rv_divu(uint32_t a, uint32_t b) { return b ? a / b : 0xFFFFFFFFu; }
static uint32_t rv_rem(uint32_t a, uint32_t b) {
    if (b == 0) return a;
    if (a == 0x80000000u && b == 0xFFFFFFFFu) return 0;
    return (uint32_t)((int32_t)a % (int32_t)b);
}
static uint32_t rv_remu(uint32_t a, uint32_t b) { return b ? a % b : a; }
#endif

static const uint32_t specials[] = {0, 1, 2, 3, 0xFFFFFFFFu, 0x80000000u, 0x7FFFFFFFu, 0xFFFF,
                                    0x10000, 0xFFFFFFFEu, 7, 0x80000001u};
#define NSPEC (sizeof specials / sizeof specials[0])

static uint32_t pick(uint32_t i) {
    return (i % 3u == 0) ? specials[rnd() % NSPEC] : rnd();
}

static void section(const char *name) {
    OUT_STR(name);
    OUT_HEX(h);
    OUT_STR(" ");
}

static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

typedef uint32_t (*binop)(uint32_t, uint32_t);
static uint32_t op_add(uint32_t a, uint32_t b) { return a + b; }
static uint32_t op_xor(uint32_t a, uint32_t b) { return a ^ b; }
static uint32_t op_shl(uint32_t a, uint32_t b) { return a << (b & 31); }
#ifdef SKIP_M
static uint32_t op_sub(uint32_t a, uint32_t b) { return a - b; }
static uint32_t op_or(uint32_t a, uint32_t b) { return a | b; }
static const binop ops[] = {op_add, op_xor, op_shl, op_sub, op_or};
#else
static const binop ops[] = {op_add, op_xor, op_shl, rv_mulhu, rv_divu};
#endif

static uint32_t classify(uint32_t v) {  /* dense switch -> jump table */
    switch (v & 7u) {
        case 0: return v + 11;
        case 1: return v ^ 0x1234;
        case 2: return v << 3;
        case 3: return v >> 5;
        case 4: return ~v;
        case 5: return v * 3;
        case 6: return v - 77;
        default: return v | 0x8000;
    }
}

int main(void) {
    /* RV32I ALU, register and immediate forms */
    for (uint32_t i = 0; i < 300; i++) {
        const uint32_t a = pick(i), b = pick(i + 1);
        const int32_t sa = (int32_t)a, sb = (int32_t)b;
        const unsigned sh = b & 31u;
        mix(a + b); mix(a - b); mix(a ^ b); mix(a | b); mix(a & b);
        mix(a << sh); mix(a >> sh); mix((uint32_t)(sa >> sh));
        mix(sa < sb); mix(a < b); mix(sa >= sb); mix(a >= b); mix(a == b);
        mix(a + 1234u); mix(a ^ 0x5A5u); mix(a | 0x7F0u); mix(a & 0xF0Fu);
        mix(sa < -7); mix(a < 100u); mix(a << 13); mix(a >> 7); mix((uint32_t)(sa >> 29));
        mix(a - 2048u); mix((uint32_t)sa * 5u);
    }
    section("alu=");
    /* RV32M including division corner cases */
#ifndef SKIP_M
    for (uint32_t i = 0; i < 300; i++) {
        const uint32_t a = pick(i), b = pick(i + 2);
        mix(rv_mul(a, b)); mix(rv_mulh(a, b)); mix(rv_mulhsu(a, b)); mix(rv_mulhu(a, b));
        mix(rv_div(a, b)); mix(rv_divu(a, b)); mix(rv_rem(a, b)); mix(rv_remu(a, b));
    }
#endif
    /* C multiply/divide: hardware M or libgcc soft routines on RV32I */
    for (uint32_t i = 0; i < 100; i++) {
        const uint32_t a = pick(i), b = pick(i + 5) | 1u;
        mix(a * b); mix(a / b); mix(a % b);
        mix((uint32_t)((int32_t)a / (int32_t)((b | 0x10u) & 0x7FFFFFFFu)));  /* never INT_MIN/-1 */ mix((uint32_t)((int64_t)(int32_t)a * (int32_t)b >> 17));
    }
    section("muldiv=");
    /* byte / halfword / word memory access, signed and unsigned */
    static uint8_t bytes[64];
    static uint16_t halves[32];
    static uint32_t words[16];
    for (uint32_t i = 0; i < 64; i++) bytes[i] = (uint8_t)rnd();
    for (uint32_t i = 0; i < 32; i++) halves[i] = (uint16_t)rnd();
    for (uint32_t i = 0; i < 16; i++) words[i] = rnd();
    for (uint32_t i = 0; i < 64; i++) { mix(bytes[i]); mix((uint32_t)(int32_t)(int8_t)bytes[i]); }
    for (uint32_t i = 0; i < 32; i++) { mix(halves[i]); mix((uint32_t)(int32_t)(int16_t)halves[i]); }
    for (uint32_t i = 0; i < 16; i++) {
        words[i] ^= ((uint32_t)bytes[i * 4] << 24) | halves[i];
        mix(words[i]);
    }
    section("mem=");
    /* calls, recursion, function pointers, jump tables */
    mix((uint32_t)fib(15));
    for (uint32_t i = 0; i < 40; i++) {
        const uint32_t x = pick(i);         /* sequence the RNG calls explicitly: */
        const uint32_t y = pick(i + 3) | 1u; /* argument evaluation order is unspecified */
        mix(ops[i % 5](x, y));
    }
    for (uint32_t i = 0; i < 64; i++) mix(classify(rnd()));
    OUT_STR("\n");
    OUT_STR("CHK ");
    OUT_HEX(h);
    OUT_STR("\n");
    return (int)h;
}
