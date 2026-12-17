#!/usr/bin/env python3
"""BL30 button-wake patch FUNCTIONAL emulator (host-side, Unicorn CPU emulation).

Static verification (bl30-patch.py --verify, disasm match) proves the bytes are
what we intended to write. This proves the bytes DO what we intended: it runs
the patched fleet BL30 (gxl_v1.1.3103) on an emulated Cortex-M3 with MMIO
traps, and asserts the wake-arming semantics:

  test A  entry cave: emulate REG_CALLSITE with r0=&descriptor -> the cave must
          run REG_FN, then NVIC ClearPending(9) + Enable(9) (ISER/ICPR bit9).
          full mode additionally writes EDGE_POL/PIN_SEL0/FILTER final values.
  test B  seqemu handler cave: invoke vector[9] target directly with the
          handshake block in each state; assert ack semantics:
            d600==-1 (spin2 armed)  -> writes d604=2, d600=1
            d600==1  (already acked) -> no-op
            d600==0  (pre-spin2)     -> no-op (early-press race, documented)
  test C  seqemu END-TO-END: run the whole patched suspend fn:
          spin1 broken by simulating the AP handoff (d600:=0), deep block runs
          under MMIO traps, at spin2 entry we simulate the button press by
          dispatching vector[9] exactly as the NVIC would, then let spin2 exit
          and the firmware's OWN resume path run; assert the exit_reg write
          (0xc810023c) upper nibble == 2 (REMOTE).

Usage: bl30-emu.py <bl30.bin> [--mode seqemu|nvic9|full]
Exit 0 = all applicable tests pass.

Requires: unicorn (+capstone for diagnostics). PYTHONPATH may need
~/.local/lib/python3.15/site-packages on workstation.
"""
import sys, struct
from unicorn import *
from unicorn.arm_const import *
import capstone

BASE = 0x10000000
BLOB_END_PAD = 0x10010000  # RAM window covers blob + d380/d400/d600 + heap + stack

# fleet anchors (same as bl30-patch.py)
SUSPEND_FN      = 0x10003d9c
REG_CALLSITE    = 0x10003de2
REG_FN          = 0x10003cf4
NVIC_EN         = 0x10000648
NVIC_CLR        = 0x100006c0
CAVE            = 0x10005d60
IRQ9_VECTOR_OFF = 0x40 + 4 * 9
D600            = 0x1000d600
D604            = 0x1000d604
DESC            = 0x1000d600   # r0 at REG_CALLSITE
SP_TOP          = 0x1000f000
SENT            = 0xFFFFF100  # return/EXC_RETURN sentinel (mapped, b .)
EXIT_REG        = 0xc810023c
ISER0           = 0xE000E100   # NVIC fns store at (literal<<2): 0x38003840<<2
ICPR0           = 0xE000E280   # 0x380038a0<<2
EDGE_POL        = 0xc1109880
PIN_SEL0        = 0xc1109884
PIN_FILTER      = 0xc110988c
# spin loop addresses in the fleet suspend fn (literal-resolved, docs §17)
SPIN1_LOOP      = 0x10003dca   # r5=&d600; r4=[r5]; cmp 0; bne -> wait AP handoff
SPIN2_LOOP      = 0x10003e24   # r3=&d600; r5=[r3]; cmp 1; bne -> wait wake ack

MMIO_PAGES = (0xc1100000, 0xc1104000, 0xc1109000, 0xc8100000, 0xc8836000,
              0xc883c000, 0x38003000, 0xda100000, 0xda83c000, 0x20000000,
              0xd9013000, 0xd9000000, 0xE000E000, 0xc8838000, 0xc8839000)


