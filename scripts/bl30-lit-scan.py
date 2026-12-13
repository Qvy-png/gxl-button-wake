#!/usr/bin/env python3
# Exhaustive BL30 literal-reference scan: find EVERY pc-relative load (any syntax)
# resolving to a target literal VALUE, not just the patterns bl30-dis.py xref caught.
import sys, re, struct
from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB

path = sys.argv[1]
targets = [int(a, 16) for a in sys.argv[2:]]
BASE = 0x10000000
data = open(path, 'rb').read()

md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)
md.detail = True

# Build a map: literal word offset -> value
# Sweep whole image linearly in 2-byte steps is too noisy; instead:
# 1) find all offsets where each target value appears as a LE word
lit_addrs = {}
for t in targets:
    packed = struct.pack('<I', t)
    off = 0
    locs = []
    while True:
        i = data.find(packed, off)
        if i < 0: break
        if i % 4 == 0:
            locs.append(BASE + i)
        off = i + 1
    lit_addrs[t] = locs

# 2) robust linear disasm pass tracking pc-relative mem accesses resolving to those literals
tset = {t: set(lit_addrs[t]) for t in targets}
inv = {}
for t, locs in tset.items():
    for l in locs:
        inv[l] = t

results = []
i = 0
n = len(data)
while i < n - 2:
    chunk = data[i:i+10]
    got = False
    for ins in md.disasm(chunk, BASE + i):
        if ins.mnemonic.startswith('ldr') and '[' in ins.op_str and 'pc' in ins.op_str:
            m = re.search(r'\[pc, #(\w+)', ins.op_str)
            if m:
                imm = int(m.group(1), 16) if m.group(1).startswith('0x') else int(m.group(1))
                addr = ((ins.address + 4) & ~3) + imm
                if addr in inv:
                    results.append((ins.address, ins.mnemonic + ' ' + ins.op_str, hex(inv[addr])))
        got = True
        i = ins.address - BASE + ins.size
        break
    if not got:
        i += 2

for t in targets:
    print(f"=== literal {hex(t)} found at data offsets {[hex(x) for x in lit_addrs[t]]} ===")
for a, txt, t in results:
    print(f"0x{a:08x}: {txt}   -> {t}")
