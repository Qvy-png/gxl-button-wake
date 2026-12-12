# EXP-A/B/C/D runbook — execute on the FIRST live bench board (aml-2 preferred)

All board-dependent queue items are blocked on user power cycles (aml-2/3/4 dark,
2026-12-12 15:1x tick). This runbook makes the first live board a one-shot execution.

## 0. Board-up checklist (before ANY suspend test)
1. `ssh root@<ip>` alive; `uname -r` = `7.2.15-edge-meson64` (ko vermagic match).
2. Confirm button DTB booted (aml-2): `ls /sys/firmware/devicetree/base/gpio-keys`
   and `grep -E "gpio-keys|power" /proc/interrupts` → expect the meson-gpio-irqchip
   line armed. If gpio-keys is missing → wrong DTB booted (extlinux stale-label trap),
   fix before testing.
3. `HandlePowerKey=ignore` drop-in present (exp-ab.sh writes it, but verify before
   any manual gpioset injection).
4. `systemd-analyze sleep` gate: `/etc/systemd/sleep.conf.d/` must allow suspend.
5. aml-4 ONLY: non-suspend work unless a ≤8s alarm backstop is explicitly accepted
   (wdt proven dead across suspend; it is still dark from the failed 240s alarm).

## 1. Coordinate the press window (HARD CONSTRAINT)
The RTC backstop must be ≤8 s (only proven-fire duration; 15/25/240 s all FAILED),
so the user's jumper press on GPIOAO_7→GND must land within ~5 s of suspend entry.
Message the user FIRST: "power cycle aml-2, then be ready to short GPIOAO_7→GND
within 5 s of my 'suspending now' ping; the 8 s alarm returns the box either way."
A lost wake costs only the 8 s alarm return — never leave the window unbackstopped.
Physical how-to for the user (pinout, gesture, safety): `docs/button-test-guide.md`.

## 2. EXP-A (naked suspend, no SMC) — does BL30 watch AO GPIO unconditionally?
`scripts/deploy-test-ko.sh <ip>` then on-board: `sh /root/exp-ab.sh 0 8`
- Wakes on press → done: arming unnecessary; skip EXP-B/C, go to §5 forensics.
- Stays asleep till alarm → EXP-B.

## 3. EXP-B (SMC-armed) — `sh /root/exp-ab.sh 6 8`
Arm = SMC 0x82000042 reason 6 (POWER_KEY_WAKEUP), issued at `arm` write AND again at
PM_SUSPEND_PREPARE (one-shot re-issue covers both BL30 latch interpretations).
- Wakes → arming interface confirmed; proceed to final driver design.
- No wake → EXP-C.

## 4. EXP-C (AO-intc block probe) — iomem de-risked 2026-12-12 via aml-1:
nothing claims 0xc81009880 (last AO claim is ir@580 ending c81005bf), so a peek
collision is impossible; the ONLY residual risk is a secure trap → SError hang
(= lost wake + 8 s alarm return; acceptable on bench only).
`ao_peek` the inferred block; if readable, write-readback proves the register map,
then arm ch0 (PIN_SEL=7, EDGE_POL falling, clear STATUS) and repeat EXP-B.

## 5. EXP-D forensics after ANY wake (free — ko pm notifier prints it)
`cat /sys/kernel/gxl_wake/exit` → upper nibble of exit_reg (0xc810023c) = resume
method; cross-check pm.h enum (6=POWER_KEY, 3=RTC). If the nibble says RTC on a
button wake, BL30 did not attribute the GPIO edge — note it for key-synthesis design.
`/root/exp-ab.log` accumulates all runs; pull it back to fatbird after each session.

## 6. Post-run
- Append results to ROADMAP queue + journal; commit; dual-push.
- If EXP-A or B succeeded: next step is the resume key-synthesis design (vendor
  gpio_keypad RESUME pattern) — new ROADMAP phase.
