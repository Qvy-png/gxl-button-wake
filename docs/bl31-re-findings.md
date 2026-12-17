# GXL BL31 (secure monitor) RE — decrypted 2026-12-13

## 0. HEADLINE: BL31 IS DECRYPTED + fleet EL3 = vendor BL31

Two prior project assumptions were WRONG or unverified, both now settled:

1. **"bl31.img encrypted" (ROADMAP §7/§9) — NO LONGER TRUE.** The Amlogic
   "encryption" on the FIP bl3x entries is AES-256-CBC with the **key and IV
   stored in plaintext inside the 512-byte amlcblk header** (key @ +64, iv @ +96).
   `gxlimg -d -t bl3x bl31.enc bl31.bin` (the tool already in the Armbian tree)
   decrypts it in one step. Decrypted fleet BL31: full ATF image,
   `v1.0(debug):98abdeb4b`, `Built: 13:55:40, Oct 30 2020`, sources
   `plat/gxl/bl31_plat_setup.c`, `plat/gxl/plat_pm.c`, `plat/gxl/plat_gic.c`,
   `services/amlogic/sip_svc.c`, secure-boot module `Amlogic-secure-boot-module-v0.4`.
2. **The fleet boards DO run the vendor BL31 at EL3.** The board FIP is a gxlimg
   repack of the factory boot0 dump that replaces ONLY bl33 (u-boot) — verified
   by extracting the fleet's own `backup_boot0.bin`:
   `bl2.sign 49152, bl30.enc 30208, bl301.enc 9216, bl31.enc 103936, bl33.enc 8192`.
   Consequences:
   - SMC 0x82000042 reaches a REAL vendor handler (not a u-boot invalid-scall).
   - **The ko's immediate-issue `arm` attr is NOT a hang risk** — EXP-B press
     rounds are safe to run from that angle.
   - PSCI (SYSTEM_SUSPEND etc.) is vendor BL31's — same code stock Android used.

Blob handling rule: decrypted image lives at `~/re-blobs/gxl-bl31/bl31-fleet-decrypted.bin`
(md5 e571561c8a74563a8a867650756b5ebb) — **NEVER commit vendor blobs to the
GitHub-pushed repo** (same rule as amrisc-re). Tooling is tracked:
`scripts/bl31-dis.py` (AArch64 capstone helper: strings/imm/xref/func/sweep,
robust chunked sweep — same early-stop pitfall as bl30-dis.py; capstone 6 uses
`CS_ARCH_AARCH64`). VA base = u64 @ header+8 = 0x10100000; file payload starts
at file offset 512.

## 1. SMC dispatch architecture (sip_svc)

Entry: EL3 SMC vector → handler at 0x101013c8: `w19 = smc_fid`, binary-search
tree of `cmp w19, #0x820000XX` (40 IDs mapped, see table below), default →
0x10101d0c (SMC_UNK path). Each leaf loads a function pointer from an OPS
struct: `x0 = [0x101be698]` (global, runtime — **never written inside the BL31
image**, so BL2 fills it via plat_params; the copy at 0x10100360 moves BL2
params into 0x101be668/0x101be680) then `blr ops[off](x1, ...)`.
Assert wrapper 0x10101d3c checks ops != NULL ("sip_svc_plat_ops", sip_svc.c).

Full dispatch map (SMC 0x820000XX → branch):
```
0x10->1afc 0x11->b80-path(+0x100) 0x12->aec 0x13->b0c 0x14->b1c 0x15->b34
0x16->b44 0x17->(path +0x128) 0x18->b5c 0x1a->b6c/(+0x138) 0x1c->b94
0x1d->c1c 0x1e->c34 0x1f->c4c 0x21->8a8 0x23->8b4 0x24->8c4 0x26->8d4
0x28->bb4 0x2e->ca0 0x2f->c78 0x30->958 0x31->934 0x33->9f4 0x34->9bc
0x35->98c 0x40->8f4 0x41->90c 0x42->FALLTHRU 1748 (+0x98) 0x43->ba4(+0x158)
0x45->bec 0x46->cc4 0x4a->ce4 0x50->a30 0x60->a70 0x62->a44 0x64->a80
0x65->a90 0x67->ac4 0x69->aa4 0xff->a08
```

## 2. What SMC 0x82000042 actually does (the "suspend_reason" SMC)

**UNVERIFIED LINK:** the ops struct base is the runtime global [0x101be698]
(filled by BL2, no writer in the BL31 image). A static fn-ptr table at VA
0x10113b50 is a CANDIDATE (it contains opteed_smc_handler among 38 pointers —
could equally be another framework table); IF it is the ops struct, then
ops+0x98 = **0x101090cc**: `f(0x10040000-block, reason)` → 0x10109950:
iterates a CLIENT REGISTRY (static table VA 0x1013b568, stride 0x90, count
u32 @ 0x1013b560; entry fields: flags +0x88 bit0=valid, key u32 +0x50,
string ptr +0x60, string len +0x50-adj) and for every valid entry with a
string, **appends the NUL-terminated string into shared block 0x10040000**
(+0 = total bytes, +4 = payload), returns 0.

