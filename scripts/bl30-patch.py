#!/usr/bin/env python3
# BL30 button-wake patcher (HOST-SIDE ONLY — output must NEVER be written to a board
# without explicit user approval: NEW SCOPE boot-chain surgery, prepared not sanctioned).
#
# Problem (docs/bl30-re-findings.md §10): the fleet BL30 never enables AO NVIC IRQ9
# (= CBUS gpio_intc channel 1 = GPIOAO_7 button) on any suspend path — the wake
# descriptor at 0x1000d600 is always all-zero, so the in-image arm() never runs for
# REMOTE. But the IRQ9 handler EXISTS: vector table -> 0x100037f0 -> records
# (irq=9, method=2 REMOTE) into the wake-slot block 0x1000d380+4*method -> the
# suspend loop classifies it -> resume rewrites exit_reg nibble = 2. The ONLY
# missing link is NVIC_EnableIRQ(9) at suspend entry.
#
# Patch: redirect the suspend fn's registration call through a code cave that runs
# the original registration fn, then enables NVIC IRQ9. --mode full additionally
# re-arms gpio_intc ch1 (EDGE_POL/PIN_SEL/FILTER) with the mainline-proven values,
# for the case the press round proves CBUS loses power across suspend.
#
# Anchors default to the FLEET blob gxl_v1.1.3103-923400455-dirty (bl30.enc from
# the factory backup_boot0.bin, decrypted: gxlimg -t bl3x -e boot0 dir; then
# gxlimg -t bl30 -d dir/bl30.enc out.bin). NOT the LibreELEC p212 blob
# (gxl_v1.1.3221) the original §5-§10 RE was done against — see docs §12.
#
# Usage: bl30-patch.py <in bl30.bin> <out bl30.bin> [--mode nvic9|full]
#        bl30-patch.py --verify <in.bin> <patched.bin> [--mode nvic9|full]
import sys, struct

BASE = 0x10000000

# ---- fleet gxl_v1.1.3103 anchors (re-derived 2026-12-13, docs §12) ----
SUSPEND_FN   = 0x10003d9c
REG_CALLSITE = 0x10003de2   # bl REG_FN with r0 = descriptor 0x1000d600
REG_FN       = 0x10003cf4   # registration: copies descriptor, per-entry arm loop
NVIC_EN      = 0x100006c0   # NVIC_EnableIRQ (AO M3 ISER base literal 0x380038a0)
IRQ9         = 9
CAVE         = 0x10005d60   # start of 5624-byte zero pad (after build-id string)
# full-mode direct re-arm values (mainline-proven live baselines, docs §11):
EDGE_POL     = 0xc1109880   # ch1: BIT(1)|BIT(17) = edge + falling
EDGE_POL_VAL = 0x00020002
PIN_SEL0     = 0xc1109884   # 8 bits/ch: ch1 byte = input 7
PIN_SEL0_FULL = 0x0000073a  # full live baseline (ch1=7 + ch0 boot leftover 0x3a, §11)
PIN_SEL0_VAL = 0x00000700
PIN_FILTER   = 0xc110988c   # 4 bits/ch: ch1 = 7 (max HW debounce)
PIN_FILTER_VAL = 0x00000070


def o(x):
    return x - BASE


def bl_encode(pc, target):
    """Thumb BL.W. Verified against live bytes at REG_CALLSITE."""
    off = target - (pc + 4)
    assert -(1 << 22) <= off < (1 << 22), "BL offset out of range"
    s = 1 if off < 0 else 0
    imm10 = (off >> 12) & 0x3FF
    imm11 = (off >> 1) & 0x7FF
    i1 = (off >> 23) & 1
    i2 = (off >> 22) & 1
    j1 = 1 - (i1 ^ s)
    j2 = 1 - (i2 ^ s)
    hw1 = 0xF000 | (s << 10) | imm10
    # T3: hw2 = 11 J1 1 J2 imm11  (J1=bit13, fixed bit12=1, J2=bit11)
    hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", hw1, hw2)


def bl_decode(pc, raw):
    hw1, hw2 = struct.unpack("<HH", raw)
    assert hw1 & 0xF800 == 0xF000 and hw2 & 0xD000 == 0xD000, "not a BL.W"
    s = (hw1 >> 10) & 1
    imm10 = hw1 & 0x3FF
    j1 = (hw2 >> 13) & 1
    j2 = (hw2 >> 11) & 1
    imm11 = hw2 & 0x7FF
    i1 = 1 - (j1 ^ s)
    i2 = 1 - (j2 ^ s)
    off = (imm11 << 1) | (imm10 << 12) | (i2 << 22) | (i1 << 23)
    if s:
        off -= 1 << 24
    return pc + 4 + off


# 16-bit Thumb helpers — ALL encodings empirically verified against capstone
# (PUSH/POP: bit0..7 = r0..r7, bit8 = lr/pc)
PUSH_LR = 0x100
def push(lst): return struct.pack("<H", 0xB400 | lst | PUSH_LR)
def pop(lst):  return struct.pack("<H", 0xBC00 | lst | PUSH_LR)
def movs(rd, imm): return struct.pack("<H", 0x2000 | (rd << 8) | imm)
def ldr_lit(rd, n): return struct.pack("<H", 0x4800 | (rd << 8) | n)  # [pc, #4n]
def ldr_sp(rt): return struct.pack("<H", 0x9800 | rt)                  # verified 0x9800
def ldr_rr(rt, rn): return struct.pack("<H", 0x6800 | (rn << 3) | rt)  # verified ldr r5,[r4]=0x6825
def str_rr(rt, rn): return struct.pack("<H", 0x6000 | (rn << 3) | rt)  # verified str r1,[r4]=0x6021


