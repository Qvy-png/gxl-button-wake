#!/usr/bin/env python3
"""Fleet BL30: hunt every access path to the VRTC alarm reg (0xc81000a8 / secure alias
0xda1000a8) and to TIMERB (0xc1109940/48), literal + computed + [reg,#0xa8].
One-shot discriminator for the §15 AUTO-plumbing lead on the FLEET blob (3103)."""
import sys
from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB

BASE = 0x10000000
path = sys.argv[1]
data = open(path, "rb").read()

def all_insns():
    md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)
    md.detail = True
    out = []
    off = 0
    n = len(data)
    while off < n:
        got = False
        for ins in md.disasm(data[off: min(off + 0x400, n)], BASE + off):
            out.append(ins)
            off = ins.address - BASE + ins.size
            got = True
        if not got:
            off += 2
    return out

insns = all_insns()
print(f"# decoded {len(insns)} insns from {path} ({len(data)} B)")

lit = {}
for ins in insns:
    if ins.mnemonic == "ldr" and "[pc," in ins.op_str:
        try:
            off = int(ins.op_str.split("#")[1].rstrip("]"), 16)
        except Exception:
            continue
        la = ((ins.address + 4) & ~3) + off
        if la + 4 <= len(data) + BASE:
            val = int.from_bytes(data[la - BASE: la - BASE + 4], "little")
            lit[ins.address] = (val, la)

TARGETS = {0xc81000a8: "VRTC alarm (AO)", 0xda1000a8: "VRTC alarm (secure alias)",
           0xc8100000: "AO base", 0xda100000: "AO base secure",
           0xc1109940: "TIMER_MUX", 0xc1109948: "TIMERB_LOAD", 0xc1109944: "TIMERB_CNT",
           0xc110994c: "TIMERB_EOI", 0xc1100000: "CBUS base", 0xc883c000: "EE sysctrl",
           0xc1109880: "gpio_intc"}
print("\n## literal values of interest")
for ins in insns:
    if ins.address in lit:
        val, la = lit[ins.address]
        if val in TARGETS or (0xc81000a0 <= val <= 0xc81000b0) or (0xda1000a0 <= val <= 0xda1000b0):
            print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str:30s} ; -> 0x{val:08x} {TARGETS.get(val,'')}")

print("\n## any ldr/str with immediate offset 0xa8 (computed-AO-base candidates)")
for ins in insns:
    o = ins.op_str.replace(" ", "")
    if ins.mnemonic.startswith(("ldr", "str")) and "#0xa8]" in o:
        print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str}")

print("\n## any ldr/str with immediate offset 0x90..0xb0 (VRTC block window)")
for ins in insns:
    o = ins.op_str.replace(" ", "")
    if ins.mnemonic.startswith(("ldr", "str")):
        for k in range(0x90, 0xb4, 4):
            if f"#{hex(k)[2:]}]" in o:
                print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str}")
                break

print("\n## vector table IRQ0..11 (word @0x40+4n)")
for irq in range(12):
    w = int.from_bytes(data[0x40 + 4*irq: 0x44 + 4*irq], "little")
    print(f"IRQ{irq}: handler 0x{w:08x}")
