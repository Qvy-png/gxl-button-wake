#!/usr/bin/env python3
# Find bl-callers of a function + annotate arg setup before each call site
# Usage: bl30-callers.py <hexaddr> [ctx_lines]
import sys, types
BL30 = "/home/qvy/build/cache/sources/amlogic-boot-fip/p212/bl30.bin"
src = open("/home/qvy/Code/gxl-button-wake/scripts/bl30-dis.py").read()
src = src.split('if __name__ == "__main__":')[0]
mod = types.ModuleType("b30")
exec(compile(src, "b30", "exec"), mod.__dict__)

data = mod.load(BL30)
insns = mod.all_insns(data)
lits = mod.pc_literals(insns, data)

target = int(sys.argv[1], 16)
ctx_n = int(sys.argv[2]) if len(sys.argv) > 2 else 14

print(f"# callers of 0x{target:08x}:")
for i, ins in enumerate(insns):
    if ins.mnemonic == "bl" and (int(ins.op_str.strip().replace("#",""),16) | 1) == (target | 1):
        print(f"=== call site 0x{ins.address:08x} ===")
        for c in insns[max(0, i - ctx_n): i + 2]:
            ann = ""
            if c.address in lits:
                ann = f"   ; -> 0x{lits[c.address][0]:08x}"
            print(f"  0x{c.address:08x}: {c.mnemonic:8s} {c.op_str}{ann}")