class Emu:
    def __init__(self, blob):
        self.blob = blob
        self.uc = Uc(UC_ARCH_ARM, UC_MODE_THUMB)
        self.uc.mem_map(BASE, BLOB_END_PAD - BASE, UC_PROT_ALL)
        self.uc.mem_write(BASE, blob)
        self.mmio = {}          # page base -> bytearray(0x1000)
        self.writes = []        # (addr, val) every MMIO write
        self.reads  = []        # (addr, val) every MMIO read
        self.read_over = {0xc88380c8: 0xfffff,   # DDR training-done poll (wait @0x10003232)
                          0xc8839120: 0x7000,    # DDR PHY state bits[14:12]==7 (@0x10003282)
                          0xc883c280: 0x80000000,  # HHI status bit31 poll (@0x100039fa resume loop)
                          0xc8837018: 0x80000000,  # DDR PHY resume-done bit31 (@0x10002f04)
                          0xc8836034: 0x80000001}  # DDR resume: bit31 ready then bit0 done (@0x10002fd4/2fe2)
        self.stops = []
        self.trace = []   # ring of last executed (pc, insn) for stall forensics
        self.trace_head = []  # first 300 executed pcs
        self.entry = 0
        for p in MMIO_PAGES:
            self._map_page(p)
        self.uc.mem_map(0xFFFFF000, 0x1000, UC_PROT_ALL)  # sentinel page
        self.uc.mem_write(SENT, b'\xfe\xe7')  # b . infinite loop at sentinel
        self.uc.hook_add(UC_HOOK_MEM_READ, self._rd)
        self.uc.hook_add(UC_HOOK_MEM_WRITE, self._wr)
        self.uc.hook_add(UC_HOOK_MEM_UNMAPPED, self._unmapped)
        self.uc.hook_add(UC_HOOK_INSN_INVALID, self._bad_insn)

    def _map_page(self, p):
        if p not in self.mmio:
            self.uc.mem_map(p, 0x1000, UC_PROT_ALL)
            self.mmio[p] = bytearray(0x1000)

    def _rd(self, uc, access, addr, size, val, user_data):
        page = addr & ~0xFFF
        if page in self.mmio:
            # CBUS timer counters free-run: delay loops poll these; advance 1 ms/read
            if 0xc1109980 <= addr <= 0xc11099bc:
                self.entry += 1000
                v = (self.entry & 0xFFFFFFFF).to_bytes(4, 'little')
                self.mmio[page][addr-page:addr-page+4] = v
                uc.mem_write(addr, v)
            if addr in self.read_over:
                rv = (self.read_over[addr] & 0xFFFFFFFF).to_bytes(4, 'little')
                self.mmio[page][addr-page:addr-page+4] = rv
                uc.mem_write(addr, rv)
                v = self.read_over[addr]
            else:
                v = int.from_bytes(bytes(self.mmio[page][addr-page:addr-page+4]), 'little')
            self.reads.append((addr, v))
            return False  # value now lives in the emulated page
        return False

    def _wr(self, uc, access, addr, size, val, user_data):
        page = addr & ~0xFFF
        if page in self.mmio:
            if addr == 0xc8839004:  # DDR PD request -> PHY state transition
                req = val & 7
                prev = self.read_over[0xc8839120] & 7
                if req == 0:   st = 0
                elif req == 1: st = 1 if prev == 3 else 5   # resume vs self-refresh entry
                elif req == 3: st = 5
                else:          st = 3                        # req 2 or 4: power-up steps
                self.read_over[0xc8839120] = 0x7000 | st
            self.mmio[page][addr-page:addr-page+4] = (val & 0xFFFFFFFF).to_bytes(4, 'little')
            self.writes.append((addr, val))
        return False

    def _unmapped(self, uc, access, addr, size, value, user_data):
        # auto-map unknown MMIO pages so the firmware keeps walking
        page = addr & ~0xFFF
        self.stops.append(f"unmapped access {addr:#x} (page {page:#x})")
        try:
            self._map_page(page)
            return True
        except UcError:
            return False

    def _trace_cb(self, uc, addr, size, u):
        self.trace.append(addr)
        if len(self.trace_head) < 300:
            self.trace_head.append(addr)
        if len(self.trace) > 4000:
            del self.trace[:2000]

    def _bad_insn(self, uc, user_data):
        # WFE/WFI and friends: skip the instruction (2 or 4 bytes by first halfword)
        hw = int.from_bytes(bytes(uc.mem_read(uc.reg_read(UC_ARM_REG_PC), 2)), 'little')
        ln = 4 if (hw & 0xE000) in (0xE000, 0xF000) and (hw & 0xF800) in (0xF800,) else 2
        if hw in (0xBF30, 0xBF20, 0xBFEF, 0xBF10, 0xBFE0):  # wfe/wfi thumb T1
            ln = 2
        uc.reg_write(UC_ARM_REG_PC, uc.reg_read(UC_ARM_REG_PC) + ln | 1)  # keep thumb
        return True

    # ---- RAM helpers ----
    def rd32(self, addr):
        return struct.unpack('<I', bytes(self.uc.mem_read(addr, 4)))[0]

    def wr32(self, addr, val):
        self.uc.mem_write(addr, struct.pack('<I', val & 0xFFFFFFFF))

    def run(self, begin, until=None, max_insn=2_000_000):
        self.uc.reg_write(UC_ARM_REG_CPSR, 0x20)  # T bit
        self.uc.reg_write(UC_ARM_REG_SP, SP_TOP)
        self.uc.reg_write(UC_ARM_REG_LR, until if until else SENT)
        self.uc.reg_write(UC_ARM_REG_R0, 0)
        try:
            self.uc.emu_start(begin | 1, until, 0, max_insn)
        except UcError as e:
            pc = self.uc.reg_read(UC_ARM_REG_PC)
            self.stops.append(f"UcError {e} @pc={pc:#x}")
        return self.uc

    def wrote(self, addr, val=None):
        return [v for (a, v) in self.writes if a == addr and (val is None or v == val)]


