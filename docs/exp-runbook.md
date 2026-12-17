# EXP-A/B/C/D runbook — execute on the FIRST live bench board (board-B preferred)

All board-dependent queue items are blocked on manual power cycles (board-B/3/4 dark,
2026-12-12 15:1x entry). This runbook makes the first live board a one-shot execution.

## 0. Board-up checklist (before ANY suspend test)
1. `scripts/first-boot.sh <ip>` battery ALL-GREEN (boot markers, gpio-keys bound,
   HandlePowerKey=ignore, rtc0 live, phy-relink hook, AllowSuspend, cpu-boost derate).
   `uname -r` must be `7.2.15-edge-meson64` (ko vermagic match).
2. FIXED vrtc ko LIVE + ACCEPTED before any suspend: `deploy-vrtc-patch.sh <ip>`
   (regenerates initramfs, INITRAMFS-VERIFIED) → reboot → `accept-vrtc.sh <ip>` PASS.
   Why: freeze(V) = V x 1 s (§23, datasheet-pinned 10 ms TIMERA entry), so the
   driver-path backstop depends on an honest alarm_time — a stale one (old ko)
   re-arms or refuses at suspend. Disk md5 alone proves nothing (initramfs trap);
   the live check is a FUNCTIONAL register probe (arm->reg!=0, clear->reg==0)
   that discriminates stock / old-patched / fixed in one shot.
3. `systemd-analyze sleep` gate: `/etc/systemd/sleep.conf.d/` must allow suspend.
4. board-D ONLY: non-suspend work unless the driver-path backstop (§1) is explicitly
   accepted (wdt proven dead across suspend; WiFi-only = DEAF resume, a woke-and-fine
   board-D-wifi can still look dark — never read its DARK as an experiment verdict).

## 1. Coordinate the press window (HARD CONSTRAINT — revised 2026-12-13 §23)
MODEL (docs/bl30-re-findings.md §23): the alarm reg unit is SECONDS —
freeze(V) = V x 100 entries x 10 ms = V s. Every historical "8 s alarm woke in
~1 s" was logind latency eating the budget before the driver's suspend-time
rewrite (V~1 at entry), not a fast entry. The 03:3x pre-write V=8*WAIT backstop
form is RETIRED (fires 8x too late under V x 1 s, and the ko pre-write path is
the sole suspect behind the never-fired V=1024/V=32768 rungs — every FIRED rung
to date used the driver write path).
CURRENT backstop (exp-ab.sh): plain `rtcwake -m no -s WAIT` before suspend;
fixed ko rewrites remaining at entry => fires ~(WAIT - latency)s post-entry.
WAIT=60 sits inside the serial-PROVEN fires zone (stage-1 board-C ~57 s fired,
UART-proved exit_reason 0x07). Open caveat: the V=1024 pre-write rung is the
ONLY never-fire data point that V x 1 s cannot explain — either a real ceiling
in (60 s, 1024 s) or a pre-write path defect. The discriminator queued for
board-B's return is `FORCE=1 scripts/exp-f-prod.sh <ip> 120` (driver path,
production mechanism): fires ~117 s => path defect + long backstops fine;
DARK => ceiling real, in (60 s, 120 s), press rounds stay <=60 s windows.
Until that rung runs, press rounds stay USER-PRESENT (power adapter in hand).
Message the user FIRST: "power cycle board-B, then be ready to short GPIOAO_7→GND
within WAIT s of my 'suspending now' ping; the RTC backstop returns the box
by then either way." Recommended WAIT=60.
A lost wake costs only the backstop return — never run this section with stock
or old-patched vrtc live (exp-ab.sh refuses unless the register probe says FIXED,
or FORCE=1 with explicit user acceptance of a power cycle).
Physical how-to for the user (pinout, gesture, safety): `docs/button-test-guide.md`.
TURNKEY: `scripts/press-battery.sh <ip> 60` runs the whole arm0|arm2|arm6 battery
(one suspend per round, FROZEN prompt per press, per-round verdict + abort gates) —
preferred over driving exp-ab.sh rounds by hand.
(The old `exp-f-prod 60` gate is superseded by the 120 s rung above; a 60 s alarm
only re-validates what stage-1 already proved.)

## 2. EXP-A (naked suspend, no SMC) — PRIMARY round now `sh /root/exp-ab.sh 0 60`
ORDER REVERSED 2026-12-13 (BL31 RE §6 + BL30 RE §10): NO AP-callable SMC arms
any wake source (0x82000042 = STATUS_REG3 bit-8 boolean; BL30 wake descriptor
0x1000d600 is never written by anyone) ⇒ arm2/arm6 SMC component is INERT and
every press round is pure EXP-A semantics. arm0 = does a physical edge wake
the box at all (hard-wired gpio_intc→AO line or nothing).
- Wakes on press → done: arming unnecessary; go to §5 forensics, note the
  exit nibble (feeds gxl-ao-wake's wake-nibbles mask).
- Stays asleep till backstop → the only remaining button path is the BL30
  seqemu blob patch (docs/bl30-re-findings.md §14c/§15) — NEW SCOPE, user
  decision; EXP-B as "does SMC arming help" is CLOSED.

## 3. EXP-B — CLOSED NEGATIVE 2026-12-13 (BL31 RE §6: no wake-arm SMC exists)
arm2 still carries one REAL write delta: ko `ir_arm` (PIN_SEL mux ch1←input7
+ EDGE_POL falling) — run it as the second round only to capture whether the
PIN_SEL mux changes anything; arm6 is a pure control round.

## 4. EXP-C — DEAD 2026-12-13 (BL30 RE §7: never references the AO mirror
0xc8109880; GPIO wake rides the CBUS gpio_intc block mainline already drives).

## 5. EXP-D forensics after ANY wake (free — ko pm notifier prints it)
`cat /sys/kernel/gxl_wake/exit` → upper nibble of exit_reg (0xc810023c) = resume
method; cross-check pm.h enum (6=POWER_KEY, 3=RTC). If the nibble says RTC on a
button wake, BL30 did not attribute the GPIO edge — note it for key-synthesis design.
`/root/exp-ab.log` accumulates all runs; pull it back to workstation after each session.

## 6. Post-run
- Append results to ROADMAP queue + journal; commit; dual-push.
- If EXP-A or B succeeded: next step is the resume key-synthesis design (vendor
  gpio_keypad RESUME pattern) — new ROADMAP phase.
