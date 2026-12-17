# GXL BL30 firmware RE — wake architecture (entry 2026-12-13 03:5x)

Source blob: `~/build/cache/sources/amlogic-boot-fip/p212/bl30.bin`
md5 `199ff345e27e57e39a6ef20c59babb32`, version string `gxl_v1.1.3221-2cfba69` @0x194.
(Plaintext vendor blob shipped by LibreELEC amlogic-boot-fip for the fleet's own p212 FIP dir —
no FIP decryption needed. Do NOT commit the blob to the GitHub-pushed repo: vendor binary.)

## 0. Headline

**GXL BL30 is a Cortex-M3 firmware (NOT ARC)** running on the AO Cortex-M3, loaded at
0x10000000 (vector table: SP=0x10008400, reset=0x100001b9 Thumb). Disassembled with
capstone 6.0.0a11 ARM/THUMB (`pip install --user --pre capstone`; CS_ARCH_ARC exists but
is irrelevant — the core is M3). RTCU-style task names in strings: TIMERTASK, LOW/HIGH/SECMAILBOX.

## 1. BL30 never touches the VRTC alarm register — the countdown is pure hardware

Exhaustive scan of the whole 38 KB image:
- literal/immediate `0xc81000a8` (alarm reg): **zero occurrences**
- literal `0xc81000a0`/`0xc8100000` (any VRTC base): **zero**
- computed access `ldr/str/mov.w/add.w` with `#0xa8` offset from any base: **zero**

⇒ The alarm countdown at 0xc81000a8 is consumed by the VRTC **hardware block** itself,
gated by the suspend state (consistent with the live board-A probe: register is a static
latch while awake). **This kills the H2 / "BL30-side window/clamp" theory family**,
including reading the vendor `suspend_timeout=6s` as a BL30 alarm gate. The entry rate
(M4 ~8 Hz vs M2 32.768 kHz) and the field width (T1 15-bit) are HARDWARE properties of
the VRTC block — only the empirical V=1024 rung (and further rungs) can pin them.
A future 0003 conversion patch must use the measured HW rate, nothing in BL30 to copy.

AO registers BL30 DOES use (literals): 0xc81000e0/e4/f4/f8 = **AO clock GEN block**
(meson-gx-aoclock base is 0xc81000e0 — suspend path logs `cpu clk suspend rate %d`),
0xc810004c/50 = AO_RTI_GEN_PWR_SLEEP0/CLR0 (power domain ctrl), 0xc8100224 + 0xc810023c
(= AO_SEC_SD_CFG15), CBUS 0xc1104484 (SYS PLL ctrl), 0xc1109940 (inside the CBUS
gpio_intc block, see §4), 0xda100220 (efuse: chip-version checks 0x21/0x22).

## 2. Wake-source arming is DESCRIPTOR-DRIVEN from the AP

Suspend command flow (cmd 6 = "process command 00000006" seen in field logs):
- mailbox handler → suspend fn @0x10005288(r0=reason): logs `bl30 get wakeup sources!`,
  registers a wake descriptor (registration fn @0x1000508c) into control block
  **0x100094a0**: `+0x8`=word0, **`+0xc`= source bitmask**, `+0x10`=entry count,
  `+0x14`= table of entries, stride 0x1c, entry `+0xc`=mask-bit, `+0x20`=AO NVIC IRQ.
- logs `bl30 enter suspend!`, drops clocks/DDR, then SPINS on flag 0x1000d600==1
  (set by the wake IRQ path).

### Method → AO NVIC IRQ map (decoded from the slot-setter functions 0x4ac0–0x4c7c)

| resume method (nibble) | name (pm.h)      | AO M3 IRQ |
|---|---|---|
| 1 CHARGING   | 8  |
| 2 REMOTE (IR)| 9  |
| 3 RTC        | 10 |
| 4 BT         | 11 |
| 5 WIFI       | 42 |
| 6 POWER_KEY  | 45 |
| 7 AUTO/time_out (VRTC alarm) | 46 |
| 8 CEC        | 47 |
| 10 ETH_PHY   | 23 |

IRQ1 dispatcher @0x10004c18 tests the status word bits: bit 0x4→IRQ42 (wifi),
bit 0x100→IRQ45 (**power key**), bit 0x200→IRQ23 (eth), bit 0x80→CBUS 0xc1109940
bit 10 ack + eth path. Resume classifier @0x10004bd0 iterates the registered table,
matches status bits, dispatches {46,47} and {8,9,10,11} groups.

## 3. exit_reg nibble provenance

After wake, the suspend fn reads the classified method from 0x100094a4 and rewrites
**AO_SEC_SD_CFG15 (0xc810023c) bits 31:28** with it (`bic #0xf0000000; orr rX<<28`,
log string `cfg15 %x`). This is exactly the nibble our ko reads as exit_reg —
BL30 writes it per wake, confirming the EXP-D field observation (nibble rewritten per
wake, AUTO=7 for alarm wakes because the alarm fires the time_out/AUTO path IRQ46).

## 4. Consequences for the BUTTON-WAKE goal

1. **The vendor power-key wake is AO IRQ 45 — a dedicated power-key input, NOT general
   AO GPIO.** It is armed only when the AP's wake descriptor sets status bit 0x100.
   Our button sits on GPIOAO_7 (the old IR line) — a different input. EXP-A prior
   DROPS: nothing suggests BL30 watches GPIOAO_7 unconditionally; the RTC/AUTO wake
   works "unconditionally" because the VRTC hardware path (IRQ46/time_out) is the
   always-live one.
2. **ETH_PHY wake proves a GPIO-channel wake path exists**: bit 0x80 handling acks
   CBUS 0xc1109940 bit 10 — inside the gpio_intc block (0xc1109880; Phase-1 map:
   STATUS/CLEAR=word 0x2620, PIN_SEL 0x2621/2 select GPIOAO inputs 13..0, GPIOAO_7=input 7).
   So AO-side wake CAN ride the gpio_intc channel mechanism.
3. **Design lead (replaces blind EXP-A):** the production button-wake recipe is to make
   the Linux suspend path pass a wake descriptor that arms a gpio_intc channel with
   PIN_SEL→GPIOAO_7 (falling edge), and have gxl-ao-wake read the resulting method
   nibble + synthesize KEY_POWER — i.e. EXP-C's AO block inference is superseded by the
   CBUS gpio_intc channel + descriptor route. Next board-side step after the V=1024
   rung: dump what descriptor (if any) the Armbian suspend patch passes (mailbox
   0x1000d600 region is AO RAM — read it via the ko ao_peek while suspended? not
   possible; instead replicate the vendor SMC arg path from Linux: check the Armbian
   pm code for the 0x82000042 call args).
4. BL30 mailbox command block: 0x1000d400 = {cmd, reason}; wake-source control block
   0x100094a0; suspend wait-flag 0x1000d600 — all AO SRAM, readable via our ko's
   ao_peek while AWAKE after a resume (values persist? flag is re-memset per suspend —
   the 0x100094a0 block survives until next memset: next live session can read
   +0xc/+0x10 after a resume to see what the AP actually armed — CHEAP PROOF of §2
   on a live board, no suspend risk!).

## 5. Repro recipe

```
md5: 199ff345e27e57e39a6ef20c59babb32  bl30.bin (p212 dir)
capstone 6.0.0a11, CS_ARCH_ARM | CS_MODE_THUMB, base 0x10000000
key fns: suspend 0x5288 | register-wake-src 0x508c | IRQ1 dispatch 0x4c18
         resume-classify 0x4bd0 | method-slot setter 0x4ab4 | printf 0x5528
         AO-clock/PLL suspend helpers 0x4c84/0x4e2c | doorbell 0x527c
```

## 6. PROBE VERDICT 2026-12-13 04:3x — §4 live-readout route FALSIFIED (negative, HW-proven)

The queued "read wake block 0x100094a0 via ko while awake" probe was run on .104
(gxl-wake-test ko extended with a generic `peek phys count` sysfs attr, md5 186f1998).

- Live fleet DT confirms the reservation: `secmon@10000000` reg = <0x0 0x10000000 0x0
  0x200000> (also in worktree meson-gx.dtsi:41) — a 2 MiB **DRAM** carve-out.
- ioremap read of 0x10000000 x64 + 0x100094a0 x32: succeeds (no SError — it is DRAM,
  safe), content is high-entropy and **static across reads 2 s apart**.
- NOT the bl30.bin vector table (expected 0x10008400 0x100001b9 at +0 if AO IRAM were
  mirrored there).

⇒ The AP-side 0x10000000 is BL31 secure DRAM (staging/heap), NOT an alias of the
AO-M3's private IRAM. The M3 sees its IRAM at 0x100094a0; the AP cannot reach that
memory at all (the address is DRAM in the AP map). The wake control block, mailbox
cmd block (0x1000d400) and suspend wait-flag (0x1000d600) from §4 are all
**AP-unreachable**. No live readout of "what the AP armed" is possible from Linux.

Consequences:
1. The ONLY AP→BL30 wake-arming interface is the SMC command stream (0x82000042
   reason → BL31 → mailbox → BL30 registers its own IRAM state). This *raises*
   the value of EXP-B (does the vendor BL31 in the fleet FIP accept 0x82000042
   and act on reason=6?) — it is the only route, not one of two.
2. exit_reg (0xc810023c) remains the only AP-visible wake forensics channel
   (already proven working — EXP-D).
3. The §3 design lead stands unchanged: gpio_intc-channel descriptor via the SMC
   route; EXP-C's blind AO-block peek at 0xc8109880 stays the only (risky)
   direct-register contingency.

## 7. FULL WAKE-ARMING MECHANISM DECODED (entry 2026-12-13 04:5x→05:1x)

Mailbox command handler @0x1000272c (entry: reads cmd word @0xda83c42c;
cmd = bits[7:0], subfield = bits[22:20]; arg blocks 0xd9013a00 / 0xd9013800
written by BL31 from SMC args). Dispatch: 0xc1/0xc2 = BL30-RAM read/write
primitives (0x16b0/0x177c), 0xc3 = 0x30f0 (wake-source transfer), 8 =
"system cmd %d" (byte 0 → enqueue SUSPEND into ring @0x10009290, byte 1 →
reboot path), 4/0xc0/0xc6/0xf0-0xf2 = misc.

**CORRECTION to §2: the "6" in "process command 00000006" is the SUSPEND CMD
CODE, not the wake reason.** The suspend fn @0x5288(r0=reason) writes
{[0x1000d400]=6, [0x1000d404]=reason} itself; the reason rides as the fn arg.

Descriptor block (BL30 IRAM 0x1000d600, filled by BL31 via mailbox cmd 0xc3):
word0 = wait-flag (BL30: -1 armed → BL31 clears at real suspend → wake path
sets 1), word1 +0x1000d604 = SOURCE BITMASK, +0x1000d608 = entry count,
entries @+0xc stride 0x1c: +4 mode, +8 selector, +0x14 AO-IRQ, +0x18 edge.
Registration fn 0x508c copies it to ctrl block 0x100094a0, then per matching
entry dispatches via 0x5078:
* selector==0 → **0x4fb4 = gpio_intc CHANNEL arming**: guard `irq-8 <= 3` ⇒
  **AO NVIC IRQ 8..11 = CBUS gpio_intc channels 0..3** — the SAME block
  mainline irq-meson-gpio drives (EDGE_POL @0xc1109880: bit ch = edge,
  bit ch+8 = falling; mainline also requires BIT(31) unlock). r2=2 sets
  edge+falling. **BL30 NEVER writes PIN_SEL (0xc1109884, 8 bits/ch) — the
  vendor kernel muxes PIN_SEL at boot.**
