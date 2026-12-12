# Phase 1 RE — how GPIOAO wake from deep suspend actually works on GX

RE session 2026-12-12 (board-independent tick; all bench boards dark).
Sources: public Amlogic vendor trees + official datasheet doc + fleet worktree.
All claims below are cited; inferences are marked as such.

## 1. Dead end closed: vendor DTB is NOT extractable from the eMMC dump

`/home/qvy/Code/tvbox-extract/emmc_full_backup.img` (ampere A9 full dump):
- MPT table parsed at 0x2400000 (name[16] + u64 size + u64 start + u32 attr, stride 40, 20 entries).
  boot=0x4fc00000/16MB, recovery=0x49400000/24MB, dtbo=0x4c400000/8MB, bootloader=0x0/4MB.
- `boot` + `recovery`: AOSP `ANDROID!` header present but NO zImage magic, NO `d00dfeed`
  anywhere in the image with sane totalsize → payload encrypted (keyman), as the
  amlogic-vendor-emmc-dump-triage skill warned.
- `bootloader` partition: only BL2 is plaintext (banner `Built: 17:21:16, Mar 19 2021,
  gxl g767b31d`); FIP at 0x210 is ~48 KB (BL2+TOC only, no u-boot DTB inside).
- Whole-image grep: zero hits for `gpio_irq`, `ao_gpio_irq`, `U-Boot 20` → nothing else readable.
=> No vendor DTB from the dump. Pivoted to public vendor trees (below) — which turned out
   to be MORE informative anyway.

## 2. Headline finding: the vendor NEVER had an AO gpio-intc in any DT — wake is a BL30 feature

Checked ALL public vendor trees for GX AO intc DT nodes:
- Amlogic 4.9 Android TV BSP (android.googlesource.com `kernel/arm64`
  `android-tv-deadpool-4.9-android11`): `mesongxl.dtsi`, `gxl_p281_1g.dts` (S905W ref board!)
  → only CBUS `gpio_intc` @c1109880, channel-interrupts 64-71. NO AO intc node.
- Amlogic 3.14 LE mirror (github kszaq/linux-amlogic-le `amlogic-3.14.y-new`):
  `mesongxbb.dtsi`/`mesongxl.dtsi` → same, CBUS only.
- Mainline 6.18 fleet worktree: `ao_gpio_intc` exists ONLY for the new A4 generation
  (`amlogic-a4.dtsi` `gpio_ao_intc` @8e72c, `amlogic,a4-gpio-ao-intc`, 2 channels,
  NO cascade `interrupts` property — channels are direct GIC SPIs).
- Vendor power key on reference boards: `gpio_keypad` node,
  `key-gpios = <&gpio_ao GPIOAO_2 ...>`, `detect_mode = <0>` = **polling mode**.

=> The ROADMAP's Phase-1 deliverable sketch ("AO intc DT node + irq-meson-gpio params")
   is NOT how Amlogic does it. There is no Linux irqchip on the AO side. The AO GPIO
   interrupt is consumed by **BL30** (the ARC MCU in the always-on domain) below Linux.

## 3. The actual wake architecture (vendor evidence)

From `drivers/amlogic/pm/gx_pm.c` (deadpool 4.9):
- Suspend = `arm_cpuidle_suspend(max_idle_lvl)` → BL31 → BL30 powers down; DDR self-refresh.
- `get_resume_method()` = `readl(exit_reg) >> 28 & 0xf` — BL30 records WHY it woke.
- Wake-reason enum (`include/linux/amlogic/pm.h`):
  `REMOTE_WAKEUP=2, RTC_WAKEUP=3, POWER_KEY_WAKEUP=6, CEC_WAKEUP=8, ETH_PHY_WAKEUP=10` ...
- **SMC `0x82000042` with arg = reason value** (`suspend_reason_store` in gx_pm.c)
  = the kernel→BL31/BL30 wake-source arming call.
- Vendor pm DT node (`mesongxl.dtsi` `meson_suspend:pm`):
  reg = `<0xc81000a8 4> <0xc810023c 4>` → **debug_reg = VRTC** (BL30 suspend timer),
  **exit_reg = 0xc810023c** (resume-method nibble). Both in AO domain.
- `gpio_keypad.c` resume path: `if (get_resume_method() == POWER_KEY_WAKEUP)` →
  **synthesizes the keypress** (`input_report_key(pwrkey_code, 1/0)`) +
  `scpi_clr_wakeup_reason()`. The key event after a wake-from-suspend is NOT a real
  irq — BL30 ate the edge while the GIC was dead; Linux fakes the event on resume.

Live confirmation from the field (Libre Computer hub thread "Enabling WOL on AML-S905X-CC",
mainline-based LC kernel + vendor BL30, GXL S905X):
```
bl30 get wakeup sources!
process command 00000006      <-- == POWER_KEY_WAKEUP value 6
bl30 enter suspend!
...
irq ao gpio0                  <-- printed AFTER wake: BL30's wake-source report
irq gpio0
```
"The listed irqs do work and are able to wake the device" (thread author).
=> AO GPIO wake WORKS on mainline-based kernels with the vendor BL30; the "ao gpio"
   channel index suggests BL30 reads the AO-side intc STATUS (the block at
   CBUS-mirror offset 0x9880 → 0xc81009880 — still INFERRED, not yet proven on HW).