def build_cave(mode):
    """Return code bytes (literal pool included for full mode)."""
    if mode == "nvic9":
        code  = push(0x01)                       # {r0, lr}
        code += bl_encode(CAVE + len(code), REG_FN)
        code += movs(0, IRQ9)
        code += bl_encode(CAVE + len(code), NVIC_EN)
        code += pop(0x01)                        # {r0, pc}
        return code
    elif mode == "full":
        # direct final-value writes (no RMW: other channels unused, live baselines known):
        # 3x (ldr r4,=reg; ldr r1,=val; str r1,[r4])
        seq = [(EDGE_POL, EDGE_POL_VAL), (PIN_SEL0, PIN_SEL0_FULL), (PIN_FILTER, PIN_FILTER_VAL)]
        head = push(0x31)                        # {r0, r4, r5, lr}
        body = b""
        for _ in seq:
            body += ldr_lit(4, 0) + ldr_lit(1, 0) + str_rr(1, 4)
        body += ldr_sp(0)                        # r0 = descriptor (pushed)
        tail = (bl_encode(CAVE + len(head + body), REG_FN)
                + movs(0, IRQ9)
                + bl_encode(CAVE + len(head + body) + 4 + 2, NVIC_EN)
                + pop(0x31))                     # {r0, r4, r5, pc}
        code = head + body + tail
        # literal pool (word-aligned; code length is even — pad if needed)
        while (CAVE + len(code)) & 3:
            code += b"\x00\x00"
        pool_start = CAVE + len(code)
        pool_vals = [v for pair in seq for v in pair]
        # fix ldr literals: per block: +0 (r4), +2 (r1) — offsets in BYTES
        sites = []
        for i in range(len(seq)):
            base_off = len(head) + i * 6         # 6 bytes (3 halfwords) per block
            sites.append((base_off + 0, 4))      # (byte offset, rd)
            sites.append((base_off + 2, 1))
        code = bytearray(code)
        for idx, (off_b, rd) in enumerate(sites):
            addr = CAVE + off_b
            target = pool_start + idx * 4
            n = (target - ((addr + 4) & ~3)) // 4  # LDR-lit uses Align4(pc+4)
            assert 0 <= n <= 0xFF
            struct.pack_into("<H", code, off_b, 0x4800 | (rd << 8) | n)
        code += b"".join(struct.pack("<I", v) for v in pool_vals)
        return bytes(code)
    raise SystemExit("unknown mode: " + mode)


def patch(data, mode):
    data = bytearray(data)
    raw = bytes(data[o(REG_CALLSITE): o(REG_CALLSITE) + 4])
    tgt = bl_decode(REG_CALLSITE, raw)
    if tgt != REG_FN:
        raise SystemExit(f"FATAL: callsite 0x{REG_CALLSITE:x} decodes to 0x{tgt:x}, not REG_FN "
                         f"0x{REG_FN:x} — wrong blob generation? re-anchor (docs §12)")
    if struct.unpack("<H", bytes(data[o(NVIC_EN):o(NVIC_EN) + 2]))[0] != 0x2800:
        raise SystemExit(f"FATAL: 0x{NVIC_EN:x} prologue != cmp r0,#0 — anchor drift")
    code = build_cave(mode)
    run = bytes(data[o(CAVE): o(CAVE) + len(code)])
    if run.strip(b"\x00"):
        raise SystemExit(f"FATAL: cave @0x{CAVE:x} not free for {len(code)} bytes")
    data[o(CAVE): o(CAVE) + len(code)] = code
    data[o(REG_CALLSITE): o(REG_CALLSITE) + 4] = bl_encode(REG_CALLSITE, CAVE)
    return bytes(data), len(code)


def main():
    args = sys.argv[1:]
    verify = "--verify" in args
    mode = "nvic9"
    if "--mode" in args:
        i = args.index("--mode")
        mode = args[i + 1]
        del args[i:i + 2]
    args = [a for a in args if a != "--verify"]
    if len(args) != 2:
        print(__doc__)
        sys.exit(2)
    fin, fout = args
    data = open(fin, "rb").read()
    if verify:
        raw = data[o(REG_CALLSITE):o(REG_CALLSITE) + 4]
        tgt = bl_decode(REG_CALLSITE, raw)
        code = build_cave(mode)
        ok = data[o(CAVE):o(CAVE) + len(code)] == code
        print(f"callsite -> {hex(tgt)} (expect cave {hex(CAVE)}); cave bytes match: {ok}")
        sys.exit(0 if (tgt == CAVE and ok) else 1)
    out, n = patch(data, mode)
    assert len(out) == len(data), "size must not change"
    open(fout, "wb").write(out)
    print(f"patched {fin} -> {fout}: mode={mode}, cave {n}B @0x{CAVE:x}, "
          f"callsite 0x{REG_CALLSITE:x} -> bl 0x{CAVE:x}")


if __name__ == "__main__":
    main()
