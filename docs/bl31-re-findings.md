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
2. **The fleet boards DO run the vendor BL31 at EL3.** The rouge FIP is a gxlimg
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
(04:2x tick) but in BL31's OWN address space usage; BL30 reads its copies via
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

## 5. NEXT (next tick, board-independent)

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
