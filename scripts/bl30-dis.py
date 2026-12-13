#!/usr/bin/env python3
# BL30 Cortex-M3 disassembly helper (reusable RE tooling; supersedes ad-hoc scratch scripts)
# Usage: bl30-dis.py <bl30.bin> <cmd> [args...]
#   strings                 - list strings with image addresses
#   xref <hexaddr|substr>   - code lines whose PC-relative literals load this address/string
#   func <hexaddr>          - linear disassembly of a function (stops at pop {...pc} + padding)
#   nvic                    - all literals in the ARM private-peripheral range (0xE000xxxx) + who loads them
#   imm <hexvalue>          - mov/orr immediates equal to value + context
#   sweep <hexaddr> <n>     - raw linear disasm n instructions from addr
import sys
from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB

BASE = 0x10000000

def load(path):
    with open(path, "rb") as f:
        return f.read()

def all_insns(data):
    """Robust linear sweep: capstone's generator STOPS at the first bad encoding,
    so disasm in chunks and skip 2 bytes on failure (Thumb is 2-byte aligned)."""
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

def find_strings(data):
    out = []
    cur, start = b"", 0
    for i, b in enumerate(data):
        if 0x20 <= b < 0x7F:
            if not cur:
                start = i
            cur += bytes([b])
        else:
            if len(cur) >= 5:
                out.append((BASE + start, cur.decode()))
            cur = b""
    if len(cur) >= 5:
        out.append((BASE + start, cur.decode()))
    return out

def pc_literals(insns, data):
    """map: insn address -> (literal value, literal address) for ldr rX,[pc,#imm]"""
    lit = {}
    for ins in insns:
        if ins.mnemonic == "ldr" and "[pc," in ins.op_str:
            try:
                off = int(ins.op_str.split("#")[1].rstrip("]"), 0)
            except Exception:
                continue
            la = ((ins.address + 4) & ~3) + off
            if la + 4 <= len(data) + BASE:
                val = int.from_bytes(data[la - BASE: la - BASE + 4], "little")
                lit[ins.address] = (val, la)
    return lit

def main():
    path, cmd = sys.argv[1], sys.argv[2]
    data = load(path)
    insns = all_insns(data)
    lits = pc_literals(insns, data)

    if cmd == "strings":
        for a, s in find_strings(data):
            print(f"0x{a:08x}  {s}")
    elif cmd == "xref":
        arg = sys.argv[3]
        if arg.startswith("0x"):
            targets = {int(arg, 16)}
            label = arg
        else:
            targets = {a for a, s in find_strings(data) if arg in s}
            label = repr(arg)
        print(f"# xref to {label} ({len(targets)} addrs)")
        for ins in insns:
            if ins.address in lits:
                val, la = lits[ins.address]
                if val in targets or any(val == t for t in targets):
                    print(f"0x{ins.address:08x}: {ins.mnemonic} {ins.op_str}   ; -> 0x{val:08x}")
    elif cmd == "func":
        addr = int(sys.argv[3], 16)
        for ins in insns:
            if ins.address < addr:
                continue
            ann = ""
            if ins.address in lits:
                val, la = lits[ins.address]
                ann = f"   ; 0x{val:08x}"
            print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str}{ann}")
            if ins.address > addr + 0x400:
                break
            if ins.mnemonic == "pop" and "pc" in ins.op_str:
                # peek: stop only if next is padding (00 00)
                nxt = data[ins.address + ins.size - BASE: ins.address + ins.size + 2 - BASE]
                if nxt in (b"\xf0\x00", b"\x00\x00", b"\xf0\x00\xf0\x00"):
                    break
    elif cmd == "nvic":
        for ins in insns:
            if ins.address in lits:
                val, la = lits[ins.address]
                if 0xE0000000 <= val <= 0xE0040000:
                    print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str}   ; -> 0x{val:08x}")
    elif cmd == "imm":
        v = int(sys.argv[3], 16)
        for i, ins in enumerate(insns):
            if f"#{v:#x}" in ins.op_str or f"#{v}" == ins.op_str.split(", ")[-1]:
                ctx = insns[max(0, i - 2): i + 3]
                print(f"--- 0x{ins.address:08x}")
                for c in ctx:
                    print(f"    {c.mnemonic} {c.op_str}")
    elif cmd == "sweep":
        addr, n = int(sys.argv[3], 16), int(sys.argv[4])
        cnt = 0
        for ins in insns:
            if ins.address < addr:
                continue
            ann = ""
            if ins.address in lits:
                val, la = lits[ins.address]
                ann = f"   ; 0x{val:08x}"
            print(f"0x{ins.address:08x}: {ins.mnemonic:8s} {ins.op_str}{ann}")
            cnt += 1
            if cnt >= n:
                break

if __name__ == "__main__":
    main()