* selector!=0 → 0x4f10 = AO secure wake enable (0xc8100084) for IRQ 46/47.
Fixed bitmask branches in 0x508c: bit 0x4→NVIC 42 (wifi), bit 0x100→NVIC 45
(power key), bit 0x200→NVIC 23 (eth), bit 0x80→CBUS 0xc1109940 bit10 ack.

Wake IRQ handlers (vector table, all stubs → slot setter 0x4ab4 writes
`irq` to 0x1000d380[method]): IRQ8→1 CHARGING, **IRQ9→2 REMOTE**, IRQ10→3 RTC,
IRQ11→4 BT, IRQ23→10 ETH, IRQ42→5 WIFI, IRQ45→6 POWER_KEY, IRQ46→7 AUTO,
IRQ47→8 CEC. Classifier 0x4bd0 NVIC-disables {8..11,46,47} after wake; the
method lands in 0x100094a4 → exit_reg nibble (§3).

**EXP-C IS DEAD**: literal scan shows BL30 touches ONLY the CBUS block
(0xc1109880/884/88c, 0xc1109940) — the inferred AO mirror 0xc8109880 is never
referenced anywhere in the image. GPIO wake rides CBUS gpio_intc channels.

**NEW LEADING HYPOTHESIS H-IR (button wake via REMOTE channel):**
REMOTE(2) ↔ IRQ9 ↔ channel 1 — and GPIOAO_7 IS the vendor IR line (input 7).
If BL31 maps SMC reason=2 to the REMOTE descriptor bit/entry, BL30 arms
channel 1 for wake and our button on GPIOAO_7 wakes the box. Two gaps found
and closed this entry:
1. Mainline gave our button channel 0 (find_first_zero_bit), so channel 1's
   PIN_SEL still muxes input 0 → ko gained `ir_arm` attr: muxes ch1←input 7
   + EDGE_POL ch1 edge/falling + BIT(31) unlock (idempotent with BL30's own
   write). New ko md5 **ffc8fc9d5b83e161b2fcb91e8bbc3600** (supersedes
   186f1998; first-boot.sh ledger + artifacts/ updated; deployed + attr
   verified live on board-A).
2. `exp-ab.sh` now supports `arm2` (ir_arm + SMC reason=2); verdict nibble 2
   = REMOTE wake (6 = POWER_KEY pad, 7 = backstop).
IRQ45 (arm6 path) is a DEDICATED power-key input, not a GPIO channel — likely
the SoC PWR_ON pad; arm6 stays as the second press-round variant.

REMAINING UNKNOWN (encrypted): bl31.img (magic 0x12348765, Amlogic-encrypted)
holds the SMC→mailbox/descriptor translation — whether reason=2/6 actually
produce the REMOTE/POWER_KEY descriptor is the last unverified link and is
exactly what EXP-B arm2/arm6 press rounds test empirically.

Repro addendum: key fns — mailbox handler 0x272c | slot-setter 0x4ab4 |
channel-arm 0x4fb4 | AO-wake-arm 0x4f10 | entry-dispatch 0x5078 |
suspend 0x5288 | register 0x508c. Sweep tool: scripts/bl30-dis.py
(strings|xref|func|nvic|imm|sweep; NOTE robust-sweep required — capstone's
generator stops at the first bad encoding, fixed this entry).

## §8 — Arm function FULLY decoded: BL30 DOES write PIN_SEL (§7 correction), 2026-12-13 05:4x

The §7 claim "BL30 never writes PIN_SEL" was a literal-xref artifact: the arm fn
0x4fb4 derives the PIN_SEL pointer by `subs r2, #8` from the EDGE_POL literal
(0xc110988c → 0xc1109884), invisible to the literal sweep. Full decode of
`arm(r0=AO-IRQ, r1=pin, r2=mode)` (entry-dispatch 0x5078 passes
{+4 pin, +8 flag, +0x14 AO-IRQ, +0x18 mode}; flag≠0 routes to 0x4f10 = the
AO-side 0xc8100084 path used by IRQ 46/47, not gpio_intc):

- ch = irq-8, valid 0..3 (IRQ8..11 = CBUS gpio_intc channels 0..3 — §7 stands).
- EDGE_POL (0xc1109880) per mode: 0 = bic BIT(ch); 1 = bic BIT(ch) & bic BIT(ch+8);
  2 = orr BIT(ch) & orr BIT(ch+8); 3 = orr BIT(ch) & bic BIT(ch+8).
  Per the VENDOR register map (aml 4.9 irq-meson-gpio.c): BIT(ch)=edge mode,
  BIT(8+ch)=BOTH-EDGE enable, BIT(16+ch)=polarity-low. So mode 2 = "edge, both
  edges" — wake on any transition. (The ko ir_arm comment called BIT(ch+8)
  "falling" — mislabel, harmless: both-edge ⊇ falling.)
- PIN_SEL0 (0xc1109884): ORs (pin+10) << 8*ch. The +10 offset is unexplained:
  mainline semantics prove PIN_SEL value 7 = GPIOAO_7 (Phase-0 event chain,
  live reg readback), so a descriptor carrying pin=7 would OR 0x11 into the
  field → 0x7|0x11 = 0x17 = 23 = WRONG input. Either BL31's descriptor stores
  pin-10 (or 0 for REMOTE), or the OR lands as a clobber. UNRESOLVED by static
  RE (bl31 encrypted) → exp-ab.sh now peeks 0xc1109880 x4 PRE-SUSPEND and
  POST-RESUME: the diff is exactly what BL30 wrote; a PIN_SEL0 ch1-field change
  away from 0x07 = clobber confirmed (fix = keep ir_arm re-write at
  PM_SUSPEND_PREPARE... note BL30 runs AFTER that, at suspend entry — if
  clobbered, the only AP-side counter is impossible; verdict first).
- +0xc (0xc110988c, unused by mainline AND vendor driver): ORs 7 << 4*ch —
  likely the HW debounce filter ([3n]*125ns per S905X guide note). Currently 0.

LIVE HARDWARE FACTS (board-A, 2026-12-13 05:4x, ko 2aaadbb9 peek/poke):
- Mainline button allocation: CHANNEL 1 (not ch0 as earlier assumed):
  PIN_SEL0=0x0000073a (ch1←7; ch0=58 = boot leftover, no holder — only
  irq32/meson-gpio-irqchip in /proc/interrupts), EDGE_POL=0x00020002
  (BIT(1)|BIT(17) = edge+falling, meson8 pol_low_offset=16 ✓).
  ⇒ BL30's REMOTE channel (ch1) is ALREADY the button's channel on board-A —
  ir_arm is a no-op there; may differ on other benches (allocation is
  probe-order dependent), ir_arm covers that case.
- Runtime writability: PIN_SEL + EDGE_POL writable via ko ioremap (bit2 test
  landed + restored). EDGE_POL bit9 (both-edge ch1) and bit31 writes are
  MASKED by HW (readback unchanged) — bit9 likely ignored while polarity-low
  bit17 is set; bit31 is an a1-era unlock, no-op on GX. ⇒ ir_arm's
  both-edge/unlock bits never land; effective state stays edge+falling =
  press-only wake. Fine for the button; BL30's own mode-2 write hits the
  same mask, so its effective arm = edge+falling too (bit17 persists).
- ko md5 2aaadbb9ac945ada8a316d1ac3d6824a (adds generic `poke <phys> <val>`
  attr; supersedes ffc8fc9d; ledger + artifacts/ updated; live on board-A+board-D-wifi).

## §9 — Registration path CLOSED statically; +10 mystery refined to 3 press-round branches (2026-12-13 06:0x entry)

New tool: `scripts/bl30-callers.py <hexaddr> [ctx]` — finds `bl` call sites with
arg-setup context (Thumb LSB masked). Full decode of registration fn 0x508c + entry
loop (called from suspend fn 0x5288 @0x52ee with r8 = descriptor ptr):

- Method-slot array 0x1000d380[8] is cleared to -1 at registration start.
- Descriptor layout (BL31-filled): {+0: flag→ctrl+8, +4: SOURCE BITMASK→ctrl+0xc,
  +8: entry count→ctrl+0x10, entries from +0xc, stride 0x1c}. Entry: {+0: source-bit
  (matched against bitmask: `ldr r2,[entry]; tst r2,[ctrl+0xc]`), +4: pin, +8: selector,
  +0x14: AO-IRQ, +0x18: mode}.
- Fixed bitmask branches AFTER the entry loop: 0x80→CBUS 0xc1109940 bit10-clear +
  NVIC-en, 0x4→NVIC 42 (wifi), 0x100→NVIC 45 (power key), 0x200→NVIC 23 via 0x808
  (eth). **NO fixed branch for REMOTE** — REMOTE wake is 100% entry-descriptor-driven.
- Arm fn 0x4fb4 tail-calls 0x10000790 = NVIC_EnableIRQ (writes 1<<(irq&31) to AO-M3
  NVIC ISER @0x38003840) — but ONLY on the valid-ch path; guard fail (ch>3) returns
  with NO NVIC enable. So a REMOTE arm that reaches 0x4fb4 with ch=1 self-enables IRQ9.

Two corroborations that reshape §7:
1. **Vendor stock DT audit (all 6 extracted DTBs): ZERO nodes reference gpio_intc
   (phandle 0xb2) in `interrupts`.** §7's "the vendor kernel muxes PIN_SEL at boot"
   is WRONG — the vendor kernel never touches gpio_intc (remote = AO IR block
   rc@c8100580 via GIC SPI 196; power key = gpio_keypad polling). PIN_SEL is
   therefore BL30-write-only territory on stock Android.
2. **Field 7 = GPIOAO_7 is EMPIRICALLY PROVEN on board-A** (this entry): debug/gpio shows
   gpiochip0 = aobus-banks (11 GPIOs, c8100000.bus:pinctrl@14) — so the Phase-0
   `gpioset -c gpiochip0 7` injection WAS the GPIOAO_7 pad; with live PIN_SEL0 ch1
   field = 0x07 the edge fired irq32. Mainline hwirq→field is raw (driver line 246:
   `hwirq << REG_PIN_SEL_SHIFT`), so field 7 = GPIOAO_7 on this silicon.

⇒ The +10 sharpens into a hard trichotomy for the press round (arm2 on board-A, where
ch1←7 is already our button):
- (a) BL31's REMOTE entry has selector≠0 → routes to 0x4f10 AO-secure path, NO
      gpio_intc write: peek diff empty, wake iff NVIC9 fed by the AO IR block's own
      line (pad-independent) — button wake via arm2 would NOT fire on a bare jumper.
- (b) entry selector==0 with pin such that (pin+10) ORs cleanly into 0x07 → only
      pin∈{0..7} subsets work; pin=0 → OR 0x0a → field 0x0f = CLOBBER off GPIOAO_7
      (press then does nothing, peek shows the write).
- (c) entry selector==0, pin pre-offset by BL31 (e.g. stores -3 mod 256 = 253 →
      253+10 = 263&0xff = 7 ✓ idempotent) → wake + clean peek diff. No static way
      to distinguish; bl31.img encrypted (magic 0x12348765).

Verdict key for press-battery arm2 round (extends §8): nibble=2 + wake = WIN;
nibble≠2 + PIN_SEL0 delta = branch (b) clobber (fix: none AP-side — switch to arm6);
nibble≠2 + no delta = branch (a) or SMC-dead (distinguish via arm6 round).

## §10 — Mailbox-entry trace COMPLETE: the descriptor is NEVER written by anyone (2026-12-13 07:1x entry)

The §6.5 open question ("what fills the descriptor between memset and registration?")
is now CLOSED with a hard negative, via three converging scans:

