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
# missing link is NVIC_ClearPendingIRQ(9) + NVIC_EnableIRQ(9) at suspend entry
# (the CLR first matches the arm fn 0x3c10 pattern and prevents a stale pending
# bit from firing the handler the instant IRQ9 is enabled).
# NVIC FUNCTION MAP (corrected 2026-12-13 §15 — the §12 label was WRONG):
#   0x10000648 = NVIC_EnableIRQ  (ISER, literal 0x38003840)  <- arm fn tail-calls this
#   0x10000684 = NVIC_DisableIRQ (ICER, literal 0x38003860)
#   0x100006c0 = NVIC_ClearPendingIRQ (ICPR, literal 0x380038a0) <- arm fn bl's this
#
# Patch: redirect the suspend fn's registration call through a code cave that runs
# the original registration fn, then enables NVIC IRQ9. --mode full additionally
# re-arms gpio_intc ch1 (EDGE_POL/PIN_SEL/FILTER) with the mainline-proven values,
# for the case the press round proves CBUS loses power across suspend.
#
# MODES:
#   nvic9 / full  — entry-cave only. Per §13/§14: INSUFFICIENT alone — spin2 is a
#                   busy loop and the IRQ epilogue's unwind gate (working+4==0) is
#                   only cleared AFTER spin2, so an IRQ9 during spin2 stores its
#                   slot and returns; the spin never breaks. Kept as tooling proof.
#   seqemu        — full entry cave + IRQ9 vector redirect to a handler cave that
#                   emulates the AO wake sequencer: if d600==-1 (spin2-armed stamp,
#                   literal-resolved §17) write
#                   d604=2 (REMOTE) + d600=1, which breaks spin2 and lets the
#                   firmware's OWN resume path restore DDR/clocks/RAM-PD/cluster
#                   (docs §14). The corrected IF-DARK form.
#
# Anchors default to the FLEET blob gxl_v1.1.3103-923400455-dirty (bl30.enc from
# the factory backup_boot0.bin, decrypted: gxlimg -t bl3x -e boot0 dir; then
# gxlimg -t bl30 -d dir/bl30.enc out.bin). NOT the LibreELEC p212 blob
# (gxl_v1.1.3221) the original §5-§10 RE was done against — see docs §12.
#
# Usage: bl30-patch.py <in bl30.bin> <out bl30.bin> [--mode nvic9|full|seqemu]
#        bl30-patch.py --verify <in.bin> <patched.bin> [--mode nvic9|full|seqemu]
import sys, struct

BASE = 0x10000000