def load_mode_layout(blob):
    """Recover cave2 from the seqemu-patched blob (vector table is the source of truth)."""
    vec = struct.unpack_from('<I', blob, IRQ9_VECTOR_OFF)[0]
    return vec & ~1


def test_a(blob, mode):
    print(f"--- test A: entry cave @REG_CALLSITE (mode={mode}) ---")
    e = Emu(blob)
    e.wr32(DESC, 0)  # descriptor all-zero (the real per-suspend state)
    e.uc.reg_write(UC_ARM_REG_CPSR, 0x20)
    e.uc.reg_write(UC_ARM_REG_SP, SP_TOP)
    e.uc.reg_write(UC_ARM_REG_R0, DESC)
    e.uc.reg_write(UC_ARM_REG_LR, REG_CALLSITE + 4)  # cave pop {pc} returns here
    try:
        e.uc.emu_start(REG_CALLSITE | 1, REG_CALLSITE + 4, 0, 500_000)
    except UcError as ex:
        print(f"  FAIL: UcError {ex} pc={e.uc.reg_read(UC_ARM_REG_PC):#x}")
        return False
    ok = True
    iser = e.wrote(ISER0)
    icpr = e.wrote(ICPR0)
    print(f"  ISER0 writes: {[hex(v) for v in iser]}  ICPR0 writes: {[hex(v) for v in icpr]}")
    if not (iser and iser[-1] & 0x200):
        print("  FAIL: NVIC EnableIRQ(9) (ISER0 bit9) not observed"); ok = False
    if not (icpr and icpr[-1] & 0x200):
        print("  FAIL: NVIC ClearPendingIRQ(9) (ICPR0 bit9) not observed"); ok = False
    if mode == "full":
        gpio_w = [(hex(a), hex(v)) for (a, v) in e.writes if (a & ~0xFFF) == 0xc1109000]
        print(f"  CBUS 0xc1109xxx write sequence: {gpio_w}")
        for reg, exp, name in ((EDGE_POL, 0x00020002, "EDGE_POL"),
                               (PIN_SEL0, 0x0000073a, "PIN_SEL0"),
                               (PIN_FILTER, 0x00000070, "PIN_FILTER")):
            got = e.wrote(reg)
            if not got or got[-1] != exp:
                print(f"  FAIL: {name} last write {got[-1]:#x} != {exp:#x}" if got else f"  FAIL: {name} never written")
                ok = False
    print("  PASS" if ok else "  FAIL")
    return ok


def invoke_irq9(e, d600_state):
    """Dispatch vector[9] the way the NVIC would: fresh frame, EXC_RETURN in lr."""
    vec = struct.unpack_from('<I', bytes(e.uc.mem_read(BASE + IRQ9_VECTOR_OFF, 4)), 0)[0]
    e.wr32(D600, d600_state & 0xFFFFFFFF)
    e.wr32(D604, 0xdead)
    e.uc.reg_write(UC_ARM_REG_CPSR, 0x20)
    e.uc.reg_write(UC_ARM_REG_SP, SP_TOP - 0x40)
    e.uc.reg_write(UC_ARM_REG_LR, SENT | 1)  # EXC_RETURN-ish: pop {pc} lands on sentinel
    e.uc.emu_start(vec | 1, SENT, 0, 100_000)
    return e.rd32(D600), e.rd32(D604)


def test_b(blob):
    print("--- test B: seqemu handler cave guard semantics ---")
    cave2 = load_mode_layout(blob)
    if cave2 == BASE:
        print("  SKIP: not a seqemu blob (vector[9] not redirected)")
        return True
    e = Emu(blob)
    ok = True
    d600, d604 = invoke_irq9(e, 0xFFFFFFFF)
    print(f"  d600=-1 (spin2 armed): -> d600={d600:#x} d604={d604:#x} (expect 0x1 / 0x2)")
    if not (d600 == 1 and d604 == 2):
        print("  FAIL: handler did not ack spin2"); ok = False
    d600, d604 = invoke_irq9(e, 1)
    print(f"  d600=1 (already acked): -> d600={d600:#x} d604={d604:#x} (expect 0x1 / 0xdead)")
    if not (d600 == 1 and d604 == 0xdead):
        print("  FAIL: handler clobbered an existing ack"); ok = False
    d600, d604 = invoke_irq9(e, 0)
    print(f"  d600=0 (pre-spin2 early press): -> d600={d600:#x} d604={d604:#x} (expect no-op)")
    if not (d600 == 0 and d604 == 0xdead):
        print("  FAIL: handler acked outside spin2"); ok = False
    print(f"  handler cave @0x{cave2:x}: " + ("PASS" if ok else "FAIL"))
    return ok