1. **BL30 exhaustive literal scan** (new tool `scripts/bl30-lit-scan.py` — finds EVERY
   pc-relative load resolving to a target VALUE, incl. the `ldr.w` forms bl30-dis.py
   xref missed): the ONLY code sites referencing 0x1000d600/d604 are inside the suspend
   fn itself (0x528e memset, 0x52ce wait-spin, 0x5336 wake-spin, 0x5356 bitmask read).
   No other function in the entire BL30 image touches the descriptor block.
   (Side-fix: the 0x52ce spin target IS 0x1000d600 — literal pool at 0x5454; §6.5 stands.)
2. **BL31 mailbox primitive wrappers fully decoded** (region 0x10100e40-0x10101390):
   - cmd 0xc1 wrapper @0x10100ff4 = BL30-RAM WRITE (pushes ≤0x1fc-byte buffer via arg
     block, cmd |= subfield<<20). **ZERO callers, ZERO pointer refs in the whole image.**
   - cmd 0xc2 wrapper @0x10101090 = BL30-RAM READ (8 callers — all state polls:
     {0,1}, {0x78,8}, {0x24,0xc} offsets; none near the suspend path).
   - cmd 0xc3 wrapper @0x10101190 = the wake-source transfer to 0x100092d0 (4 words).
     **ZERO callers** — the vendor "push wake sources" path is dead code in the fleet BL31.
   - BL31 SYSTEM_SUSPEND handler @0x1010074c decoded end-to-end: RMW AO 0xda10001c,
     send system-cmd 0 (mailbox cmd 8 byte0 → BL30 ring), per-CPU SCPI flag write
     0xd9013f00+16·core (fn 0x1010066c), WFI. Nothing else — no descriptor, no flag clear.
3. **NVIC census**: NVIC_EnableIRQ(0x10000790) call sites = init enables {32,33,34,49,52}
   + suspend-tail IRQ2 + resume re-arms {42,45,23} + the §7 arm fn. **IRQ9 (REMOTE/ch1)
     is NEVER enabled except via descriptor-driven 0x4fb4** — which never runs for REMOTE
     because the entry loop sees count=0/bitmask=0.

