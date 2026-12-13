#!/usr/bin/env python3
# bl31-const-scan.py <blob> <lo-hex> <hi-hex>
# Track mov/movk/adrp-built 64-bit constants per register; report every
# ldr/str/add touching an address in [lo,hi). Catches the movk-class addressing
# that adrp-only scans miss (BL31 builds CBUS/AO/DRAM addresses this way).
import sys, re
from capstone import Cs, CS_ARCH_AARCH64

path, LO, HI = sys.argv[1], int(sys.argv[2], 16), int(sys.argv[3], 16)
d = open(path, "rb").read()
md = Cs(CS_ARCH_AARCH64, 0); md.detail = True
ins = []
off = 0
while off + 4 <= len(d):
    got = False
    for i in md.disasm(d[off:min(off + 0x400, len(d))], 0x10100000 + off):
        ins.append(i); off = i.address - 0x10100000 + i.size; got = True
    if not got: off += 4

regs = {}   # x-name -> built value
hits = 0
for i in ins:
    m = re.match(r"(x\d+|w\d+), #(0x[0-9a-f]+|\d+)$", i.op_str)
    if i.mnemonic == "mov" and m:
        r = "x" + m.group(1)[1:]
        v = int(m.group(2), 0)
        if m.group(1).startswith("w"): regs.pop(r, None)
        regs[r] = v
        continue
    m = re.match(r"(x\d+), #(0x[0-9a-f]+|\d+), lsl #(16|32|48)$", i.op_str)
    if i.mnemonic == "movk" and m:
        r, v, sh = m.group(1), int(m.group(2), 0), int(m.group(3))
        base = regs.get(r, 0)
        regs[r] = (base & ~(0xFFFF << sh)) | (v << sh)
        continue
    if i.mnemonic == "orr" :
        m = re.match(r"(x\d+), xzr, #(0x[0-9a-f]+)$", i.op_str)
        if m: regs[m.group(1)] = int(m.group(2), 0); continue
    if i.mnemonic == "adrp":
        p = i.op_str.split(", ")
        if len(p) == 2:
            try: regs[p[0]] = int(p[1], 0)
            except Exception: pass
        continue
    if i.mnemonic in ("add", "sub"):
        m = re.match(r"(x\d+), (x\d+), #(0x[0-9a-f]+|\d+)(?:, lsl #12)?$", i.op_str)
        if m and m.group(2) in regs:
            v = regs[m.group(2)] + int(m.group(3), 0) * (4096 if "lsl #12" in i.op_str else 1)
            regs[m.group(1)] = v
            if LO <= v < HI:
                print(f"0x{i.address:08x}: {i.mnemonic} {i.op_str} => 0x{v:08x}"); hits += 1
            continue
    m = re.search(r"\[(x\d+|sp)(?:, #(0x[0-9a-f]+|\d+))?(?:, [a-z]+ #\d+)?\]", i.op_str)
    if m and i.mnemonic in ("ldr", "str", "ldur", "stur", "ldrb", "strb", "ldrh", "strh", "ldrsh", "ldrsb"):
        imm = int(m.group(2), 0) if m.group(2) else 0
        v = regs.get(m.group(1))
        if v is not None and LO <= v + imm < HI:
            print(f"0x{i.address:08x}: {i.mnemonic} {i.op_str} => 0x{v+imm:08x}"); hits += 1
    # register+register form: [xN, xM] — flag if EITHER side holds an in-range constant
    m = re.search(r"\[(x\d+|sp), (x\d+)\]", i.op_str)
    if m and i.mnemonic in ("ldr", "str", "ldur", "stur", "ldrb", "strb", "ldrh", "strh"):
        for g in (m.group(1), m.group(2)):
            v = regs.get(g)
            if v is not None and LO <= v < HI:
                print(f"0x{i.address:08x}: {i.mnemonic} {i.op_str} => base {g}=0x{v:08x}"); hits += 1
print(f"# {hits} refs in [0x{LO:08x},0x{HI:08x})")
