# EXP-A/B/C/D runbook — execute on the FIRST live bench board (aml-2 preferred)

All board-dependent queue items are blocked on user power cycles (aml-2/3/4 dark,
2026-12-12 15:1x tick). This runbook makes the first live board a one-shot execution.

## 0. Board-up checklist (before ANY suspend test)
1. `scripts/first-boot.sh <ip>` battery ALL-GREEN (boot markers, gpio-keys bound,
   HandlePowerKey=ignore, rtc0 live, phy-relink hook, AllowSuspend, cpu-boost derate).
   `uname -r` must be `7.2.15-edge-meson64` (ko vermagic match).
2. FIXED vrtc ko LIVE + ACCEPTED before any suspend: `deploy-vrtc-patch.sh <ip>`
   (regenerates initramfs, INITRAMFS-VERIFIED) → reboot → `accept-vrtc.sh <ip>` PASS.
   Why: the alarm countdown model changed (2026-12-13): the reg ticks at ~8 Hz,
   so backstops are now ko PRE-WRITES (see §1) and a stale alarm_time (old ko)
   re-arms or refuses at suspend. Disk md5 alone proves nothing (initramfs trap);
   the live check is a FUNCTIONAL register probe (arm->reg!=0, clear->reg==0)
   that discriminates stock / old-patched / fixed in one shot.
3. `systemd-analyze sleep` gate: `/etc/systemd/sleep.conf.d/` must allow suspend.
4. aml-4 ONLY: non-suspend work unless a pre-write backstop (§1) is explicitly
   accepted (wdt proven dead across suspend; it is still dark from the failed 240s alarm).

## 1. Coordinate the press window (HARD CONSTRAINT — revised 2026-12-13 03:3x)
The old `wakealarm +8` backstop is DEAD as a net: under the ~8 Hz tick model an
"8 s" alarm fires ~1 s after entry — before any press. exp-ab.sh now arms the
backstop as a ko `debug` PRE-WRITE V = 8*WAIT (wakealarm cleared; fixed ko
skips its suspend write so the pre-write survives — proven by the V=8 rung).
Rate is only pinned at ONE point, true rate >= 8 Hz ⇒ the backstop fires AT OR
BEFORE WAIT seconds: early wake = invalid test but board-safe, never late.
Residual risk "mid-range values never fire" (T2) is what the V=1024 rung on .136
tests — until it passes, press rounds stay USER-PRESENT (power adapter in hand).
Message the user FIRST: "power cycle aml-2, then be ready to short GPIOAO_7→GND
within WAIT s of my 'suspending now' ping; the pre-write backstop returns the box
by then either way." Recommended WAIT=60 (V=480, inside the T1 15-bit field).
A lost wake costs only the backstop return — never run this section with stock
or old-patched vrtc live (exp-ab.sh refuses unless the register probe says FIXED,
or FORCE=1 with explicit user acceptance of a power cycle).
Physical how-to for the user (pinout, gesture, safety): `docs/button-test-guide.md`.
RECOMMENDED ORDER once a board is up: first-boot → deploy+reboot → accept-vrtc →
`FORCE=1 scripts/exp-g.sh <ip> --prewrite 1024` (pins the tick rate: T1 ⇒ fires
~128 s; T2 ⇒ dark — run user-present) → THEN EXP-A/B press rounds with WAIT=60.
(The old `exp-f-prod 60` gate is superseded: a plain 60 s alarm = ~7.5 s wake
under the tick model, it validates nothing about long alarms anymore.)

## 2. EXP-A (naked suspend, no SMC) — does BL30 watch AO GPIO unconditionally?
`scripts/deploy-test-ko.sh <ip>` then on-board: `sh /root/exp-ab.sh 0 60`
- Wakes on press → done: arming unnecessary; skip EXP-B/C, go to §5 forensics.
- Stays asleep till backstop → EXP-B.

## 3. EXP-B (SMC-armed) — `sh /root/exp-ab.sh 6 60`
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