**VERDICT: at registration time the descriptor is all zeros on every fleet suspend.**
BL30 arms NOTHING from it; the §9 trichotomy collapses to a fourth branch (d):
no REMOTE entry exists at all. The +10 PIN_SEL mystery is moot for the SMC story
(and the arm2/arm6 rounds' SMC component was already known inert from bl31 §6).

**How RTC wake still works with a zero descriptor** (consistency check): the VRTC
countdown is pure hardware (BL30 never touches 0xa8 — §5); its expiry is the AO
AUTO event that drives the resume path regardless of NVIC9/45 state — matches every
field observation (only-RTC-wakes, exit_reg nibble 7 = AUTO on 3/3 EXP-D runs).

**Button-wake consequence (major, pre-press-round prediction):**
- Press round arm0 (pure EXP-A) is predicted **DARK**: GPIOAO_7 edge sets gpio_intc
  ch1 STATUS (PIN_SEL/EDGE_POL are mainline-armed and AO-powered) but AO NVIC9 is
  disabled → BL30 never sees it. The one surviving crack is a HARD-WIRED gpio_intc
  wake line into the AO power block (the §7 fixed-branch 0x80→0xc1109940-bit10 ack
  hints one exists — a latched wake REQUEST that needs no NVIC). Static RE cannot
  settle HW wiring; the press round remains the arbiter, now with a sharp prediction.
- If DARK as predicted, the ONLY remaining button-wake path is **patching BL30
  itself**: bl30.bin is plaintext in the FIP and the fleet already repacks boot0 via
  gxlimg — a minimal patch is NVIC_EnableIRQ(9) + EDGE_POL/PIN_SEL ch1 arm injected
  at suspend entry (arm fn 0x4fb4(9,7,3) already exists in-image; call-site stub
  space: the suspend fn has a nop at 0x5452 + literal-pool repurposing). This is a
  NEW SCOPE decision for the user — firmware surgery on the boot chain.

## §11 LIVE READOUT ADDENDUM (2026-12-13 07:4x, board-A awake, ko 2aaadbb9 `peek`)

Baselines captured for the press-round forensics (exp-ab.sh peek windows widened
to match — kit change this entry):

- `0xc1109880 x32` (0x880..0x8fc): EDGE_POL=0x00020002 (ch1 edge+falling),
  PIN_SEL0=0x0000073a (ch1←input7) — button config re-confirmed live.
  Words +0x50 (0xc11098d0=0x03245dc0 static-ish) and +0x58 (0xc11098d8) DRIFT
  between reads (0x0d6b7530→0x19557530→0x1c977530 over ~40 min): low-16 half is
  a constant (0x7530=30000 = reload), high-16 increments ⇒ free-running timer
  counter, NOT gpio_intc state.
- `0xc1109900 x24` (0x900..0x95c): **0xc1109940 = 0x000f310c (bit10 = 0), static**
  across reads — the awake baseline of the §7/§10 wake-handshake register.
  Neighbor 0xc1109948 also drifts (0x008903e8→0x006603e8→0x011603e8; low-16
  0x03e8=1000 constant) ⇒ same timer-counter class.

**Block-boundary correction:** mainline DT claims gpio_intc as `reg=<0x9880 0x10>`
(meson-gx.dtsi:314) — the block proper ends at 0xc110988f. Everything at
0xc11098c0..0xc110995c belongs to adjacent CBUS peripherals (timers/PWM by
signature). So "0xc1109940 = gpio_intc+0xc0" (§7 wording) must be read as
**CBUS→AO wake-handshake register in the CBUS timer area**, not an intc status
reg. The registration-fn fixed branch 0x80 clearing its bit10 is then a
cross-block ack — consistent with a hard-wired wake request line existing at the
power-block level (independent of the intc's GIC routing). Press-round verdict
key unchanged: POST-RESUME 0xc1109940 != 0x000f310c ⇒ line real; == baseline and
board woke ⇒ woke via something else; DARK ⇒ NVIC9 story holds, BL30-patch scope.

**Domain-power free probe:** the drifting timer words are now inside the exp-ab.sh
PRE/POST windows — frozen across suspend ⇒ that CBUS region loses power in deep
suspend (then a latched in-CBUS status is impossible and the wake line must be a
dedicated AO sampler); still drifting on resume ⇒ CBUS stays powered.

**Injection reliability re-proven** (board-A): `timeout 2 gpioset -c gpiochip0 7=0`
→ irq32 +1 per press (4→5, late-check stable). The apparent "no increment" in an
earlier probe was a read-latency artifact (count landed between probes), plus the
known ambient-IR caveat (line is the old IR input — a stray +1 with no press is
possible; sample quietness before rounds, per 23:2x entry rule).

## §12 FLEET BLOB RE-ANCHOR + PATCH TOOLING (2026-12-13 08:1x entry) — read this before trusting any §5-§10 address

**The §5-§10 RE was done against the WRONG BL30.** The LibreELEC p212 `bl30.bin`
(plaintext, 38788 B, `gxl_v1.1.3221-2cfba69`) is NOT what the fleet boots: the factory
`backup_boot0.bin` FIP carries `bl30.enc` = AMLC-ENCRYPTED container (30208 B, payload
29696 B) which decrypts (`gxlimg -t bl3x -d`) to `gxl_v1.1.3103-923400455-dirty` —
an older generation, vector SP 0x10006a70 (p212: 0x10008400). The 04:0x entry's
"p212 = the fleet's own FIP source" claim holds for the ARMBIAN REPACK pipeline inputs
only in spirit — the actual fleet BL30 is the encrypted 3103 blob.

**All structural conclusions RE-VERIFIED on the fleet blob (addresses differ, semantics identical):**

| item | p212 (§5-§10) | FLEET 3103 |
|---|---|---|
| suspend fn | 0x10005288 | **0x10003d9c** |
| descriptor block | 0x1000d600 | 0x1000d600 (same) |
| mailbox cmd block | 0x1000d400 | 0x1000d400 (same) |
| wake-slot block | — | **0x1000d380**: fn 0x3734 stores irq at +4*method |
| registration fn | 0x508c | **0x3cf4** (copies descriptor to working blk 0x100070c0, per-entry loop, bit-0x80 ack of 0xc1109940 — §7 branch CONFIRMED) |
| arm fn | 0x4fb4 | **0x3c10** (irq 8..11→ch 0..3; PIN_SEL0 = 8 BITS/ch ← pin+10; +0xc FILTER = 7<<4ch; EDGE_POL mode map: 0=clear both(level), 2=BIT(ch)|BIT(ch+8) = edge+falling = live mainline value 0x20002) |
| NVIC_EnableIRQ | 0x790 | **0x100006c0** (ISER literal 0x380038a0) |
| exit_reg rewrite | §7 | 0x3e60-0x3e7e: reads 0xc810023c, bic 0xf0000000, orr method<<28 ✓ |
| §10 lit-scan | only suspend fn touches d600 | re-ran on fleet blob: SAME (3 sites, all in suspend fn) |

**NEW — the wake path for our button EXISTS in the fleet blob (vector table):**
IRQ8/9/10/11 have real handlers 0x37d5/0x37f1/0x380d/0x3829 (others = default 0x16f).
IRQ9 stub → prologue 0x1000084c → trampoline 0x37e8 = `movs r0,#9; movs r1,#2; b 0x3734`
→ stores 9 at 0x1000d380+8 (method slot 2 = REMOTE). IRQ10 → (0xa, 3=RTC) — §7 method
map field-confirmed. The IRQ prologue 0x1000084c bumps a per-IRQ counter and, when a
suspend-in-progress flag (base 0x10006178 +0xc84) is set, captures xPSR/EXC_RETURN —
i.e. the handler design EXPECTS IRQs to break the suspend loop. Only missing link
stays: NVIC IRQ9 never enabled (§10 census holds for fleet: init enables are elsewhere).

**PATCH TOOLING DELIVERED: `scripts/bl30-patch.py`** (host-side only, NOT approved for
any board write). Redirects the suspend fn's `bl REG_FN` @0x10003de2 through a code cave
in the 5624-B zero pad @0x10005d60 that runs the original registration then
`NVIC_EnableIRQ(9)`. Two modes: `nvic9` (14 B cave, relies on mainline's boot-time
PIN_SEL/EDGE_POL surviving suspend) and `full` (60 B cave, also re-writes EDGE_POL=0x20002,
PIN_SEL0=0x73a, FILTER=0x70 first — for the CBUS-loses-power case the press round's
drifting-counter probe will detect). Safety gates: callsite must decode to REG_FN,
NVIC prologue must match, cave must be zero. All Thumb encodings empirically verified
against capstone (BL.W J2 = bit11; LDR/STR T1 = 0x6800|(Rn<<3)|Rt; LDR-lit Align4(pc+4));
encoder self-test reproduces the original callsite bytes bit-exact.

**REPACK PIPELINE PROVEN end-to-end (host only):**
`gxlimg -t bl3x -c bl30-patched.bin bl30-patched.enc` (30208 B = original size) →
`gxlimg -t fip --bl2 bl2.sign --bl30 patched.enc --bl301 --bl31 --bl33 fip-button.bin`
(237568 B = original size) → re-extract: bl2/bl301/bl31/bl33 byte-IDENTICAL, bl30.enc
decrypts to the patched blob (md5 round-trip ✓) → `boot0-button.bin` = factory boot0
with FIP overwritten at block 1, @AML magic at 0x210 byte-identical to factory.
Artifacts (vendor blobs, NOT in git): `~/re-blobs/gxl-bl30/` + MD5SUMS
(bl30-fleet.bin 723c903b, nvic9 8257c859, full a2a267c1, boot0-button d5bf57a6).

**Residual risks before ANY hardware application (my decision still pending):**
1. Writer of the wake-handshake [0x1000d600]=1 that exits the suspend spin is still
   unidentified (not BL30 code per lit-scan — likely BL31 mailbox/SCPI side or AO HW);
   the patch enables the IRQ but the full wake sequence needs a boot test.
2. BL30 runs before u-boot: a bad patch = fully dark board, recovery = reflash boot0
   from SD/UART (proven pipeline exists, board-C has UART).
3. The press round (arm0) is still FIRST: if the hard-wired gpio_intc→AO line exists
   (0xc1109940 bit10 ack hint), no patch is needed at all.

## §13 SUSPEND-FN FULL DECODE + HANDSHAKE-WRITER ELIMINATION (2026-12-13 08:3x entry)

Closes §12 residual-risk-1 (writer of [0x1000d600]=1) by exhaustive elimination,
and corrects the §12 patch-surface claim. All addresses FLEET blob (bl30-fleet.bin).

### Fleet suspend fn 0x10003d9c, end-to-end (strings + every callee decoded)

Entry (logs "bl30 get wakeup sources!"): working(0x100070c0)+4=1 (suspend-in-progress
for the IRQ epilogue); wake-slot sentinel d380[0]=-1; STATUS d400=6 + d404=arg
(BL30->AP status: 6=suspending); d600=-1; SCPI-channel-7 op (0x3d90 -> 0x100009ac,
buffer 0x20000000 = M3 SRAM).
SPIN 1: wait d600==0  (AP handoff ack). Then NVIC-op(7), atomic xchg0 (0x36d4),
d400=0, REGISTRATION 0x3cf4(&d600) [fleet: descriptor all-zero, see §10].
Logs "bl30 enter suspend!"; NVIC-op(2) = enable IRQ2 = SCPI doorbell (vector
0x3f29 -> 0x40a0 -> channel-8 op; mailbox IRQs 32/33/34 per §10 census).
DEEP BLOCK: 0x370c(0): CBUS 0xc883c174 &= ~0x300 (A53 reset hold); 0x3938:
0xc883c19c=0, 0xc81000e4 &= ~2, 0xc1104484 clk mask, 0xc81000e0 |= 0x10,
0xc81000f4 bits[18:23] clear, **0xc81000f8 |= 0x1f (AO wake-source ENABLE, 5 bits —
undocumented anywhere: THE patch target for a GPIO wake, see correction below)**;
[§14 CORRECTION: both f4/f8 claims WRONG — datasheet-identified as A53 RAM
power-down (f4 |= l2_mem_pd[17:0] via mvn pair, f8 |= 0x1f = cpu0_mem_pd[3:0]+
cssys_mem_pd); NOT wake-enable, NOT the patch target. See §14.]
0x2e38 -> 0x320c DDR self-refresh entry (WFE @0x355a inside DDR-PHY seq);
0x3a80(0): save SMPCTRL 0xc883c040..4c -> working+0xd8, clear bit30 = cluster down.
RESUME HANDSHAKE: d400=1 ("suspended"), d404=arg, d600=-1, chan-7 op,
SPIN 2: wait d600==1  <- the wake ack. Then: d400=0; working+8 = *d604 (method);
0x383c resume re-arm (iterates saved descriptor entries stride 0x1c re-enabling
NVIC {0x2e,0x2f,8..11} — fleet: zero entries = no-op; 0x36ec(0) saves+clears
PIN_SEL 0xc1109884; bit-0x80 branch clears 0xc1109940 bit10 — descriptor-gated,
NEVER runs on fleet); working+4=0; 0x3a80(1) cluster up (|=0x60000000); 0x2e34;
0x370c(1) A53 reset release (|=0x100); 0x2158; **exit_reg stamp:
0xc810023c = (v & ~0xf0000000) | (*d604 & 0xf)<<28** (EXP-D mechanism, complete);
STATUS_REG3 sticky cleanup when bit8 set; wait 0xda10025c bit0 up to 5000 ms
("a53 restart fail" on timeout); return 2.

Wake-slot store map (0x3734: d380[4*method]=irq): IRQ1->(1,0) IRQ8->(8,1)
IRQ9->(9,2 REMOTE) IRQ10->(0xa,3 RTC) IRQ11->(0xb,4 BT) 42->(42,5 WIFI)
46->(46,7 AUTO) 47->(47,8 CEC). IRQ prologue 0x1000084c bumps per-IRQ counters
(0x10006178+0xbac+4n) and captures EXC_RETURN/sp (+0xc88/+0xc8c) when the
suspend flag is set; epilogue 0x10000b48 returns to the captured context via
0x10000a18 once working+4==0 (post-resume unwind path).

### Handshake writer: ELIMINATION COMPLETE => AO wake sequencer (HW/ROM)

* BL30: range scan 0x1000d000-d800 with context (catches computed `adds`, the
  pattern the suspend fn itself uses: d380+0x80=d400): only 5 literal sites —
  d380 x2 (store fn 0x3734 + suspend entry), d600 x3 (suspend fn). Store fn
  reaches at most d380+40. NO other writer.
* BL31: ZERO refs to the range — NEW tool scripts/bl31-const-scan.py
  (mov/movk/adrp constant tracking + reg+reg addressing). The earlier adrp-only
  scan was BLIND: BL31 builds addresses with `mov xN,#lo16; movk xN,#hi16,lsl16`
  (proven: 0x10100680-84 builds 0xd9013f00, stored via `str x1,[x0,x2]`).
  New scanner SANITY-PASSES: finds the known per-CPU SCPI flag writes
  (0x1010088c, 0x10100c50, 0x10100c9c).
* AP: cannot observe or write the block — live re-peek on board-A (ko 2aaadbb9):
  d380/d400/d600 read high-entropy BL31-DRAM garbage => M3 view of 0x1000xxxx is
  M3-private RAM (re-confirms 04:2x). AP writes would need mailbox cmd 0xc1
  (handler 0x205a = generic RAM-write primitive, dst from arg block) — impossible
  during spin 2 (cluster powered down at 0x3e0e, released only at 0x3e56).
* Timing proof: the exit_reg stamp runs microseconds after cluster-on, long
  before the AP can execute anything => d604 was already written when spin 2
  released. Fleet AP never writes the descriptor (d604=0 at registration), yet
  EXP-D observed nibble 7 => the wake ack + method come from the AO side.
* Slot-driven classification RULED OUT: an RTC-alarm wake via IRQ10 would stamp
  3 (slot[3]); observed 7 (AUTO) 3/3 => classification is AO-native, the wake
  slots have NO consumer in fleet-reachable code (BL30 scan + BL31 scan negative).

### CORRECTION to §12: "only NVIC9-enable missing" is WRONG

Enabling NVIC9 makes the IRQ9 handler store slot[2]=9 — a slot nobody reads —
and does NOT release spin 2 (only the AO sequencer restores DDR/clocks and writes
d600=1/d604=method). So bl30-patch.py nvic9/full modes as designed are INSUFFICIENT
in the no-hard-wired-line case (benign: RTC wake still works; the handler is a
no-op for the flow). Corrected patch surface if the press round comes back DARK:
arm the GPIO at the AO sequencer itself — candidate = set the gpio wake bit in
0xc81000f8 (deep block writes |= 0x1f for the 5 native sources; bit identities
unknown, sweep is a bench-only experiment with a known-good boot0 fallback).
The 0xc1109940 bit10 ack (registration + resume paths) remains the hint that a
gpio_intc->AO line exists at the sequencer level — press round arm0 is still the
first gate and now has a sharper instrument: the PRE/POST 0xc1109940 diff.

### Patched-blob static verification (both modes)

Byte diff vs fleet original: EXACTLY the 3-B redirect at 0x10003de2 (bl 0x3cf4 ->
bl 0x10005d60) + cave at 0x10005d60 (nvic9: 14 B = push/bl REG/bl NVIC_Enable(9)/pop;
full: 60 B = EDGE_POL 0xc1109880=0x20002, PIN_SEL0 0xc1109884=0x73a, FILTER
0xc110988c=0x70 writes + same tail; literal pool verified). No other byte differs.
NOTE: per §13 correction these blobs are NOT the final patch form — keep as tooling
proof only until the press round verdict.

Tool fixes this entry: bl30-callers.py took the p212 blob path as argv[1] by hardcode
— now `<blob|p212> <hexaddr>` (same wrong-blob-silent class as §12).

## §14 0xc81000f8 IDENTIFIED: A53 RAM POWER-DOWN, NOT WAKE-ENABLE (2026-12-13 09:1x entry)

**Evidence: S905X (GXBB) datasheet Rev 0.2, §III.17.5 "Power/Isolation/Memory Power
Down Register Summary"** (public mirror scs.stanford.edu/~zyedidia/docs/amlogic/s905x.pdf,
pp. 46+49; vendor-proprietary, not committed). Meson8 S805 datasheet (dn.odroid.com)
shows the same 0xc81000f8 in its RAM-Power-Down section — offset stable across gens.

| reg | datasheet name | fields |
|---|---|---|
| 0xc81000e0 | AO_RTI_PWR_SYS_CPU_CNTL0 (A53 Isolation) | cpu[3:0] clamp, a53mp_isolate_n[4], CTRL_MODE[23:16] |
| 0xc81000e4 | AO_RTI_PWR_SYS_CPU_CNTL1 (A53 Power) | cpuN_sleep pairs |
| 0xc81000f4 | AO_RTI_PWR_SYS_CPU_MEM_PD0 | l2_mem_pd[17:0], cpu3[23:20], cpu2[27:24], cpu1[31:28] |
| 0xc81000f8 | AO_RTI_PWR_SYS_CPU_MEM_PD1 | **cpu0_mem_pd[3:0], cssys_mem_pd[4]** (1 = powered down) |

Fleet blob lit-scan: these four appear in EXACTLY two code regions — deep block 0x10003938
(suspend side) and 0x100038c8 (resume side). Disasm: deep block does `f4 |= 0x3FFFF`
(mvn pair = l2_mem_pd[17:0] SET), `f8 |= 0x1f` (cpu0 RAM + cssys SET), `e4 &= ~2`,
`e0 |= 0x10`, CBUS clk mask — the standard A53 cluster RAM power-down; resume block
clears f4[17:0]/f8[4:0] = power-up. Immediates match datasheet field widths bit-exact.

**Corrections:** §13's "0xc81000f8 |= 0x1f = AO wake-source ENABLE / THE patch target"
is DEAD — no gpio wake bit exists there, the IF-DARK bench sweep on 0xf8 is moot.
§13's "f4 bits[18:23] clear" was also wrong (bits[17:0] SET). §1's "0xc81000e0/e4/f4/f8 =
AO clock GEN block" mislabel: mainline gxbb-aoclk lives in sysctrl_AO@0xc8100000 with
offsets 0x0c..0x98 only — no mainline driver claims the PWR_SYS block at all.

## §14b spin2 interruptibility + full vector table (same entry)

- spin2 @0x10003e24 is a pure busy loop (`ldr/cmp/bne`, no WFI/WFE) — the M3 services
  NVIC IRQs during the suspend spin.
- IRQ epilogue 0x10000b48: the unwind tail-jump (0x10000a18) is gated on `working+4==0`;
  the suspend fn clears that only at 0x10003e4a, AFTER spin2 broke ⇒ an IRQ during spin2
  stores its slot and returns normally — **§13's "NVIC9-enable alone insufficient"
  verdict is now statically CONFIRMED, not just inferred.**
- Full vector table mapped (IRQ n @ 0x40+4n, absolute Thumb ptrs; earlier "garbage"
  reading was a BASE-relative parse bug): IRQ8→0x37d4, IRQ9→0x37f0, IRQ10→0x380c,
  IRQ11→0x3828, IRQ42→0x3764, IRQ45→0x37b8, IRQ46→0x3780, IRQ47→0x379c. All stubs
  share the shape `prologue(0x84c) → store(irq,method)(0x3734) → epilogue(0xb48)`.

## §14c seqemu — the corrected IF-DARK patch (implemented + statically verified)

Since the post-spin2 resume path performs the FULL restore itself (d604 read →
0x383c re-arm → cluster up 0x3a80(1) → DDR exit 0x2e34 → A53 release 0x370c(1) →
exit_reg stamp), the patch does not need the AO sequencer at all: **the IRQ9 handler
can write the wake-ack itself.** `bl30-patch.py --mode seqemu`:
1. entry cave = full mode (ch1 PIN_SEL/EDGE_POL/FILTER arm + registration + NVIC9 enable);
2. vector[9] redirected to a 32-B handler cave: `if (*d600==0) { *d604=2 (REMOTE);
   *d600=1; }` then exception-return (pop {pc} with EXC_RETURN). The d600==0 guard
   closes the early-press race (press during deep block, before the suspend fn stamps
   d600=0 at 0x10003e18): handler no-ops, press lost, no stale ack clobbers the handshake.

Verification this entry: encoders capstone-self-tested (self-test caught a real bug:
BNE T1 base is 0xD100 (cond=0001), first cut used 0xD900=LS — caught before any blob
was trusted); blob built md5 5487f75d; gxlimg encrypt→FIP→re-extract→decrypt
round-trip byte-EXACT, bl2/bl301/bl31/bl33 entries byte-identical vs factory;
boot0-button-seqemu.bin ready (md5 dbc2aba7, @AML@0x210 verified). Artifacts in
~/re-blobs/gxl-bl30 (not in git). STILL NEW SCOPE — no board write without user.

Honest scope of seqemu: it converts "NVIC9 fires during spin2" into a wake. It does
NOT answer whether the gpio_intc→AO NVIC9 wire is alive when CBUS is gated — same
open hardware question the press round asks of the AO sequencer, different consumer.
Press round arm0 (+ ir_arm awake-time arm) remains the first gate either way.

## §15 0xc1109940 = TIMER_MUX (NOT a wake handshake) + NVIC FUNCTION MAP FIX (2026-12-13 09:4x entry)

**The §7/§11 "CBUS wake-HANDSHAKE reg @0xc1109940, bit10 acked by the IRQ1
dispatcher" reading is WRONG — the register is the TIMER_MUX of the CBUS timer
block.** Consequence: the press round's recorded "hard-wired-line arbiter"
(PRE/POST bit10 diff) arbitrates nothing; the press itself + exit nibble is now
the SOLE arbiter of the arm0 prediction.

Evidence (fleet blob, all 4 literal xrefs decoded):
1. meson8 dtsi names the block: `timer_abcde@9940 reg=<0x9940 0x18>` (mainline
   meson-gx.dtsi does NOT instantiate it — GXBB uses the arch timer — which is
   exactly why the block looked "unclaimed" and invited the handshake theory).
   Layout from drivers/clocksource/timer-meson6.c: MUX=+0x00, TIMERA=+0x04,
   TIMERB=+0x08, TIMERC=+0x0c, TIMERD=+0x10, TIMERE=+0x14.
2. BL30 site 0x1000407c: `TIMER_MUX |= 0x2200c` (= TIMERB_EN|TIMERB_MODE|clk
   1MS per meson6 layout) + `*0xc1109948 = 1000` (TIMERB counter, reload 1000
   -> a 1 s periodic entry). Site 0x10001714: sets TIMERE clk field [10:8]=1
   (1US) + zeroes 0xc1109988.
3. The §11 live baseline 0x000f310c decodes BIT-EXACT as TIMER_MUX: TIMERB
   1MS periodic enabled (bits 2,3,13,17), TIMERE clk=1US (bit 8), TIMERA-D
   enabled (bits 16-19), A/B periodic mode (bits 12,13). It is BL30's own
   timer config, not a status word.
4. The §11 "drifting words" are the counters: 0xc1109948 = TIMERB (reload
   1000 = the observed constant), 0xc11098d8 = inside the GXBB watchdog block
   (meson-gx.dtsi watchdog@98d0; 30000 = its timeout const). Both remain a
   GOOD CBUS domain-power probe across the freeze — just not a wake ack.
5. The registration-fn bit-0x80 branch (0x10003d4a) = `TIMER_MUX &= ~BIT(10)`
   (TIMERE clk MSB clear) + NVIC_EnableIRQ(1); the resume-side twin (0x3884) =
   same clear + NVIC_DisableIRQ(1). IRQ1 handler (0x10003748) stores wake slot
   0: d380[0]=1 (method 0 = UNDEFINED bucket). NEW RE LEAD: BL30 has a
   descriptor-bit-0x80-gated 1 s TIMERB suspend entry (IRQ1) — unexplored,
   likely the vendor "time_out" plumbing; moot for the button until someone
   sets bit 0x80 (nobody does — descriptor is all-zero per §10).

**NVIC FUNCTION MAP CORRECTION (fixes a REAL bug in the patch blobs):**
  0x10000648 = NVIC_EnableIRQ   (writes 0x38003840 = ISER)  <- arm fn 0x3c10 TAIL-CALLS this
  0x10000684 = NVIC_DisableIRQ  (0x38003860 = ICER)
  0x100006c0 = NVIC_ClearPendingIRQ (0x380038a0 = ICPR)     <- arm fn bl's this, before the enable
The arm fn pattern is ClearPending(irq) then Enable(irq) (standard spurious-fire
prevention). §12 recorded "NVIC_EnableIRQ 0x100006c0" — WRONG: bl30-patch.py's
NVIC_EN pointed at ClearPending, so the previously-built nvic9/full/seqemu blobs
cleared the pending bit but NEVER ENABLED IRQ9 — the seqemu candidate was a
no-op on its own critical step. FIXED in scripts/bl30-patch.py (NVIC_EN=0x648,
new NVIC_CLR=0x6c0, cave = REG_FN + CLR(9) + EN(9), dual prologue sanity gates;
also fixed --verify reading the INPUT file instead of the patched one — it
could never have printed True). All three blobs rebuilt + --verify PASS +
caves disasm-checked; gxlimg encrypt->FIP->boot0 pipeline re-run and re-verified
(bl2/bl301/bl31/bl33 byte-identical vs factory, bl30 decrypt round-trip md5
match, @AML@0x210 OK, boot0 differs from factory ONLY inside the FIP region).
New MD5s (~/re-blobs/gxl-bl30/MD5SUMS): nvic9 341f0232, full 84628efa, seqemu
b68a6ee3, boot0-button 381f589b, boot0-button-seqemu 6ddf56c3.

Press-round forensics impact: exp-ab.sh peek windows UNCHANGED (still cover
gpio_intc regs + both counter probes) but the verdict text now labels window 2
as the timer/CBUS-power probe it is. arm0 prediction stands, minus its escape
hatch: descriptor all-zero + NVIC9 never enabled => DARK unless the AO hardware
listens to gpio_intc independently of the NVIC — only the physical press settles it.

## §16 FLEET-BLOB VRTC RE-ANCHOR + DATASHEET TIMER DECODE + AO BLOCK AP-INVISIBLE (2026-12-13 11:0x entry)

**The §04:0x "BL30 never touches the VRTC alarm reg" verdict was p212-only — re-verified
on the FLEET blob (3103) and it HOLDS.** Full-image scan (new one-shot: literal scan for
0xc81000a8/0xda1000a8 + every computed `[reg,#0xa8]` + the whole VRTC window 0x90..0xb0):
zero literals; the two computed `+0xa8` hits (ldr @0x10003022, str @0x100034b6) both use
r3/r6 = **0x10006f70 — the M3's RAM-side HHI state block** (surrounding code saves/restores
0xc8836xxx clock registers into struct offsets 0x78..0xb4), NOT AO MMIO. False-positive
class documented; the countdown consumer remains hardware (AO VRTC comparator), invisible
to firmware.

