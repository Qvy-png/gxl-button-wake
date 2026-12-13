#!/usr/bin/env python3
# Decode the vendor BL31 SIP SMC dispatch: SMC id -> ops offset -> handler VA.
# Usage: bl31-smcmap.py <bl31.bin> [ops_table_va]
# Ops table found 2026-12-13: sip_svc_plat_init (0x10100bd8) stores 0x10113d08
# into the global read by every dispatch leaf ([0x101be698]).
import struct, re, sys
from capstone import Cs, CS_ARCH_AARCH64

path = sys.argv[1]
OPS = int(sys.argv[2], 16) if len(sys.argv) > 2 else 0x10113d08
B = open(path, 'rb').read()
VA0 = int.from_bytes(B[8:16], 'little'); HDR = 512
def foff(va): return va - VA0 + HDR
ops = [struct.unpack_from('<Q', B, foff(OPS + i*8))[0] for i in range(64)
       if foff(OPS + i*8) + 8 <= len(B)]
md = Cs(CS_ARCH_AARCH64, 0)
p = B[HDR:]

# locate dispatch fn: the code that loads [0x101be698] most often
best = {}
lo, hi = 0x101013c8 - VA0, 0x10101d3c - VA0
insns = list(md.disasm(p[lo:hi], 0x101013c8))
consts = {}
for i, ins in enumerate(insns):
    if ins.mnemonic == 'mov':
        m = re.match(r'w0, #0x([0-9a-f]+)$', ins.op_str)
        if m: consts[i] = int(m.group(1), 16)
    if ins.mnemonic == 'movk' and ins.op_str.startswith('w0,'):
        m = re.match(r'w0, #0x([0-9a-f]+), lsl #16$', ins.op_str)
        if m and (i-1) in consts:
            consts[i] = ((consts.pop(i-1) & 0xffff) | (int(m.group(1), 16) << 16))
mapping = {}
for i, ins in enumerate(insns):
    if ins.mnemonic == 'cmp' and ins.op_str == 'w19, w0':
        v = None
        for j in (i-1, i-2, i-3):
            if j in consts: v = consts[j]; break
        if v is None or (v & 0xFFFF0000) != 0x82000000: continue
        for k in range(i+1, i+5):
            if k < len(insns) and insns[k].mnemonic == 'b.eq':
                m = re.search(r'0x([0-9a-f]+)', insns[k].op_str)
                if m: mapping[v & 0xff] = int(m.group(1), 16)
                break

def handler_off(tgt):
    for ins in md.disasm(p[tgt-VA0:tgt-VA0+0x80], tgt):
        if ins.mnemonic == 'ldr':
            m = re.match(r'(x\d+), \[(x\d+), #0x([0-9a-f]+)\]$', ins.op_str)
            if m:
                off = int(m.group(3), 16)
                if off != 0x698: return off
        if ins.mnemonic == 'blr': break
    return None

for fid in sorted(mapping):
    off = handler_off(mapping[fid])
    h = ops[off//8] if (off is not None and off//8 < len(ops)) else None
    print(f"0x820000{fid:02x}  branch {mapping[fid]:#x}  ops+{('?' if off is None else hex(off))}  -> {h and hex(h)}")
