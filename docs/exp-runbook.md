# EXP-A/B/C/D runbook — execute on the FIRST live bench board (aml-2 preferred)

All board-dependent queue items are blocked on user power cycles (aml-2/3/4 dark,
2026-12-12 15:1x tick). This runbook makes the first live board a one-shot execution.

## 0. Board-up checklist (before ANY suspend test)
1. `scripts/first-boot.sh <ip>` battery ALL-GREEN (boot markers, gpio-keys bound,
   HandlePowerKey=ignore, rtc0 live, phy-relink hook, AllowSuspend, cpu-boost derate).
   `uname -r` must be `7.2.15-edge-meson64` (ko vermagic match).
2. PATCHED vrtc LIVE + ACCEPTED before any suspend: `deploy-vrtc-patch.sh <ip>`
   (regenerates initramfs, INITRAMFS-VERIFIED) → reboot → `accept-vrtc.sh <ip>` PASS.
   Why: the ≤8s backstop is NOT trustworthy with stock vrtc live — aml-1 bricked
   on exactly that (H1: stock writes the HW countdown only at suspend; entry
   latency eats the window). Disk md5 alone proves nothing (initramfs trap);
   accept-vrtc/first-boot now use a FUNCTIONAL live probe (0002 arm-time marker).
3. `systemd-analyze sleep` gate: `/etc/systemd/sleep.conf.d/` must allow suspend.
4. aml-4 ONLY: non-suspend work unless a ≤8s alarm backstop is explicitly accepted
   (wdt proven dead across suspend; it is still dark from the failed 240s alarm).

## 1. Coordinate the press window (HARD CONSTRAINT)
With the patched vrtc live (step 0.2), the ≤8 s RTC backstop is trustworthy:
0002 programs the HW countdown at arm time and 0001 REFUSES the suspend if the
window was still eaten. The user's jumper press on GPIOAO_7→GND should land
within ~5 s of suspend entry. Message the user FIRST: "power cycle aml-2, then
be ready to short GPIOAO_7→GND within 5 s of my 'suspending now' ping; the 8 s
alarm returns the box either way." A lost wake costs only the 8 s alarm return
— never leave the window unbackstopped, and never run this section with stock
vrtc live (exp-ab.sh now refuses unless the functional probe says PATCHED,
or FORCE=1 with explicit user acceptance of a power cycle).
Physical how-to for the user (pinout, gesture, safety): `docs/button-test-guide.md`.
RECOMMENDED ORDER once a board is up: first-boot → deploy+reboot → accept-vrtc →
`FORCE=1 scripts/exp-f-prod.sh <ip> 60` (validates long-alarm backstop in
production form) → THEN EXP-A/B press rounds → EXP-E ladder.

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