**Datasheet-confirmed TIMERB suspend entry = exactly 1 s.** S905X public datasheet
`ISA_TIMER_MUX` @word 0x2650 (×4 = 0xc1109940 — the §15 register): bits[3:2] TIMERB
timebase (00=1µs, 01=10µs, 10=100µs, **11=1ms**), bit13 TIMERB_MODE (1=periodic),
bit17 TIMERB_EN, bits[10:8] TIMERE select (001=1µs); TIMERB is a 16-bit auto-reload
down-counter. BL30's config fn 0x1000407c: `TIMER_MUX |= 0x22000|0xc` (EN+periodic+1ms)
+ `TIMERB_LOAD = 1000` ⇒ 1000×1ms = 1.0 s entry — §15's reading now datasheet-proven.
Live awake baseline 0x000f310c decodes bit-exact (B 1ms periodic+enabled, E 1µs, A/C/D
periodic+enabled).

**IRQ1 handler fully decoded**: prologue 0x1000084c (suspend-context capture) → body
0x10003740 = `d380[method=0] = irq 1` (wake-slot store, UNDEFINED bucket) → epilogue
0x10000b48. Whole stub family 0x37cc..0x3838 re-confirms the irq→method map on the fleet
blob: 8→1 CHARGING, 9→2 REMOTE, 10→3 RTC, 11→4 BT, 0x2a→5 WIFI, 0x2d→6 POWER_KEY,
0x2e→7 AUTO, 0x2f→8 CEC.

**NVIC priority-init table** @0x10004bb4: 30 (irq,prio) byte pairs, consumed by
0x10000780 (writes NVIC IP regs 0xe000e180..) — matches §10's enabled-IRQ census.
Adjacent `{fn, arg}` word table @0x10004bf0 (8 entries, arg mostly 5000 = the §13
"5 s AP-ack wait" magnitude; TIMERB-cfg fn is one entry): NO literal consumer found
(priority-init uses its address only for length) — logged unexplored curiosity, does
not affect the button path.

**NEW NEGATIVE (live, board-A): the AO VRTC block 0xc8100080..0x9c is AP-INVISIBLE.**
ko generic `peek` read → synchronous external abort (recoverable; board survived all
4 traces, but [DIE]-tainted and the writing bash context is killed — explains the
ssh RC=255 pattern). Only 0xa8 is AP-exposed (mainline driver + ko `debug` work fine
on it). ⇒ the "measure the free-running AO counter while awake to pin the entry rate"
idea is DEAD — the V=1024 rung on board-B remains the ONLY rate discriminator.

**Backstop design consequence (press rounds):** under M2 (32.768 kHz) the max
achievable backstop delay = 32767 entries ≈ 1.0 s ⇒ the planned V=8×WAIT=480 backstop
would fire in ~15 ms and invalidate every round (board wakes before the press). Under
M4 (8 Hz) V=480 = 60 s ✓. The V=1024 rung settles which model holds; if M2, press
rounds must run WITHOUT an RTC backstop (user present, adapter in hand — acceptable
for a user-present session).

## §17 — 2026-12-13 11:2x: FUNCTIONAL EMULATION of the patch blobs (Unicorn) — TWO REAL BUGS CAUGHT

Static verification (--verify, disasm-match) proves the bytes are what we intended to
write. `scripts/bl30-emu.py` (NEW, Unicorn Cortex-M3 emulation of the fleet blob with
MMIO traps) proves the bytes DO what we intended. Three tests: A = entry cave executed
from REG_CALLSITE (asserts ISER0/ICPR0 bit9 + gpio writes land), B = seqemu handler-cave
guard semantics across d600 ∈ {-1, 1, 0}, C = END-TO-END patched suspend fn: spin1 broken
by simulated AP handoff, deep block under MMIO traps, spin2 entered with the firmware's
own d600=-1 stamp observed, IRQ9 dispatched via the vector table (simulated press),
firmware's own resume path runs to completion, exit_reg write sequence captured.

