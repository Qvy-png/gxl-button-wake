# GXL BL30 firmware RE — wake architecture (tick 2026-12-13 03:5x)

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
gated by the suspend state (consistent with the live .104 probe: register is a static
latch while awake). **This kills the H2 / "BL30-side window/clamp" theory family**,
including reading the vendor `suspend_timeout=6s` as a BL30 alarm gate. The tick rate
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

## 7. FULL WAKE-ARMING MECHANISM DECODED (tick 2026-12-13 04:5x→05:1x)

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
and closed this tick:
1. Mainline gave our button channel 0 (find_first_zero_bit), so channel 1's
   PIN_SEL still muxes input 0 → ko gained `ir_arm` attr: muxes ch1←input 7
   + EDGE_POL ch1 edge/falling + BIT(31) unlock (idempotent with BL30's own
   write). New ko md5 **ffc8fc9d5b83e161b2fcb91e8bbc3600** (supersedes
   186f1998; first-boot.sh ledger + artifacts/ updated; deployed + attr
   verified live on .104).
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
generator stops at the first bad encoding, fixed this tick).
