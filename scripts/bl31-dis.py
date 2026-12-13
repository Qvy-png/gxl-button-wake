#!/usr/bin/env python3
# GXL BL31 (AArch64 ATF) disassembly helper — fleet bl31 decrypted via gxlimg -d.
# Usage: bl31-dis.py <bl31.bin> <cmd> [args...]
#   strings [min]         - strings with VA
#   imm <hexvalue>        - instructions whose operand equals value (mov/movk/cmp/and...)
#   xref <hexaddr>        - adrp/add pairs or mov abs resolving to address
#   func <hexva> [n]      - linear disasm n insns (default 200) from VA
#   sweep                 - full disasm to stdout (pipe to grep)
# NOTE: decrypted vendor blob stays OUT of git (~/re-blobs/); this tool is fine to track.
import sys, re
from capstone import Cs, CS_ARCH_AARCH64 as CS_ARCH_ARM64

HDR = 512  # amlcblk header; payload follows

def load(path):
    with open(path, "rb") as f:
        return f.read()

def base_va(data):
    # u64 load address at header offset 8
    return int.from_bytes(data[8:16], "little")

def payload(data):
    return data[HDR:]

def disasm_all(data, va=None):
    # Robust linear sweep: capstone's generator STOPS at the first bad encoding,
    # so disasm in chunks and skip 4 bytes on failure (AArch64 is 4-byte fixed).
    md = Cs(CS_ARCH_ARM64, 0)
    md.detail = True
    if va is None:
        va = base_va(data)
    p = payload(data)
    off = 0
    n = len(p)
    while off < n:
        got = False
        for ins in md.disasm(p[off: min(off + 0x400, n)], va + off):
            got = True
            yield ins
            off = ins.address - va + ins.size
        if not got:
            off += 4

def main():
    path, cmd = sys.argv[1], sys.argv[2]
    data = load(path)
    va0 = base_va(data)
    if cmd == "strings":
        minlen = int(sys.argv[3]) if len(sys.argv) > 3 else 6
        pat = rb"[\x20-\x7e]{" + str(minlen).encode() + rb",}"
        for m in re.finditer(pat, payload(data)):
            s = m.group().decode()
            if any(c.isalpha() for c in s):
                print("0x%x: %s" % (va0 + m.start(), s))
    elif cmd == "imm":
        target = int(sys.argv[3], 16) if sys.argv[3].lower().startswith("0x") else int(sys.argv[3])
        hexv = "#0x%x" % target
        for ins in disasm_all(data):
            if hexv in ins.op_str:
                print("%s: %s %s" % (hex(ins.address), ins.mnemonic, ins.op_str))
    elif cmd == "xref":
        addr = int(sys.argv[3], 16)
        page = addr & ~0xFFF
        lo, hi = addr & 0xFFF, addr
        adrp = {}
        for ins in disasm_all(data):
            if ins.mnemonic == "adrp":
                regs = ins.op_str.split(", ")
                adrp[regs[0]] = int(regs[1], 16)
            if ins.mnemonic in ("add", "ldr", "str") and addr in [
                    int(m.group(1), 16) for m in re.finditer(r"#0x([0-9a-f]+)", ins.op_str)]:
                # crude: operand immediate equals low bits and an adrp page matches
                pass
            # precise: match "x?, #0x1010000" style full addresses materialized
            if "#0x%x" % addr in ins.op_str or "#0x%x" % (addr - page) in ins.op_str:
                print("%s: %s %s" % (hex(ins.address), ins.mnemonic, ins.op_str))
    elif cmd == "func":
        addr = int(sys.argv[3], 16)
        n = int(sys.argv[4]) if len(sys.argv) > 4 else 200
        started = False
        cnt = 0
        for ins in disasm_all(data):
            if not started:
                if ins.address == addr:
                    started = True
                else:
                    continue
            print("%s: %s %s" % (hex(ins.address), ins.mnemonic, ins.op_str))
            cnt += 1
            if cnt >= n:
                break
    elif cmd == "sweep":
        for ins in disasm_all(data):
            print("%s: %s %s" % (hex(ins.address), ins.mnemonic, ins.op_str))
    else:
        print("unknown cmd", file=sys.stderr)
        sys.exit(2)

main()