**BUG 1 (caught by B+C): seqemu guard value was wrong.** The suspend fn stamps
d600 = 0xffffffff at 0x10003e1e (mov.w r3,#-1; str r3,[r5], r5=&d600 — literal-resolved)
BEFORE spin2 (spin2 = ldr/cmp #1/bne @0x10003e24), NOT 0 as §14 assumed. The original
`cmp r0,#0` guard could never pass in the spin2 window — emulated press was a silent
no-op. FIX: `adds r0,#1` (Z iff r0==-1). Early-press race (d600==0 window: REG call +
deep block, ~ms) still no-ops by design — press lost, no stale ack.

**BUG 2 (caught by A): full-mode cave wrote gpio regs BEFORE calling REG_FN — and
REG_FN itself writes PIN_SEL0=0** (emulated write trace: EDGE_POL 0x20002, PIN_SEL0 0x73a,
FILTER 0x70, then PIN_SEL0 0x0 from inside REG_FN with the all-zero descriptor). The
re-arm was silently clobbered. FIX: registration call moved first, gpio writes after.

**NEW PRESS-ROUND-RELEVANT FACT:** that PIN_SEL0 clear is BL30's own suspend-entry
behavior — on real hardware the mainline ch1 mux (PIN_SEL0=0x73a, ch1←GPIOAO_7) is
DESTROYED at every suspend entry (descriptor is always zero, §10). ch1 then samples
input 0 (constant) → no edge → no IRQ9. This is a concrete mechanism behind the
arm0 DARK prediction (beyond "slots have no consumer"), and exp-ab.sh's PRE/POST peek
of 0xc1109884 can confirm it live (expect 0x73a → 0x0). The seqemu/full entry cave
re-writes PIN_SEL0 AFTER REG_FN — the fix is order-critical, now proven.

**TEST C VERDICT (fixed seqemu blob): PASS end-to-end.** press at spin2 → d600 -1→1,
d604=2 → firmware resume path runs (DDR exit, cluster on, HHI restore under emulated
status bits) → exit_reg writes [0x0 (clear), 0x20000000] → **resume nibble 2 = REMOTE**.
Combined with gxl-ao-wake's resume-half (nibble 2 ∈ default wake-nibbles 0x44 →
KEY_POWER synthesis), the full button-wake chain of the BL30-patch path is now proven
in emulation; only on-hardware timing/robustness remains untested.

Emulator fidelity notes (all fixed in-script): logger 0x100040ac skipped (uninitialized
log queue); CBUS timer counter reads auto-advance 1 ms/read (delay loops); DDR PHY
state 0xc8839120 modeled as a transition machine driven by 0xc8839004 requests
(1→5 self-refresh entry, 4/2→3 power-up steps, resume 1→1); HHI/DDR ready bits
0xc883c280/0xc8837018/0xc8836034 pinned to success values. Writing PC from a hook MUST
keep the Thumb bit (`|1`) — dropping it silently switches Unicorn to ARM decode and
swallows every other 16-bit instruction (cost a debug cycle; emulator bug, not firmware).

**REBUILT + REPROVEN ARTIFACTS** (all gates green: patcher --verify, emulator ALL PASS,
bl30-repack.sh 5-gate pipeline): bl30-fleet-full.bin 79199f66, bl30-fleet-seqemu.bin
929ee92a (nvic9 unchanged 341f0232 — its cave never touched gpio regs),
boot0-button-{nvic9,full,seqemu}.bin = 18f4d65f / 548edb86 / 650a6b33. Stale pre-fix
.enc/fip/boot0 artifacts DELETED from ~/re-blobs/gxl-bl30 (old boot0-button-seqemu
6ddf56c3 is DEAD — never flash it). NEW tracked tooling: scripts/bl30-emu.py,
scripts/bl30-repack.sh; factory FIP entries preserved at ~/re-blobs/gxl-bl30/factory-entries.
Still NEW SCOPE awaiting user — no board write.

## §18 (2026-12-13 12:1x) — §17 PIN_SEL clobber: LIVE CONSEQUENCE PROVEN + UPSTREAM FIX DRAFTED (patch 0003)

The §17 side-finding (REG_FN clears PIN_SEL0=0 at every suspend entry) has an AP-side
consequence nobody had checked: mainline irq-meson-gpio.c programs the mux ONLY at
channel allocation (gpio_irq_sel_pin called from request_channel <- domain_alloc) and
the driver has NO PM ops at all. So after ANY suspend/resume cycle the button channel
stays "allocated" in software but the hardware mux is gone — the button is DEAD to AP
events until reboot, independent of whether the wake itself worked.

LIVE PROOF (board-A, safe non-suspend simulation of the post-suspend register state, ko
2aaadbb9 poke/peek, summed irq32 counts):
  healthy mux (PIN_SEL0=0x73a): gpioset press -> irq +1
  poke PIN_SEL0=0 (BL30's exact write): press -> irq +0, AND the channel now listens to
    input 0 which is noisy on this board: ~66 spurious edges/s observed during the window
  poke PIN_SEL0=0x73a (the missing resume-hook): press -> irq +1 again
First run's baseline press read +0 — /proc/interrupts per-CPU column artifact; always
SUM all CPU columns when counting (bug class, same family as the awk misparses before).

CAVEAT: the writer (BL30 clears PIN_SEL0 at suspend entry) is emulator-proven (§17), not
yet live-confirmed — the press round's exp-ab.sh PRE/POST peek of 0xc1109884 settles it
(prediction 0x73a -> 0x0). The consequence chain above is live-proven for the clobbered
state regardless of who clobbers it.

FIX DRAFTED: patches/0003-irq-meson-gpio-restore-channel-setup-on-resume.patch — store
per-channel trigger type (new channel_types[]), platform_set_drvdata in probe, re-apply
sel_pin + set_type for every allocated channel from a SET_NOIRQ resume hook (runs before
client devices resume). git-apply-check CLEAN vs the 7.2 fleet worktree (coexists with
the local SKIP_SET_WAKE experiment), checkpatch --strict 0/0/0, COMPILES vs the fleet
worktree (podman debian:trixie + bc + aarch64 gcc; note: in-tree .o build needs bc in
the container — build-ko.sh's package list lacks it).
Fleet-local alternative (if upstream is slow): gxl-ao-wake ko re-arms ch1<-7 + EDGE_POL
at PM_POST_SUSPEND — same writes, zero upstream surface. Decision awaits press-round
verdict (if arm0 wakes, the resume re-arm is MANDATORY for a usable button either way).

## §19 (2026-12-13 12:4x) — ko resume re-arm IMPLEMENTED + latent probe-EBUSY bug found

The §18 fleet-local alternative is now REAL: `src/gxl-ao-wake` carries the resume
re-arm (ko md5 ed522e98, supersedes 6bd47964; v3 DTB rebuilt 989374ba, supersedes
50c893e6; v2 bit-exact unchanged 6a3f1ca4).

- Design: optional reg entry 1 = CBUS gpio_intc block (0xc1109880, 0x10). At
  PM_SUSPEND_PREPARE snapshot the 4 words (EDGE_POL/PIN_03_SEL/PIN_47_SEL/
  FILTER_SEL — mainline irq-meson-gpio layout verified in the 7.2 worktree);
  at PM_POST_SUSPEND restore any word that differs, dev_info-logging each
  "firmware clobber restored" line. Snapshot-at-entry/restore-at-resume is
  strictly better than a hardcoded ch1 write: it restores whatever mainline
  programmed (mux+polarity+filter), for every channel, and stays correct if
  the button allocation moves (probe-order dependent). PM notifier runs
  before dpm_resume_noirq — same placement as upstream patch 0003.
- LATENT BUG FOUND (audit, not runtime): the ko mapped reg entry 0 with
  devm_ioremap_resource — but /proc/iomem on board-A shows aobus pinctrl claims
  sub-ranges INSIDE 0xc8100000..0x400 (mux/gpio/pull @14/24/2c), so the region
  request would have EBUSY'd probe on the first live bind. The ko was built
  but NEVER bound, so this would have eaten a press-round session. Fixed:
  plain devm_ioremap for both windows (the gxl-wake-test poke/peek pattern,
  live-proven on both windows). gpio_intc block itself is unclaimed in iomem.
- CONFIG_OF_OVERLAY is NOT set on the fleet kernel (verified .104
  /boot/config) ⇒ no configfs-overlay path to bind the ko on a live board
  without a DTB deploy — awake validation of the restore path is deferred to
  the v3 DTB deploy (post press-round verdict).
- PRESS-ROUND EVIDENCE NOTE: with the re-arm ko live, the POST peek of
  0xc1109884 shows the RESTORED value — the ko's own "gpio_intc word[1]...
  firmware clobber restored" dmesg line becomes the live clobber evidence
  (arguably better than the raw peek). Default press round stays on v2 +
  gxl-wake-test (peek evidence); the §17 prediction 0x73a→0x0 applies there.
- Worktree hazard recurred AGAIN: .config poisoned 12:30 (BTF "not set" —
  shared-tree olddefconfig-without-CROSS_COMPILE class, WiFi loop). Reseeded
  from board-A /boot/config + in-container olddefconfig (pahole present).
  build-ko.sh BTF guard caught it pre-build (zero bad artifacts shipped).
  Added bc to build-ko.sh package list (§18 note).

## §20 (2026-12-13 13:1x entry) — deep-block register identities CORRECTED: suspend teardown is CPU-cluster-only ⇒ CBUS (gpio_intc + timers) survives suspend

Motivation: §13 decoded the deep block write to 0xc1104484 as a "clk mask".
If that gated CBUS peripheral clocks, the seqemu patch (and any gpio wake
arming) would be physically dead — an edge could never be latched during
suspend. Settled statically this entry (datasheet + mainline cross-check) plus
one safe live peek on board-A.

1. 0xc1104484 = RESET1_LEVEL — NOT a clock register.
   - S905X datasheet changelog v0.3 (2017-03-14): "Add register
     RESET0_MASK~RESET7_MASK, change RESET0_LEVEL~RESET7_LEVEL address to
     0xc11004480~0xc1100449c" — the printed address is a 33-bit typo; the real
     block is CBUS 0xc1104480..0xc110449c. Body: "RESET1_LEVEL ... allows the
     software to 'Hold' a reset LOW (in a reset condition). Default
     0xFFFFFFFF." bit=0 ⇒ held in reset.
   - Mainline mapping verified (drivers/reset/amlogic/reset-meson-common.c:30):
     reg = id/(stride*8)*stride, bit = id%32 ⇒ RESET1 covers global reset IDs
     32..63; LEVEL mirror at block+0x80.
   - Deep block (0x1000394c): bic #0x3f0000 (bits 16..21) + bic #0x1fc00000
     (bits 22..28) ⇒ holds IDs 48..60 in reset. Per
     include/dt-bindings/reset/amlogic,meson-gxbb-reset.h those are EXACTLY
     the A53 cluster block: SYS_CPU_0..3 (48-51), SYS_CPU_CORE_0..3 (52-55),
     SYS_PLL_DIV (56), SYS_CPU_AXI (57), SYS_CPU_L2 (58), SYS_CPU_P (59),
     SYS_CPU_MBIST (60).
   - Resume fn (0x100038c8): same bits bic ⇒ delay ⇒ orr = re-assert then
     release (reset pulse during power-up).
2. AO registers in the same block identified (datasheet): 0xc81000e0 =
   AO_RTI_PWR_SYS_CPU_CNTL0 (a53mp_isolate_n[3:0], cpu0_sleep), 0xc81000e4 =
   CNTL1 (cpu sleep requests/status). Deep block orr #0x10 = sleep request;
   resume bic = release.
3. ⇒ The whole suspend teardown is CPU-cluster-only: HHI CPU clock
   (0xc883c19c=0), isolate (e0/e4), cluster reset hold (RESET1_LEVEL), RAM
   power-down (f4/f8, §14). NO CBUS peripheral gating or reset anywhere in
   the deep block. gpio_intc has no reset line at all in the mainline map
   (grep "gpio" in gxbb-reset.h: zero hits). Independent corroboration: DDR
   self-refresh is held by the CBUS DDR controller — CBUS power loss would
   drop DDR too, so CBUS must survive suspend by construction.
4. CONSEQUENCES:
   - seqemu patch is PHYSICALLY VIABLE: CBUS gpio_intc stays powered,
     clocked and out of reset during suspend, so the cave-armed
     PIN_SEL/EDGE_POL can latch a press edge. Sole remaining unknown =
     whether the gpio_intc output is wired to AO NVIC IRQ9 (the REMOTE-wake
     design intent) — only the press round settles it.
   - arm0 DARK prediction unchanged but mechanism now singular: the PIN_SEL0
     clobber (§17/§18), not CBUS death.
   - Press-round CBUS-liveness probe upgraded: 0xc1109948 (TIMERB count) sits
     INSIDE exp-ab.sh's existing 0xc1109900 x24 peek window — a moving value
     PRE→POST across the freeze = direct proof CBUS kept ticking.
5. TIMERB setup fn 0x1000407c (§16) is NOT dead code — §16 "mystery
   {fn,5000} table: no literal consumer" CORRECTED:
   - The {fn, deadline} callback table @0x10004bf0 (8 entries:
     0x10000b9d/5000, 0x10001cdd/1, 0x100026e9/5000, 0x10003635/4,
     0x1000407d/5000, 0x10004351/5000, 0x10001691/5000, 0x10002cd9/5000) is
     reached via a pointer word @0x10005b68; dispatcher fn 0x10004134 walks
     the table and blx's entries whose deadline field matches; called from the
     init loop @0x4212. ⇒ TIMERB is programmed at BL30 BOOT, once.
   - Live proof (board-A, ko peek, awake): 0xc1109940 = 0x000f310c contains
     BL30's exact TIMER_MUX |= 0x22000|0xc (TIMERB 1ms timebase + periodic +
     enable); mainline timer-meson6 programs only the TIMERA/TIMER_E fields
     (bits 16/12/8) — TIMERB bits are BL30's (C/D enables bits 18/19
     unattributed, boot leftovers). 0xc1109948 read 0x032b03e8 then
     0x032503e8 3.2 ms apart: non-zero and MOVING ⇒ TIMERB actively counting
     ⇒ CBUS timer block alive.
6. Registration-fn NVIC enable map completed (fleet blob, fn 0x3cf4 tail
   @0x3d40): descriptor bit 0x80 → TIMER_MUX bic 0x400 + NVIC_EnableIRQ(1);
   bit 4 → IRQ42 (WIFI); bit 0x100 → IRQ45 (POWER_KEY). Resume-side mirror
   @0x3884 disables the same set (NVIC_DisableIRQ 0x684). All
   descriptor-gated ⇒ never executes with the all-zero descriptor (§10).

## §21 — VENDOR GXL M3 SUSPEND FIRMWARE SOURCE FOUND: slot map CORRECTED, +10 SOLVED, 2026-12-13 13:4x

Source: github.com/Stane1983/uboot-amlogic (GXL vendor u-boot, Dec-2017 buildroot drop),
arch/arm/cpu/armv8/gxl/firmware/scp_task/{suspend.c,suspend.h,scp_remote.c} +
board/amlogic/gxl_p212_v1/firmware/scp_task/pwr_ctrl.c (also p241/p271/p281/p400 variants).
Same codebase lineage as the fleet BL30 standby blob (board configs guard with
__SUSPEND_FIRMWARE__, "compile problem of A53 and m3"). CROSS-VALIDATION:
WAKEUP_SRC_IRQ_ADDR_BASE = CONFIG_RAM_END-128 = 0x10000000+40K+13K-128 = **0x1000d380**
— bit-exact with the binary-RE wake-slot array base; slot-literal appears 2x in the
fleet blob (setter + consumer loop).

1. NVIC map NOW SOURCE-CONFIRMED (suspend.h): IRQ_TIMERA_NUM=1, IRQ_GPIO0_NUM=8,
   IRQ_GPIO1_NUM=9, IRQ_AO_IR_DEC_NUM=42, IRQ_AO_CEC_NUM=45, IRQ_AO_GPIO0_NUM=46,
   IRQ_ETH_PHY_NUM=23; slot enum order 0 TIMERA,1 GPIO0,2 GPIO1,3 GPIO2,4 GPIO3,
   5 AO_IR_DEC,6 AO_CEC,7 AO_GPIO0,8 AO_GPIO1,9 AO_TIMERA,10 ETH_PHY. Comment:
   "M3 CPU has 2 ao-gpio-irq, 4 gpio-irq". ⇒ §8 IRQ8..11 = CBUS gpio_intc ch0..3
   is VENDOR-SOURCE-CONFIRMED: the AO wiring of gpio_intc (the §20 "last unknown")
   is REAL. Our button's channel (mainline allocated ch1 = NVIC IRQ9) has a
   handler in the fleet blob (the §7 "IRQ9 stub" — see correction 2).

2. §7 SLOT LABELS SYSTEMATICALLY CORRECTED — the "method" reading was a coincidence
   of slot-index == WAKEUP enum value. True map: slot 2 = IRQ_GPIO1 (gpio ch1,
   NOT "REMOTE"); REMOTE wake = slot 5 / NVIC 42 = AO IR DECODER; slot 6 / NVIC 45
   = AO CEC (NOT power key); the real power key = slot 7 / NVIC 46 = AO_GPIO0
   (p212 descriptor: GPIOAO_2, FALLING_EDGE, armed via the 0xc8100084 AO secure
   wake path — AP-invisible per §16). §20-item6 registration bits re-decode
   consistently: bit7(AUTO)→TIMERB+NVIC1, bit2(REMOTE)→NVIC42 IR-dec,
   bit8(CEC)→NVIC45. RTC wake needs no NVIC (VRTC HW countdown → AUTO(7) nibble —
   matches EXP-D 3/3 observations).
   CONSEQUENCES for the press battery:
   - arm6 (NVIC45) tests the CEC line, not a power pad — DEMOTE (keep only as
     negative control).
   - IR-block REMOTE wake requires a decoded NEC/Duokan frame (scp_remote.c
     RDECODEMODE_* + CONFIG_IR_REMOTE_POWER_UP_KEY_VAL) — a raw button short to
     GND never decodes ⇒ the IR path is UNUSABLE for a plain button. gpio_intc
     ch1 is the ONLY viable AO route for GPIOAO_7.
   - Whether the fleet blob's detect loop CONSUMES slot 2 is unproven (p212
     source checks slots 0,1,5,6,7,10 — not 2; per-slot literals absent from the
     fleet blob, consumer may compute base+4*i). FULL-patch variant (cave rewrites
     PIN_SEL after BL30's entry-clear, native IRQ9 handler) depends on that
     consumer; SEQEMU variant bypasses it entirely (vector[9]→cave stamps the
     handshake itself) — seqemu stays the robust patch form.

3. +10 PIN_SEL MYSTERY SOLVED: gpio-gxbb.h EE enum (GPIOZ_0=0, GPIOH_0=16,
   BOOT_0=26, CARD_0=42, GPIODV_0=49, GPIOX_0=79) + 10 = the GXBB PIN_SEL input
   table exactly (gpioZ 25:10, gpioH 35:26, Boot 51:36, Card 58:52, gpioX 107:89).
   The arm fn converts vendor-enum→GXBB-PIN_SEL. AO-bank descriptors
   (gpio_in_ao=1) NEVER go through PIN_SEL — they route to the 0xc8100084 path.
   ⇒ §8 trichotomy resolves: descriptor pin=7-for-ch1 never happens in vendor
   designs; the OR-as-clobber reading is moot. CAVEAT: the GXL GPIO-guide table
   differs for some banks (gpioZ 29:14, gpioX 128:106) ⇒ the +10 conversion is
   GXBB-tuned; on GXL even the vendor's own EE-bank arming (BT on GPIOX_18 →
   PIN_SEL 107 = gpioX_1 on GXL) may be off — another reason the vendor keeps
   wake pins on the AO bank. Our ko writes PIN_SEL=7 DIRECTLY in GXL input-space
   semantics (live-proven: 0x73a baseline, press→irq+1) — no enum conversion.

