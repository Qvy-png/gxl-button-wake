#!/usr/bin/env python3
"""bl301-scan.py — scan the fleet bl301 M3 blob for wake/handshake register refs.
Usage: bl301-scan.py <blob> [target_hex ...]
Two passes:
  1) literal-pool: every 4-aligned word equal to a target value
  2) constant tracking: linear Thumb sweep, track mov/movk/orr/mvn-built regs,
     flag any ldr/str/ldr.w/str.w whose base register holds a tracked value
     matching a target (exact) or falling in a target window.
Also prints pointer-cluster histogram to locate the blob's load region.
"""
import sys, struct
from collections import Counter
from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB

path = sys.argv[1]
data = open(path, 'rb').read()

# default targets: wake-slot array window + handshake + AO status regs
DEFAULT = {
    0x1000d380: "wake-slot base (d380..d3ff window)",
    0x1000d400: "BL30 cmd/mailbox block",
    0x1000d600: "d600 suspend handshake wait-flag",
    0x1000d604: "d604 wake-method",
    0xc810023c: "exit_reg AO_SEC_SD_CFG15",
    0xc81000a8: "VRTC alarm reg",
    0xc8100084: "AO_GPIO0 power-key reg (S21)",
    0xc810001c: "STATUS_REG3",
    0xc8100020: "STATUS_REG1",
    0xc1109880: "CBUS gpio_intc block",
    0x38003840: "AO NVIC ISER0",
    0x380038a0: "AO NVIC ICPR0",
}
targets = dict(DEFAULT)
if len(sys.argv) > 2:
    targets = {int(a, 16): f"custom {a}" for a in sys.argv[2:]}

WINDOWS = {0x1000d380: 0x80}  # wake-slot array span

print(f"== blob {path} size {len(data)} (0x{len(data):x})")

# ---- pass 0: pointer clusters (find plausible load region) ----
c = Counter()
for i in range(0, len(data) - 3, 4):
    w = struct.unpack_from('<I', data, i)[0]
    if 0x10000000 <= w < 0x10200000:
        c[w >> 16] += 1
print("pointer high-bits clusters (addr>>16: count):", dict(c.most_common(8)))

# ---- pass 1: literal pool ----
print("\n== literal-pool hits ==")
for t, name in targets.items():
    packed = struct.pack('<I', t)
    off, hits = 0, []
    while True:
        i = data.find(packed, off)
        if i < 0:
            break
        if i % 4 == 0:
            hits.append(hex(i))
        off = i + 1
    if hits:
        print(f"  {t:#010x} {name}: at file offsets {hits}")

# ---- pass 2: disasm + constant tracking ----
print("\n== disasm constant-tracking (mov/movk/orr/mvn) ==")
md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)
md.detail = True
regs = {}          # reg id -> value
found = []
def note(addr, text, why):
    found.append(f"  @{addr:#06x}  {text}   [{why}]")

# linear sweep in chunks (capstone stops on bad encoding)
pos = 0
while pos < len(data) - 1:
    chunk = data[pos:pos + 2048]
    code = md.disasm(chunk, pos)
    advanced = pos
    for ins in code:
        advanced = ins.address + ins.size
        mn, ops = ins.mnemonic, ins.op_str
        # reset tracking on bl (callee may clobber) — conservative: clear r0-r3 at calls
        if mn.startswith('bl'):
            for r in (4, 5, 6, 7, 8, 9, 10, 11, 12):  # r4-r12 survive AAPCS, r0-r3 clobber
                pass
            for r in (0, 1, 2, 3):
                regs.pop(r, None)
        if mn == 'mov' or mn == 'mov.w':
            parts = ops.split(', ')
            if len(parts) == 2 and parts[1].startswith('#'):
                try:
                    v = int(parts[1][1:], 0)
                    rn = parts[0]
                    if rn.startswith('r'):
                        rd = int(rn[1:])
                        if mn == 'mov':
                            regs[rd] = v & 0xffffffff
                        else:
                            regs[rd] = v
                except ValueError:
                    pass
        elif mn == 'movk':
            parts = ops.split(', ')
            if len(parts) >= 2 and parts[1].startswith('#'):
                try:
                    v = int(parts[1][1:].replace('0x', ''), 16) if parts[1].startswith('0x') else int(parts[1][1:], 0)
                    shift = 0
                    if len(parts) > 2 and 'lsl' in parts[2]:
                        shift = int(parts[2].split('#')[1])
                    rd = int(parts[0][1:])
                    base = regs.get(rd, 0)
                    mask = ~(0xffff << shift) & 0xffffffff
                    regs[rd] = (base & mask) | (v << shift)
                except (ValueError, IndexError):
                    pass
        elif mn == 'orr' or mn == 'orr.w':
            parts = ops.split(', ')
            if len(parts) == 3 and parts[2].startswith('#'):
                try:
                    rd = int(parts[0][1:])
                    regs[rd] = regs.get(rd, 0) | int(parts[2][1:], 0)
                except ValueError:
                    pass
        elif mn == 'mvn' or mn == 'mvn.w':
            parts = ops.split(', ')
            if len(parts) == 2 and parts[1].startswith('#'):
                try:
                    rd = int(parts[0][1:])
                    regs[rd] = ~int(parts[1][1:], 0) & 0xffffffff
                except ValueError:
                    pass
        elif mn in ('ldr', 'ldr.w', 'ldrh', 'ldrb', 'str', 'str.w', 'strh', 'strb'):
            # base register form [rN, #imm]
            if '[' in ops:
                inner = ops.split('[', 1)[1].split(']', 1)[0]
                pp = [x.strip() for x in inner.split(',')]
                if pp and pp[0].startswith('r'):
                    try:
                        rb = int(pp[0][1:])
                        imm = int(pp[1], 0) if len(pp) > 1 else 0
                    except (ValueError, IndexError):
                        continue
                    if rb in regs:
                        eff = regs[rb] + imm
                        for t, name in targets.items():
                            if eff == t:
                                note(ins.address, f"{mn} {ops}", f"{name} exact (eff {eff:#x})")
                            elif t in WINDOWS and WINDOWS[t] and t <= eff < t + WINDOWS[t]:
                                note(ins.address, f"{mn} {ops}", f"{name} window (eff {eff:#x})")
                        # AO/CBUS space membership
                        if 0xc8100000 <= eff < 0xc8101000 or 0xc1100000 <= eff < 0xc1200000:
                            note(ins.address, f"{mn} {ops}", f"peripheral-space eff {eff:#x}")
    if advanced == pos:
        pos += 2
    else:
        pos = advanced

if found:
    seen = set()
    for f in found:
        if f not in seen:
            print(f)
            seen.add(f)
else:
    print("  (no tracked accesses to target set)")
