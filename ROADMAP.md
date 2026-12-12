# gxl-button-wake — ROADMAP

Goal: physical button (GPIOAO_7, the old IR line) wakes an Amlogic GXLX2 box from deep suspend.
User order 2026-12-12: ALL fleet effort on this matter. No IR wake wanted (button only).

## Board roles (updated 2026-12-12 — user cannot power-cycle aml-3 today)
- **aml-2 (.136) = PRIMARY TEST BENCH** — awake, button DTB active (boot default fixed:
  was `default ge2d` pointing at stale /boot/ge2d-test.dtb — GE2D-loop leftover; now `l0`).
  Free to reboot/experiment. NO production duty.
- **aml-4 (.178) = SECOND BENCH** — awake, fleet DTB (6.18 kernel), phy-relink hook deployed,
  AllowSuspend=yes. NO serial tap — safety net = systemd RuntimeWatchdog=1min, but this is
  UNVERIFIED across suspend: FIRST aml-4 suspend experiment must be the wdt-survives-suspend
  check (suspend, no wake source, expect wdt reset + return ≤3min). If it does not return,
  aml-4 is unsafe for suspend experiments — mark and stop. Never install untested modules here.
- aml-3 (.197) = final target — **SHELVED until user can power-cycle** (asleep since failed
  25s alarm; button DTB + AllowSuspend fix already deployed; UART on ttyUSB0). Ping-check
  opportunistically only.
- aml-1 (.104) = production HA panel — READ-ONLY reference (no serial + no power-cycle
  available = never experiment; user's never-lock-yourself-out rule).

## Established facts (do not re-derive)
- Deep suspend + RTC alarm wake WORKS (8s alarms 2/2; 25s failed once — duration ladder pending)
- PHY stalls after resume (end0 no re-link) — fix deployed on aml-3: /usr/lib/systemd/system-sleep/10-phy-relink (UNVERIFIED e2e)
- systemctl suspend blocked by /etc/systemd/sleep.conf.d/00-disable.conf AllowSuspend=no — FIXED both boards
- Button DTB (rouge tree): gpio-keys GPIOAO_7 active-low KEY_POWER wakeup-source + bias-pull-up
  (function gpio_aobus, group GPIOAO_7), &ir disabled, cpu_boost disabled, DVFS surgery folded in.
  Build: cd rouge worktree && make ARCH=arm64 CROSS_COMPILE= dtbs
  Deploy: /usr/lib/linux-image-*/amlogic/ AND /boot/dtb*/amlogic/ (aml-2 boots via linux-image path
  after extlinux fix; aml-3 via linux-image path)
- CONFIG_MESON_IRQ_GPIO=y everywhere; CBUS gpio_intc (c1109880) IS bound (device symlink in driver dir)
- /proc/device-tree restricted on these boxes; use /sys/firmware/devicetree/base
- uart.py cmd mangles >15 chars → use paced_cmd.py; captures need python3 -u

## CURRENT BLOCKER (Phase 0): gpio-keys probe fails EINVAL
```
gpio irq setup: hwirq: 0x7 irqfirst: 0x0 irqlast: 0x9 pin[7]   (pinctrl core printk — local patch)
genirq: Setting trigger mode 3 for irq 32 failed (meson_gpio_irq_set_type)
gpio-keys: Unable to claim irq 32; error -22
```
Reproduced on aml-2 AND aml-3 (systematic). Chain: meson_gpio_to_irq(hwirq 7) →
irq_create_fwspec_mapping → virq 32, channel first-fit → channel 0 → parent SPI 64 (= esparser's line).
meson8_gpio_irq_set_type(EDGE_FALLING) returns 0 (sets edge+pol bits); failure is in
irq_chip_set_type_parent(EDGE_RISING) → GIC → -EINVAL. vdec-unbind test was INCONCLUSIVE
(stale irq-32 mapping from boot-time probe poisoned the rebind; channel 0 stays consumed).

### Phase 0 experiment queue (run in order, one per tick, fresh boots)
1. **Clean collision test on aml-2**: add `initcall_blacklist=` trick OR simply: reboot, and BEFORE
   anything probes gpio-keys... gpio-keys probes at ~3.9s — instead: boot with vdec module blocked
   (modprobe.blacklist=meson_vdec on extlinux append), then bind gpio-keys → channel 0 → SPI 64 free
   → does set_type pass? If YES: collision confirmed → fix = remap channel-interrupts to free SPIs
   (find real GX GPIO INT lines: check vendor u-boot/kernel GIC map; candidates: SPI 8/9 single-line?)
2. **Different pin test**: button on GPIOAO_4 (hwirq 4) or GPIOAO_8 — if channel 0 is poisoned,
   first-fit gives channel 1 → SPI 65 → test whether a NON-64 channel works at all
3. Read gic_irq_set_irqchip_type in this tree for started/shared rejection paths
4. Check whether GXBB channel-interrupts <64..71> is simply wrong (binding doc from 2016 —
   verify vs meson-gx TRM GIC table or vendor kernel AO/GPIO intc code)
5. If CBUS intc fundamentally broken for GX: the AO intc (c81009880, no mainline node) is the
   right controller anyway for wake — go straight to Phase 1 RE

## Phase 1: AO-side wake arming (the RE project)
- CBUS intc dies with GIC in deep suspend — wake needs the AO block (c81009880) or SCP wake regs
- RE sources: vendor 4.9/3.10 BSP (drivers/amlogic/input, pm code); fleet eMMC may hold stock
  Android = live reference (probe /proc/interrupts, /sys pm, iomem dumps around remote wake)
- Risk: BL31 secure monitor may trap AO wake regs → SMC interface needed (precedent: pwrc/vrtc)
- Deliverable: AO intc DT node + irq-meson-gpio params (driver already has a4_ao/a9_ao variants —
  pattern exists) + gpio-keys wake → suspend → jumper GPIOAO_7→GND → WAKE
- Upstream: yes — binding already yaml'd (v6.5), AO-intc variants merged for newer SoCs

## Verification gates (final acceptance)
- [ ] Phase 0: gpio-keys binds, evtest shows press events (jumper on aml-2)
- [ ] Phase 1: echo mem > /sys/power/state → jumper press → box wakes (aml-2 first, then aml-3)
- [ ] phy-relink hook fires on resume → network self-recovers (journalctl -t phy-relink)
- [ ] Duration ladder mapped (5/8/15/25s alarms, dynamic-debug alarm_secs capture)
- [ ] Deploy to aml-3 + user button install (desolder TSOP, solder switch signal→GND)

## Journal
Every meaningful action appends to /home/qvy/work-journals/button.log (forwarded to Telegram).