4. IRQ_IN2 (CBUS 0x2618/0x2619 status/clear, 0x261a mask — the GPIO-irq path
   diagram in S905X rev0.2, S805 v0.8 AND the S905X/L GPIO guide shows all 8
   channels fanning out to GIC 96..103 AND this second tap): GXL M3 source NEVER
   touches it (grep: IRQ_IN2 exists only in the txlx tree) ⇒ NOT part of the GX
   wake chain; channel→AO-NVIC wiring is direct. Dead-end formally closed (no
   0xc1109860-68 poke needed in the press round; keep out of the battery).

5. detect_key() structure (source): WFI loop wakes on ANY NVIC irq; handler stubs
   stamp slot=irqnum; exit only when a CHECKED slot matches AND pad-level re-read
   confirms (power key: AO_GPIO_I bit 2 low). Slots consumed with 0xFFFFFFFF.
   Vendor p212 arms: TIMERB auto-timeout, IR-dec REMOTE, AO_GPIO0 power key,
   gpio ch0 BT-on-GPIOX_18, ETH PHY, CEC. No board variant arms gpio ch1 —
   ch1 wake is hardware-supported but vendor-unused: our button is novel but
   on a proven-wired channel.

NET: press-round arm0 DARK prediction UNCHANGED (BL30 clears PIN_SEL0 at entry,
§17) but the wiring question is CLOSED without the press round — the press round
now arbitrates only (a) the live PIN_SEL-clear confirmation (0x73a→0x0 peek) and
(b) with a patched boot, whether slot 2 has a consumer (full) or seqemu stamp
carries the wake. Patch decision matrix simplified: seqemu = no consumer
dependency, no IRQ9-wiring doubt, emulation-proven end-to-end.

## §22 — 2026-12-13 14:0x entry: BL301 DECRYPTED = the scp_task app — §13 handshake-writer CORRECTED, §16 "HW comparator" CORRECTED, alarm rate model rebuilt

The §13 elimination proof ("handshake writer = AO wake sequencer HW/ROM") scanned
BL30 and BL31 only — the fleet FIP's **bl301 entry was never decrypted**. It is now:
`gxlimg -t bl3x -d bl301.enc` → 8704 B Cortex-M3 image, md5 1541101dbbc034987ca59696e75e2612
(kept at ~/re-blobs/gxl-bl30/bl301-fleet.bin, out of git per blob policy).
Strings `exit_reason:0x`, `pwr_key=`, `CEC cfg:0x` live HERE, not in bl30 — the
EXP-G stage-1 UART line was bl301 output. Attribution in §13 was wrong.