Four shared blocks exist (accessor fns 0x101091a4-bc): 0x10000000, 0x10040000,
0x10080000, 0x100c0000 — inside the secmon DRAM carve-out the AP peeked at
(04:2x entry) but in BL31's OWN address space usage; BL30 reads its copies via
the M3 window (the §7 descriptor @0x1000d600 sits in the first block's range).

**Verdict: 0x82000042 looks like a QUERY/serialize (collect registered client
names), NOT a wake-arm.** The ROADMAP's "wake arming = SMC 0x82000042 with
reason" story came from the vendor kernel's `suspend_reason_store` — and that
call site is itself broken (see §3). The real wake-arming interface is still
UNIDENTIFIED; candidates = the registry SMCs (0x30-0x35, 0x40-0x46 family) or
automatic arming inside the PSCI SYSTEM_SUSPEND path. (If the ops-table
attribution above is wrong, 0x42's true handler is still simply UNKNOWN —
either way the SMC-arm premise is unproven and the §3 bug is real.)

## 3. VENDOR KERNEL BUG that undermines the whole SMC-arm story

`drivers/amlogic/pm/gx_pm.c` (4.9, cached vendor49/):
```c
ret = kstrtouint(buf, 0, &suspend_reason);
switch (ret) {
case 1:  __invoke_psci_fn_smc(0x82000042, suspend_reason, 0, 0);
default: return -EINVAL;
}
```
`kstrtouint` returns **0** on success, never 1 → the SMC line is DEAD CODE and
every write to `/sys/.../suspend_reason` returns -EINVAL. Stock Android wake
therefore never armed via this path either — consistent with §2 (the SMC is a
harmless query). **EXP-B as scripted (ko `arm` = SMC 0x82000042(reason)) will
most likely be a NO-OP, not a wake-arm.** Press rounds stay safe and still
produce valid EXP-A data (does an unaided GPIOAO_7 edge wake?), but the
"arm2/arm6" semantics need the true arming interface found first.

## 4. Registry internals (leads for the true arming path)

- 0x10109110(key): registry lookup by +0x50 field, returns entry ptr; used by
  0x101099ec(block+4, size): if size <= 0x4f → lookup → set entry flags |= 2
  (bit1 = "enabled"?) → 0x101093c8 (post-action, likely the BL30 notify).
- ops+0xa0 (0x101090e8): reads block 0x10000000 first u32 as key → 0x101099ec.
- 0x101091d4 (init?): zeroes block 0x100c0000 (0x1c bytes), calls 0x10109a8c
  (reset counter @0x1017d968), zeroes 0x1013b568 table region (0x2400 bytes),
  memcmp 0x10080000+0x14 vs string @0x101166b9 ... — boot-time registry setup.
- SMC 0x31 branch (0x10101934): calls ops[0x58][0]() then ops[0x58](x1,x2) —
  arg-passing registration candidates: 0x30/0x31/0x33/0x34/0x35/0x40/0x41.

## 5. NEXT (next entry, board-independent)

1. Decode BL31 PSCI SYSTEM_SUSPEND path (`gxbb_do_plat_actions` string
   @0x10113ce8, plat_pm.c): does suspend auto-arm registry clients and write
   the BL30 descriptor? That would make wake arming = REGISTRATION (which
   SMC registers a client with a gpio_intc pin/mask?) — find the registration
   SMC semantics among 0x30-0x46 branches.
2. `gxlimg -u bl2.sign` (unsign is supported) — hunt the ops struct BL2
   installs at [0x101be698]; the true wake-arm handler may live in BL2.
3. Cross-check vs LibreELEC p212 bl31.img (gxlimg -d gave 0 bytes — inspect
   its container: may be raw or a different amlcblk variant).
4. Only then revise EXP-B/press-battery arm semantics.

## 6. ENTRY 2026-12-13 06:4x — SUSPEND PATH + OPS TABLE DECODED (SMC-arm premise fully dead)

Upstream anchor: Amlogic GX support WAS upstreamed (ATF v2.1 plat/meson/gxbb,
v2.2 plat/amlogic/gxl) but the upstream port is MINIMAL (no suspend at all) —
the vendor fork (v1.0 base) carries the suspend machinery. v1.0 struct
`plat_pm_ops` fetched from include/bl31/services/psci.h (v1.0 tag) and used to
map the binary.

### 6.1 plat_pm_ops table + suspend path (BL31)
- `plat_setup_psci_ops` @0x10100ab8 stores **0x10113b30** = the ops table:
  standby=NULL, on=0x10100830, off=0x10100a10, **suspend=0x10100a80**,
  on_finish=0x10100990, suspend_finish=0x10100934, system_off=0x1010098c,
  system_reset=0x1010074c.
- `gxbb_do_plat_actions` = 0x10100878 (asserts plat_pm.c:82/92/93 — validates
  suspend_level==1 vs psci_get_suspend_afflvl/max_phys_off_afflvl; returns
  -35 PSCI_E_NOT_SUPPORTED otherwise).
- **affinst_suspend (0x10100a80) writes NO wake descriptor** — it only clears a
  per-CPU flag at 0xd9013f08+16·core (SCPI shared region) and returns. The
  power-down itself: on_finish path sets bit 0x100 @0xda10025c, then
  scpi_set_css_power_state(mpidr, OFF...) via mailbox 0xc4302000.
- Boot-time BL30 handshake: spin on (0xda10023c>>20)&3==3 @0x101003fc
  (SCP_STAT ready bits — matches upstream AML_AO_RTI_SCP_IS_READY pattern).

### 6.2 sip ops table FOUND — §1/§2 mystery resolved
`sip_svc_setup` @0x10101d3c calls `sip_svc_plat_init` @0x10100bd8 which does
`str 0x10113d08, [x0]` — **the ops struct is the static table @0x10113d08**
(the §2 claim "no writer in the image" was wrong: the writer exists, the
earlier pointer-run scan just started at +0x48 and missed the table head).
Full SMC->handler map extracted with NEW tool `scripts/bl31-smcmap.py`:
- 0x10/0x12/0x13..0x1c -> 0x1010a4xx family (secure storage)
- 0x21/0x23/0x24/0x26 -> 0x101091a4.. shared-block accessors (GET_SHARE_MEM)
- 0x30/0x31/0x33/0x34/0x35 -> 0x10101fb8-0x10102124: **bounded FIFO/queue
  copy API** (get-count @obj+0x14, offset+size<=capacity checks) = secure
  storage message queue, NOT wake registration.
- 0x40/0x41 -> 0x10100bd4 (stub b 0x10100fe4)
- **0x42 -> ops+0x98 = 0x10100b20** (verified at the dispatch leaf 0x10101748)
- 0x43 -> 0x10100b4c (STATUS_REG3 nibble-field getter, switch on arg-1 <4)
- 0x67 -> 0x101090cc = the client-registry serialize ("query") that §2 had
  misattributed to 0x42.

### 6.3 TRUE SMC 0x82000042 semantics
```c
handler(x0=arg): u32 v = readl(0xda10001c);          // AO_RTI_STATUS_REG3
                v &= ~0xf00;                          // clear bits 8-11
                if (arg == 1) v |= 0x100;             // set bit 8
                writel(v, 0xda10001c);
```
It is a **sticky AO flag set/clear**, not a reason-value arm (the ==1 test
proves the pm.h reason enum story was never real). STATUS_REG3 is always-on
domain (survives suspend; system_off/reset clear bits 4-11 — same field).
BL30 consumes only the LOW NIBBLE of STATUS_REG3 (2 code sites):
- 0x10003728: if (SR3 & 0xf) -> writes 0x4200 @0xc8100010 + AO init block
- 0x10001c4c (called from resume path 0x1000577e): SCP_STAT[15:12] = SR3&0xf;
  SR3 = (SR3 & ~0xf) | 0xd
Bit 8 has NO BL30 consumer (no computed-base reads either — literal scan
negative). Consumer = AP-side bootreason readers at best.

### 6.4 BL2 unsign + negative
`gxlimg -t bl2 -u bl2.sign bl2.bin` -> plaintext ARC image ("gxl g767b31d",
built 2021-03-19, "Board ID =", "bl30 busy error"). Literal scan: BL2 writes
NO wake descriptor (no 0x1000d600/d400/94a0 literals; single 0x1000d280 hit).

### 6.5 BL30 suspend-entry handler (0x10005288) — descriptor lifecycle
memset(0x1000d600, 0, 0xb4) at EVERY suspend entry -> 0x100094a0=1 ->
0x1000d380=-1, +0x80=6, +0x84=suspend-arg -> wait-flag 0x1000d600=-1 ->
SPIN until [r8]==0 (AP handshake) -> atomic-get-clear (0x10004a4c) ->
registration fn 0x1000508c arms per descriptor. So the descriptor is REBUILT
at suspend entry; entries are filled between the memset and registration —
prime suspect = the SCPI mailbox arg blocks (0xd9013a00/0xd9013800) that
BL31's scpi_set_css_power_state writes. NEXT: trace what fills the entry
area (0x1000d600+0x14 stride 0x1c) in the window.

### 6.6 PROJECT CONSEQUENCES (hard)
1. **No AP wake-arm interface exists in BL31.** SMC 0x42 arm = dead (vendor
   call site dead + handler is a flag, not an arm). The gxl-ao-wake driver's
   SMC-at-PM_SUSPEND_PREPARE design is INVALID for wake arming (the
   exit_reg-read + key-synthesis half survives and is still useful).
2. **Press rounds are pure EXP-A semantics**: does BL30's own suspend-time
   descriptor (static config + mailbox data) already arm the GPIOAO_7 path?
   arm2/arm6 in exp-ab.sh are no-ops w.r.t. wake (ir_arm PIN_SEL mux is a real
   CBUS register write and stays meaningful; the SMC part is inert — and now
   known to leave bit 8 of STATUS_REG3 set when arg==1: harmless, cleared at
   next system_off/reset).
3. If EXP-A fails, the remaining levers are BL30-side only: the descriptor
   entry source (mailbox blocks) or the +10 PIN_SEL trichotomy — press-round
   peek diff (already instrumented) is still the arbiter.