def test_c(blob):
    print("--- test C: seqemu END-TO-END suspend fn + simulated press ---")
    if load_mode_layout(blob) == BASE:
        print("  SKIP: not a seqemu blob")
        return True
    e = Emu(blob)
    e.wr32(DESC, 0)          # descriptor all-zero
    e.wr32(D600, 0xFFFFFFFF) # entry state
    ok = True
    state = {"spin1_hits": 0, "spin2_hits": 0, "press_done": False, "exit_val": None}

    def hook_spin1(uc, addr, size, u):
        # first arrival: simulate AP handoff ack (d600 := 0) so spin1 exits
        if state["spin1_hits"] == 0:
            e.wr32(D600, 0)
        state["spin1_hits"] += 1

    def hook_spin2(uc, addr, size, u):
        # first arrival: deep block done, d600 was re-stamped -1 by the fn.
        # Simulate the button: dispatch vector[9] inline (nested emu_start is
        # not allowed, so we stop and the driver resumes after).
        if state["spin2_hits"] == 0:
            state["r5_at_spin2"] = uc.reg_read(UC_ARM_REG_R5)
            state["r3_at_spin2"] = uc.reg_read(UC_ARM_REG_R3)
            uc.emu_stop()
        state["spin2_hits"] += 1

    def hook_exit(uc, addr, size, u):
        pass

    ht = e.uc.hook_add(UC_HOOK_CODE, e._trace_cb)
    # r5 watchdog: log r5 at every suspend-fn bl return site to find clobbers
    RET_SITES = (0x10003dd8,0x10003ddc,0x10003de4,0x10003dec,0x10003df2,0x10003df8,
                 0x10003dfe,0x10003e02,0x10003e06,0x10003e0a,0x10003e10,0x10003e22)
    def hook_r5(uc, addr, size, u):
        state.setdefault("r5log", []).append((hex(addr), hex(uc.reg_read(UC_ARM_REG_R5))))
    for rs in RET_SITES:
        e.uc.hook_add(UC_HOOK_CODE, hook_r5, begin=rs, end=rs)
    def hook_logskip(uc, addr, size, u):  # printf-style logger: uninitialized
        uc.reg_write(UC_ARM_REG_PC, uc.reg_read(UC_ARM_REG_LR) | 1)  # KEEP thumb bit!
    e.uc.hook_add(UC_HOOK_CODE, hook_logskip, begin=0x100040ac, end=0x100040ad)
    def hook_probe(uc, addr, size, u):
        state.setdefault("probe", []).append(
            ("r5", hex(uc.reg_read(UC_ARM_REG_R5)), "lit", hex(e.rd32(0x10003f00))))
    h1 = e.uc.hook_add(UC_HOOK_CODE, hook_spin1, begin=SPIN1_LOOP, end=SPIN1_LOOP + 2)
    e.uc.hook_add(UC_HOOK_CODE, hook_probe, begin=0x10003dcc, end=0x10003dcc)
    h2 = e.uc.hook_add(UC_HOOK_CODE, hook_spin2, begin=SPIN2_LOOP, end=SPIN2_LOOP + 2)
    stamp = {"n": 0}
    def hook_stamp(uc, addr, size, u):
        stamp["n"] += 1
        stamp["r5"] = uc.reg_read(UC_ARM_REG_R5)
    e.uc.hook_add(UC_HOOK_CODE, hook_stamp, begin=0x10003e1e, end=0x10003e1f)
    e.uc.reg_write(UC_ARM_REG_CPSR, 0x20)
    e.uc.reg_write(UC_ARM_REG_SP, SP_TOP)
    e.uc.reg_write(UC_ARM_REG_R0, 0)      # suspend arg (stored to d404)
    e.uc.reg_write(UC_ARM_REG_LR, SENT | 1) # fn return sentinel
    try:
        e.uc.emu_start(SUSPEND_FN | 1, SENT, 0, 3_000_000)
    except UcError as ex:
        print(f"  FAIL: UcError {ex} pc={e.uc.reg_read(UC_ARM_REG_PC):#x}")
        md = capstone.Cs(capstone.CS_ARCH_ARM, capstone.CS_MODE_THUMB)
        for a in e.trace[-30:]:
            ins = next(md.disasm(bytes(e.uc.mem_read(a, 4)), a), None)
            print(f"    trace {a:#010x} {ins.mnemonic if ins else '?'} {ins.op_str if ins else ''}")
        return False
    pc = e.uc.reg_read(UC_ARM_REG_PC)
    if state["spin2_hits"] == 0:
        print(f"  FAIL: never reached spin2 (stuck @pc={pc:#x}, stops={e.stops}, entry={e.entry}, r5={e.uc.reg_read(UC_ARM_REG_R5):#x}, timer={e.rd32(0xc1109988):#x})")
        md = capstone.Cs(capstone.CS_ARCH_ARM, capstone.CS_MODE_THUMB)
        tail = e.trace[-40:]
        for a in tail:
            ins = next(md.disasm(bytes(e.uc.mem_read(a, 4)), a), None)
            print(f"    trace {a:#010x} {ins.mnemonic if ins else '?'} {ins.op_str if ins else ''}")
        return False
    print(f"  reached spin2 after {state['spin1_hits']} spin1 loops; d600 now {e.rd32(D600):#x}; stamp3e1e={stamp} r5@spin2={state.get("r5_at_spin2"):#x} r3@spin2={state.get("r3_at_spin2"):#x} r5log={state.get("r5log")} probe={state.get("probe")} first-trace={[hex(x) for x in e.trace_head[:80]]}")
    # simulate the press: run the IRQ9 handler standalone
    vec = struct.unpack_from('<I', blob, IRQ9_VECTOR_OFF)[0]
    saved_sp = e.uc.reg_read(UC_ARM_REG_SP)
    d600_before = e.rd32(D600)
    e.uc.reg_write(UC_ARM_REG_CPSR, 0x20)
    e.uc.reg_write(UC_ARM_REG_SP, SP_TOP - 0x400)
    e.uc.reg_write(UC_ARM_REG_LR, SENT | 1)
    try:
        e.uc.emu_start(vec | 1, SENT, 0, 100_000)
    except UcError as ex:
        print(f"  FAIL: handler UcError {ex}")
        return False
    d600_after = e.rd32(D600)
    print(f"  press: d600 {d600_before:#x} -> {d600_after:#x}, d604={e.rd32(D604):#x}")
    if d600_after != 1:
        print("  FAIL: handler did not break spin2 (d600 != 1)")
        return False
    # resume the suspend fn from spin2; capture the exit_reg write
    e.uc.reg_write(UC_ARM_REG_SP, saved_sp)
    e.uc.hook_del(h2)
    exit_writes = []
    def hook_exitreg(uc, access, addr, size, val, u):
        if addr == EXIT_REG:
            exit_writes.append(val)
            if (val >> 28) & 0xF:   # stop once a non-zero method nibble lands (0 = clear)
                uc.emu_stop()
    e.uc.hook_add(UC_HOOK_MEM_WRITE, hook_exitreg)
    try:
        e.uc.emu_start(pc | 1, SENT, 0, 40_000_000)
    except UcError as ex:
        print(f"  note: post-spin2 UcError {ex} pc={e.uc.reg_read(UC_ARM_REG_PC):#x}")
    if not exit_writes:
        print(f"  FAIL: exit_reg never written (pc={e.uc.reg_read(UC_ARM_REG_PC):#x})")
        return False
    nib = (exit_writes[-1] >> 28) & 0xF
    print(f"  exit_reg writes {[hex(v) for v in exit_writes]} -> final nibble {nib} (expect 2=REMOTE)")
    if nib != 2:
        ok = False
    print("  " + ("PASS" if ok else "FAIL"))
    return ok


def main():
    args = sys.argv[1:]
    mode = "seqemu"
    if "--mode" in args:
        i = args.index("--mode"); mode = args[i+1]; del args[i:i+2]
    blob = open(args[0], "rb").read()
    md = capstone.Cs(capstone.CS_ARCH_ARM, capstone.CS_MODE_THUMB)
    vec = struct.unpack_from("<I", blob, IRQ9_VECTOR_OFF)[0]
    print(f"blob {len(blob)} B, vector[9]={vec:#x}, mode={mode}")
    results = []
    if mode in ("nvic9", "full"):
        results.append(test_a(blob, mode))
    if mode == "seqemu":
        results.append(test_a(blob, "full"))  # seqemu embeds the full entry cave
        results.append(test_b(blob))
        results.append(test_c(blob))
    print("=== OVERALL:", "ALL PASS" if all(results) else "FAILURES PRESENT", "===")
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