**Identity: bl301 == compiled GXL scp_task** (the §21 Stane1983 source, cached at
~/scratch/gxl-uboot/arch/arm/cpu/armv8/gxl/firmware/scp_task +
board/amlogic/gxl_p281_v1/firmware/scp_task). Binary↔source match is exact:
- detect_key prologue @0x1404: `time_out=readl(AO_DEBUG_REG2=0xc81000a8);
  time_out_ms=time_out*100; if(!=0) wakeup_timer_setup()` — the `muls r4,r3,#100`
  at 0x140c == pwr_ctrl.c:189.
- wakeup_timer_setup @0x3f4: TIMER_MUX |= 0x11003, TIMERA=10 == source lines
  168-177 bit-exact (comment: "1ms resolution", "10ms generate an interrupt").
- Slot consumption loop @0x1440-0x1518: checks irq slots vs NVIC numbers —
  CEC(45)@d398, TIMERA(1)@d380, IR_DEC(42)@d394, AO_GPIO0(46)@d39c, GPIO0(8)@d384;
  consume = store 0xFFFFFFFF; wfi at 0x1512 when no reason. Fleet blob has NO
  ETH_PHY(23) branch (p281 source does) — minor board-file drift, irrelevant here.

**CORRECTION 1 — the d600/d604 handshake writer is bl301's secure_task, not HW/ROM.**
config.h: SECURE_TASK_RESPONSE_MEM_BASE=0x1000D600, TASK_RESPONSE_OFFSET=0x200;
user_task.c secure_task(): on COMMAND_SUSPEND_ENTER → enter_suspend(state) →
`*pcommand=0; *response=RESPONSE_SUSPEND_LEAVE(1); resume_param->method=resume_data.method`
— i.e. writes d600=1 + d604=method when detect_key RETURNS. That is exactly the
spin2 release §13 attributed to an unobservable "AO sequencer". The elimination
proof simply missed the second blob. Also: "process command 00000006" =
COMMAND_SUSPEND_ENTER dispatch (dbg_print in secure_task) — re-confirms §7.
Architecture: bl30 = low-level sequencer (deep block, spin1/spin2, exit_reg stamp);
bl301 = task app (secure/high/low tasks; detect_key WFI loop IS the live suspend
state of the M3). The two cooperate via the d400/d600 share-mem blocks.

**CORRECTION 2 — the VRTC countdown is NOT a hardware comparator (§16 verdict
"countdown consumer = HW comparator" DEAD).** Consumer = bl301 detect_key
software loop: reads AO_DEBUG_REG2 at detect_key ENTRY (before wfi loop), counts
time_out*100 TIMERA entries, fires AUTO_WAKEUP(7) at zero. Explains at once:
reg static while awake (nobody counts outside detect_key), pre-write latches
(read happens at entry), exit nibble always 7 for alarms (AUTO, not RTC — EXP-D
3/3), and IRQ_VRTC has no branch at all on GXL (the C4/G12A Armbian patch 0002
added exactly this missing branch there).

**RATE MODEL (replaces M2/M4 family):** freeze(V) = V × 100 × entry, entry = TIMERA
period at reload 10, timebase mux bits[1:0]=3. Candidate entries: 107 µs
(24MHz/256) → V=8: 85 ms; **1 ms → V=8: 0.8 s**; 10 ms (source comment) → 8 s.
Fitting ALL data: V=8 span 1.046 s ⇒ entry≈1 ms (overhead ~0.25 s); V=32768 DARK
at +500 s ⇒ entry≥128 ms?? — NO single entry fits both unless T1 holds:
AO_DEBUG_REG2 field width 15-bit ⇒ V=32768 parses 0 ⇒ never fires (readback
proved the WRITE; a 15-bit FIELD would still read back 0x8000 only if the write
lands in a wider storage — the 1048576 readback on board-A shows bits≥20 writable,
so T1-as-register-width is WEAKENED; T1-as-parse-limit inside detect_key is
impossible (u32 math). NEW leading theory T3: TIMERA counter width — reload 10
counts UP to 2^16 or 2^32 overflow? If TIMERA is 16-bit count-up-to-overflow,
period=(65536-10)/rate — changes arithmetic but not the rung logic.)
**V=1024 rung predictions (updated): ~103 s @1 ms, ~11 s @107 µs, ~1024 s @10 ms
— all wake-safe, all discriminate; rung stays the arbiter, board-B still the board.**

**PRESS-ROUND MEANING (sharpens §21):** arm0 DARK is now SOURCE-PROVEN (no
irq[IRQ_GPIO1] branch in the fleet detect_key — the exact C4-VRTC-bug class),
not merely predicted. The press round's remaining jobs: PIN_SEL 0x73a→0x0 live
confirm + TIMERB/0x9948 CBUS-liveness witness + (bonus) the V=8-span journal
re-read on board-B return.

**NEW PATCH DESIGN (bl301-native, supersedes seqemu as the recommended form):**
add the missing branch to detect_key instead of faking the handshake:
1. bl30 suspend-entry cave (existing full-mode plumbing): after REG_FN clears
   PIN_SEL0 — re-write PIN_SEL0=0x73a + EDGE_POL=0x20002 + FILTER, NVIC_CLR(9)+
   NVIC_EN(9). (Blob boot0-button-full already carries REG→gpio→CLR→EN order.)
2. bl301 detect_key patch: at loop top (0x1440 region), check `[d388]==9` →
   store 0xFFFFFFFF → exit_reason=2 (REMOTE) — native path: print, response
   write, full BL30 resume sequence, exit_reg nibble 2. Cave space: bl301 tail
   has ≥64 B of zeros (file end 0x21c0-0x2200) + Thumb branch relays; the loop
   already has an unused fall-through slot at the IR branch tail.
   Advantage over seqemu: no d600-semantics assumption, wake flows through the
   SAME code path the timer wake uses (proven live 3/3), and gxl-ao-wake's
   resume-half then synthesizes KEY_POWER on nibble 2 (mask 0x44 already set).
   NOT yet implemented — design recorded; bl30-patch.py gains a bl301 mode next.
Tools: scripts/bl301-scan.py (literal+const-tracking scan), scripts/bl301-xref.py
(Thumb ldr-literal xref + function dump) — both tracked this entry.


## §23 — 2026-12-13 15:2x entry: W8/W10 statically DEAD; TIMERA entry pinned 10 ms (freeze = V×1 s); the "duration ceiling" shrinks to ONE data point — and it sits on the suspect pre-write path

**1. W8/W10 (narrow alarm field) killed statically — no board needed.**
Full detect_key disasm of the FLEET bl301 blob (0x1404..0x1518, this entry):
`muls r4,r3,#100` @0x140c (u32), TIMERA branch @0x147a consumes slot via
`subs r2,#2` + `adds r4,r4,r2` (= time_out_ms--, u32), zero-test `cbz r4` →
`bl wakeup_timer_clear` + r0=7. NO ubfx/uxtb/and-mask anywhere in the function;
bit-exact vs vendor pwr_ctrl.c:189 `unsigned time_out_ms = time_out*100`.
The live awake readback already proved bits>=20 writable (0x100000 latched on
board-A, 23:5x entry). => ROADMAP's queued V=1000 rung (built to arbitrate
W8 ~29 s vs W10 ~125 s vs WINDOW) is MOOT — retired before it cost a cycle.

**2. Entry rate pinned: freeze(V) = V x 1 s.**
registers.h: P_ISA_TIMER_MUX=0xc1109940, P_ISA_TIMERA=0xc1109944 — exactly the
wakeup_timer_setup literal pool (0x40c/0x410 decode as those two words).
§16 datasheet table (TIMERB timebase bits[3:2]: 00=1us/01=10us/10=100us/11=1ms)
applies to TIMERA at bits[1:0]=3 -> 1 ms timebase; reload 10 -> IRQ every
10 ms — matches the vendor comment "10ms generate an interrupt" verbatim.
Decrement is per-IRQ => freeze = V x 100 x 10 ms = V seconds. AO_DEBUG_REG2
("time_out") is in SECONDS — the vendor auto-suspend semantics, no unit bug.
(The variable name time_out_ms is vendor sloppiness: it counts 10 ms entries.)

**3. Re-fit of EVERY alarm data point under freeze = V x 1 s — all driver-path
points fit; both DARK rungs were ko PRE-WRITE points:**
- EXP-D "8 s" spans 1.046/1.2/1.4 s: logind ate ~7 s of the budget before the
  driver's suspend-time rewrite -> V~1 at entry -> ~1 s wake. FITS EXACTLY —
  the ms-wake ghost was H1 (entry latency) with wrong units, not a entry anomaly.
- stage-1 board-C 60 s: driver wrote ~57 remaining -> fired ~57 s, SERIAL-PROVEN
  (exit_reason:0x07 + resume ramps; board died in resume = board-C class).
- EXP-F board-C 60 s DARK: same fire + resume crash (that is precisely what the
  stage-1 rerun established).
- board-D-wifi 240 s DARK: fired ~237 s + DEAF resume (WiFi-only; phy-relink covers
  end0 only) — ambiguous witness, not a negative.
- V=32768 pre-write rung: predicts 32768 s = 9.1 h; observed ~95 min =>
  UNINFORMATIVE under this model (the 03:23 "M4 falsified" verdict was scored
  against the wrong rate model; the (60,1024] V-boundary framing dissolves).
- V=1024 pre-write rung: predicts 1024 s = 17.1 min; watcher STILL-DARK at
  +30 min => the SOLE surviving ceiling data point.
Discriminating variable between all-fired and all-dark: the WRITE PATH.
(i) real WINDOW in (60 s, 1024 s), or (ii) pre-write path defect. No mechanism
found for (ii) — RTC-core rtc_suspend touches no alarm (class.c read this
entry: HCTOSYS time snapshot only), alarmtimer has nothing pending after a
clean wakealarm=0, BL30/BL301 never write the reg (§16). But note the
readback-verified pre-write only proves the value sits in the reg WHILE AWAKE;
whatever consumes it between freeze and detect_key-entry readl is unobservable.

**4. Queue change (replaces the V=1000 rung on board-B return):**
run `FORCE=1 scripts/exp-f-prod.sh board-B 120` — DRIVER path,
production mechanism, value range adjacent to the proven-fires 57 s:
fires ~117 s => (ii) path defect confirmed + long backstops trustworthy;
DARK => (i) ceiling real and in (60 s, 120 s). Either verdict is decisive;
only (i) costs a cycle (same cost the V=1000 rung already carried).

**5. Press-round backstop MOVED TO DRIVER PATH (kit fix this entry):**
exp-ab.sh backstop was pre-write V=8*WAIT — dead model (would fire at 8*WAIT
SECONDS under V x 1 s, i.e. 8x too late) AND suspect path. Replaced with
`rtcwake -m no -s $WAIT` immediately before suspend: driver rewrites remaining
at entry (fixed ko), fires ~(WAIT - latency) s, and WAIT<=60 sits inside the
serial-PROVEN fires zone. The 15-bit-field REFUSE gate (T1) removed — dead.
Register trust gate stays (it validates the fixed-ko clear that keeps the
driver-path rewrite honest).

**6. Bonus static find — cbz-at-zero spurious-wake hazard is gated in practice:**
if the reg reads 0 at detect_key entry (no alarm), time_out_ms==0 and TIMERA is
never armed — but the branch `cbz r4 -> AUTO(7)` fires on ANY slot[0] stamp,
and TIMERB's boot 1 s entry also routes NVIC IRQ1 -> slot[0] (§15/§16). A stale
slot==1 at entry would wake every no-alarm suspend in <=1 s. EXP-A (no-alarm
suspend on board-B, dark >=5 min) proves the slot region is clean at entry
(the §6 suspend-entry memset covers the d380 wake-slot block) — press-round
arm0 rounds therefore start from a genuinely quiet slot. Latent hazard only if
anything ever re-stamps slot[0] between memset and the first loop pass.