## 4. What our Armbian fleet kernel already does

`~/build/patch/kernel/archive/meson64-6.18/general-add-Amlogic-Meson-GX-PM-Suspend.patch`
(narmstrong HACK): suspend = `cpu_suspend(0x00100000, PSCI 0.2 CPU_SUSPEND SMC)` —
bit16 = power-down flag, same BL31 entry as vendor. **No wake-source SMC is sent.**
Yet RTC alarm wake works (≤8 s proven) → BL30 arms RTC unconditionally (or VRTC alarm
is hard-wired to BL30's own irq controller). Whether BL30 also unconditionally watches
AO GPIO is the FIRST on-board test (EXP-A below) — if yes, Phase 0's existing DT button
already wakes with zero code.

## 5. CBUS intc register map (official doc, cross-checks mainline driver)

Amlogic S905X/L GPIO User Guide rev 0.1 (public PDF, ieiao.github.io mirror):
- 8 independent filtered GPIO-irq modules, 256:1 input mux per channel.
- Mux input values: `gpioAO[13:0] = 13..0` → **GPIOAO_7 = input 7** ✓ (matches Phase 0
  hwirq 7 working on CBUS intc).
- Registers (CBUS word idx): 0x2620 = STATUS/CLEAR, 0x2621/0x2622 = PIN_SEL ch0-3/ch4-7,
  0x2623 = FILTER, 0x2618/0x2619 = IRQ_IN2 mask bits → byte 0xc8809880.. = mainline
  REG_EDGE_POL 0x00 / PIN_03_SEL 0x04 / PIN_47_SEL 0x08 / FILTER_SEL 0x0c ✓.
- Filter: [3n]*125 ns debounce, n=1..7 (button bounce will be handled by HW filter).

## 5b. SCPI wake-reason commands + CoreELEC corroboration

- Deadpool 4.9 `include/linux/amlogic/scpi_protocol.h`:
  `SCPI_CMD_WAKEUP_REASON_GET=0x30`, `SCPI_CMD_WAKEUP_REASON_CLR=0x31`,
  `SCPI_CMD_SET_USR_DATA=0x20`, plus `scpi_get/set_vrtc`. These ride the SAME SCPI
  mailbox mainline scpi-cpufreq already uses on our boards → wake-reason readback is
  reachable from mainline (test ko via `scpi_send_message`, or read exit_reg directly).
- CoreELEC ecosystem: `inject_bl301` + bl301_manager exist precisely because wake
  (CEC/WOL/IR/**GPIO**) is firmware-configurable via SCPI cmds — their wiki states the
  BL301 blob supports "all wake-up features like CEC, Wake-On-LAN, IR, and GPIO wake-up
  from suspend or power off state". NG generation (G12A+); GX equivalent = vendor BL30
  + the SMC/SCPI interface above.

## 6. Phase 1 experiment queue (board order, aml-2 first when powered)

- **EXP-A (zero code)**: `systemctl suspend` → short GPIOAO_7→GND → wake?
  Proves whether BL30 watches AO GPIO unconditionally. If YES: done — refine so the
  wake synthesizes a key (gpio-keys resume hook) and move to deploy.
- **EXP-B (SMC arming)**: tiny test ko exposing `echo 6 > /sys/.../suspend_reason`
  calling `arm_smccc_smc(0x82000042, 6, 0, 0)` pre-suspend (copy of vendor sysfs knob).
  Suspend → press → wake? If YES: Phase 1 = wake-arming driver + resume key synth.
- **EXP-C (AO intc arming)**: if B alone fails — test ko ioremaps 0xc81009880,
  write-readback proves the block exists; program ch0: PIN_SEL=7, EDGE_POL=falling,
  clear STATUS; then EXP-B again. (Also settles the inferred-address question.)
- **EXP-D (forensics, run after ANY wake)**: read 0xc810023c>>28 via test ko →
  resume-method value; cross-check against pm.h enum. Also `dmesg` for BL30 lines.
- **EXP-E (duration ladder, independent)**: the 8 s-only RTC alarm ceiling — with
  exit_reg reads after each attempt; may reveal BL30 timer semantics (debug_reg=VRTC).
  UPDATE 2026-12-12: gx_pm.c also defines `time_out_store: writel(val, debug_reg)` —
  debug_reg is a writable BL30 suspend timeout, prime suspect for the ≤8 s ceiling.
  Probe its value before/after suspend attempts (scripts/exp-e.sh).

Upstream shape (later): the honest mainline design = DT syscon node for the AO wake block
+ small driver that (a) arms channel via regmap, (b) registers a pm_notifier that issues
the vendor SMC before suspend, (c) exposes the resume reason; gpio-keys wake flag rides on
it. Precedent: pwrc/vrtc already talk to the same firmware boundary.

## 7. Corrected Phase 1 deliverable (was: "AO intc DT + irqchip params")

Deliverable = **wake-arming driver (SMC + optional AO intc regmap arming) + resume
key-synthesis**, NOT an irqchip DT node. The CBUS gpio-keys binding from Phase 0 stays
as the awake-time event path; the suspend-time path is BL30.