# ---- fleet gxl_v1.1.3103 anchors (re-derived 2026-12-13, docs §12) ----
SUSPEND_FN   = 0x10003d9c
REG_CALLSITE = 0x10003de2   # bl REG_FN with r0 = descriptor 0x1000d600
REG_FN       = 0x10003cf4   # registration: copies descriptor, per-entry arm loop
NVIC_EN      = 0x10000648   # NVIC_EnableIRQ (AO M3 ISER literal 0x38003840) — §15 fix
NVIC_CLR     = 0x100006c0   # NVIC_ClearPendingIRQ (ICPR literal 0x380038a0)
IRQ9         = 9
CAVE         = 0x10005d60   # start of 5624-byte zero pad (after build-id string)
# seqemu anchors (docs §14): vector table at 0x10000000, IRQ n @ 0x40+4n (absolute
# thumb ptrs; proven: IRQ42 slot 0xe8 -> WIFI stub). IRQ9 currently -> stub 0x37f0.
IRQ9_VECTOR_OFF = 0x40 + 4 * 9          # file offset 0x64
IRQ9_STUB_EXPECT = 0x100037f1           # original vector value (sanity gate)
D600 = 0x1000d600                       # wake-handshake flag: 0=spin2 armed, 1=wake ack
D604 = 0x1000d604                       # wake method field (exit_reg nibble source)
METHOD_REMOTE = 2                       # pm.h REMOTE = gpio_intc ch1 = GPIOAO_7 button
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
def cmp_r0(imm):    return struct.pack("<H", 0x2800 | imm)             # cmp r0,#imm8 (NVIC_EN prologue 0x2800)
def adds_r0_1():    return struct.pack("<H", 0x3001)                   # adds r0,#1: Z set iff r0==-1
def bne(off_bytes):  # T1 BNE: cond=0001 -> 0xD100 base; signed imm8, byte offset rel. pc+4
    assert off_bytes % 2 == 0 and -256 <= off_bytes <= 254
    return struct.pack("<H", 0xD100 | ((off_bytes // 2) & 0xFF))


def build_cave2(cave2):
    """seqemu IRQ9 handler: guard d600==-1 (spin2 armed) then write d604=REMOTE,
    d600=1 -> breaks spin2; firmware's own resume path does the restore.
    GUARD VALUE CORRECTED 2026-12-13 (docs §17, Unicorn-emulator-caught): the
    suspend fn stamps d600 = 0xffffffff (0x10003e1e str r3,[r5] after mov.w r3,#-1)
    before entering spin2 (spin2 = ldr/cmp #1/bne @0x10003e24), NOT 0 — the
    original d600==0 guard could never pass in the spin2 window (emulated: press
    during spin2 was a silent no-op). adds r0,#1 sets Z iff r0==-1.
    The guard still closes the early-press race: a press before the -1 stamp
    (d600==0 window: REG call + deep block) no-ops; the press is lost but no
    stale ack clobbers the handshake (residual race documented, deep block ~ms)."""
    head = push(0) + ldr_lit(2, 0) + ldr_rr(0, 2) + adds_r0_1()
    body = (movs(0, METHOD_REMOTE) + ldr_lit(1, 0) + str_rr(0, 1)
            + movs(0, 1) + str_rr(0, 2))
    tail = pop(0)  # pop {pc}: EXC_RETURN popped into PC = exception return
    code = head + bne(0) + body + tail  # bne placeholder, patched below
    bne_off = len(head)
    pop_off = len(code) - 2
    code = bytearray(head + bne(pop_off - (bne_off + 4)) + body + tail)
    while (cave2 + len(code)) & 3:
        code += b"\x00\x00"
    pool_start = cave2 + len(code)
    code += struct.pack("<II", D604, D600)
    # fix the two ldr-literal sites (Align4(pc+4) rule, same as full mode)
    for off_b, rd, target in ((2, 2, pool_start + 4),        # r2 = &D600
                              (len(head) + 4, 1, pool_start)):  # r1 = &D604
        n = (target - ((cave2 + off_b + 4) & ~3)) // 4
        assert 0 <= n <= 0xFF
        struct.pack_into("<H", code, off_b, 0x4800 | (rd << 8) | n)
    return bytes(code)


def seqemu_layout():
    cave_code = build_cave("full")
    while (CAVE + len(cave_code)) & 3:
        cave_code += b"\x00\x00"
    cave2 = CAVE + len(cave_code)
    return cave_code, cave2, build_cave2(cave2)


def build_cave(mode):
    """Return code bytes (literal pool included for full mode)."""
    if mode == "nvic9":
        code  = push(0x01)                       # {r0, lr}
        code += bl_encode(CAVE + len(code), REG_FN)
        code += movs(0, IRQ9)
        code += bl_encode(CAVE + len(code), NVIC_CLR)
        code += movs(0, IRQ9)
        code += bl_encode(CAVE + len(code), NVIC_EN)
        code += pop(0x01)                        # {r0, pc}
        return code
    elif mode == "full":
        # ORDER CORRECTED 2026-12-13 (docs §17, Unicorn-emulator-caught): REG_FN
        # itself writes PIN_SEL0=0 during suspend entry (observed in the emulated
        # write trace), so the gpio_intc re-arm writes MUST come AFTER the
        # registration call — the original before-REG order was silently clobbered.
        # direct final-value writes (no RMW: other channels unused, live baselines known):
        # 3x (ldr r4,=reg; ldr r1,=val; str r1,[r4])
        seq = [(EDGE_POL, EDGE_POL_VAL), (PIN_SEL0, PIN_SEL0_FULL), (PIN_FILTER, PIN_FILTER_VAL)]
        head = push(0x31)                        # {r0, r4, r5, lr}
        pre = ldr_sp(0)                          # r0 = descriptor (pushed)
        mid = bl_encode(CAVE + len(head + pre), REG_FN)
        body = b""
        for _ in seq:
            body += ldr_lit(4, 0) + ldr_lit(1, 0) + str_rr(1, 4)
        tail = movs(0, IRQ9)
        tail += bl_encode(CAVE + len(head + pre + mid + body) + len(tail), NVIC_CLR)
        tail += movs(0, IRQ9)
        tail += bl_encode(CAVE + len(head + pre + mid + body) + len(tail), NVIC_EN)
        tail += pop(0x31)                        # {r0, r4, r5, pc}
        code = head + pre + mid + body + tail
        # literal pool (word-aligned; code length is even — pad if needed)
        while (CAVE + len(code)) & 3:
            code += b"\x00\x00"
        pool_start = CAVE + len(code)
        pool_vals = [v for pair in seq for v in pair]
        # fix ldr literals: per block: +0 (r4), +2 (r1) — offsets in BYTES
        sites = []
        for i in range(len(seq)):
            base_off = len(head + pre + mid) + i * 6   # 6 bytes (3 halfwords) per block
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
    for fn_addr, fn_name in ((NVIC_EN, "NVIC_EN"), (NVIC_CLR, "NVIC_CLR")):
        if struct.unpack("<H", bytes(data[o(fn_addr):o(fn_addr) + 2]))[0] != 0x2800:
            raise SystemExit(f"FATAL: 0x{fn_addr:x} ({fn_name}) prologue != cmp r0,#0 — anchor drift")
    if mode == "seqemu":
        code, cave2, code2 = seqemu_layout()
        vec = struct.unpack_from("<I", data, IRQ9_VECTOR_OFF)[0]
        if vec != IRQ9_STUB_EXPECT:
            raise SystemExit(f"FATAL: IRQ9 vector 0x{vec:x} != expected stub "
                             f"0x{IRQ9_STUB_EXPECT:x} — wrong blob generation?")
        run = bytes(data[o(CAVE): o(CAVE) + len(code) + len(code2)])
        if run.strip(b"\x00"):
            raise SystemExit(f"FATAL: cave region @0x{CAVE:x} not free for "
                             f"{len(code) + len(code2)} bytes")
        data[o(CAVE): o(CAVE) + len(code)] = code
        data[o(cave2): o(cave2) + len(code2)] = code2
        struct.pack_into("<I", data, IRQ9_VECTOR_OFF, cave2 | 1)
        data[o(REG_CALLSITE): o(REG_CALLSITE) + 4] = bl_encode(REG_CALLSITE, CAVE)
        return bytes(data), len(code) + len(code2), cave2
    code = build_cave(mode)
    run = bytes(data[o(CAVE): o(CAVE) + len(code)])
    if run.strip(b"\x00"):
        raise SystemExit(f"FATAL: cave @0x{CAVE:x} not free for {len(code)} bytes")
    data[o(CAVE): o(CAVE) + len(code)] = code
    data[o(REG_CALLSITE): o(REG_CALLSITE) + 4] = bl_encode(REG_CALLSITE, CAVE)
    return bytes(data), len(code), None


def verify_bytes(data, mode):
    raw = data[o(REG_CALLSITE):o(REG_CALLSITE) + 4]
    tgt = bl_decode(REG_CALLSITE, raw)
    if mode == "seqemu":
        code, cave2, code2 = seqemu_layout()
        ok = (data[o(CAVE):o(CAVE) + len(code)] == code
              and data[o(cave2):o(cave2) + len(code2)] == code2
              and struct.unpack_from("<I", data, IRQ9_VECTOR_OFF)[0] == (cave2 | 1))
        print(f"callsite -> {hex(tgt)} (expect cave {hex(CAVE)}); cave {len(code)}B + "
              f"handler cave @0x{cave2:x} {len(code2)}B + vector redirect: match: {ok}")
        return tgt == CAVE and ok
    code = build_cave(mode)
    ok = data[o(CAVE):o(CAVE) + len(code)] == code
    print(f"callsite -> {hex(tgt)} (expect cave {hex(CAVE)}); cave bytes match: {ok}")
    return tgt == CAVE and ok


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
    data = open(fout if verify else fin, "rb").read()
    if verify:
        sys.exit(0 if verify_bytes(data, mode) else 1)
    out, n, cave2 = patch(data, mode)
    assert len(out) == len(data), "size must not change"
    open(fout, "wb").write(out)
    extra = f", IRQ9 vector -> 0x{cave2:x}" if cave2 else ""
    print(f"patched {fin} -> {fout}: mode={mode}, cave {n}B @0x{CAVE:x}, "
          f"callsite 0x{REG_CALLSITE:x} -> bl 0x{CAVE:x}{extra}")


if __name__ == "__main__":
    main()
