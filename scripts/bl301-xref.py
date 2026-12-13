#!/usr/bin/env python3
"""bl301-xref.py — Thumb ldr-literal xref for bl301 (base-independent).
Finds every ldr-literal whose pool slot == given file offset, prints
function-context disasm around each referrer.
"""
import sys
from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB

path = sys.argv[1]
data = open(path, 'rb').read()
md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)
md.detail = True

# 1) linear disasm, keep instruction list
insns = []
pos = 0
while pos < len(data) - 1:
    got = list(md.disasm(data[pos:pos+4096], pos))
    if not got:
        pos += 2
        continue
    for i in got:
        insns.append(i)
    pos = got[-1].address + got[-1].size

# 2) find ldr-literal refs to target pool offsets
targets = [int(a, 16) for a in sys.argv[2:]]
refs = {t: [] for t in targets}
for i in insns:
    if i.mnemonic.startswith('ldr') and '[' in i.op_str:
        inner = i.op_str.split('[', 1)[1].split(']', 1)[0]
        parts = [p.strip() for p in inner.split(',')]
        if parts[0] == 'pc':
            imm = int(parts[1].lstrip('#'), 0) if len(parts) > 1 else 0
            pool = ((i.address + 4) & ~3) + imm
            for t in targets:
                if pool == t:
                    refs[t].append(i)

for t in targets:
    print(f"\n#### refs to literal @{t:#x} (value {int.from_bytes(data[t:t+4],'little'):#x}): {len(refs[t])}")
    for i in refs[t]:
        # print +-12 instructions context
        idx = insns.index(i)
        lo = max(0, idx - 14)
        hi = min(len(insns), idx + 10)
        print(f"--- around {i.address:#06x} ---")
        for j in insns[lo:hi]:
            mark = '>>' if j.address == i.address else '  '
            print(f"{mark} {j.address:#06x}: {j.bytes.hex():<8} {j.mnemonic} {j.op_str}")
