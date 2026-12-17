# RTC alarm-wake flakiness — root-cause analysis (2026-12-12, board-independent entry)

The fleet's blocking mystery: RTC alarm wake is **intermittent** — it survived
8 s alarms on board-C (2/2) but failed at 15 s (board-C), 240 s (board-D) and even
8 s (board-A, EXP-D 16:06). No board-side safety net exists (RuntimeWatchdog
dies across suspend — proven). This doc is the code-level RE; experiments
that discriminate the hypotheses are EXP-E (existing) and EXP-F (new).

## Fact 1 — the mainline driver programs the hardware alarm ONLY during device suspend

`drivers/rtc/rtc-meson-vrtc.c` (unchanged from 5.2 through 7.4-rc5, verified
identical in three local trees incl. the fleet's base):

- `meson_vrtc_set_alarm()` — called by `rtcwake`/wakealarm sysfs — **only
  stores `vrtc->alarm_time` in software**. No hardware write, no IRQ.
- `meson_vrtc_alarm_irq_enable()` — only sets a software flag.
- The **hardware write happens in `meson_vrtc_suspend()`**, registered via
  `SIMPLE_DEV_PM_OPS` — i.e. the **regular suspend phase** (dpm_suspend walk,
  after userspace freeze, before noirq). CORRECTION 17:1x entry: earlier text
  said suspend_noirq; the callback is plain suspend. The elapsed-window
  argument is unchanged — the window is arming→vrtc-suspend-point, which
  still includes the freeze plus every device suspend ordered before rtc:
  ```c
  alarm_secs = vrtc->alarm_time - local_time;
  if (alarm_secs > 0)
      meson_vrtc_set_wakeup_time(vrtc, alarm_secs);   /* relative countdown */
  else
      dev_err(dev, "alarm time already passed: %lds.\n", alarm_secs);
      /* ...and the suspend PROCEEDS with no alarm programmed */
  ```
- The driver **never requests an IRQ** — so an elapsed alarm cannot abort the
  suspend via the wakeup-source machinery either. Silent forever-sleep.

### Consequence (Hypothesis H1 — proven failure mode, code-level)
The alarm window is consumed by **suspend entry latency**, not just by the
requested duration. `rtcwake -m no -s 8 && systemctl suspend` gives the
system at most 8 s to freeze userspace + suspend all devices on a 1 GB box
with zram; if entry takes ≥ 8 s, `alarm_secs <= 0`, the driver prints an
error into a dmesg nobody will read until the power cycle, and suspends
**with no wake source at all**. This exactly matches board-A's EXP-D failure
(busy bench, ha-panel services just stopped, 1 GB RAM) and can match
board-C's 15 s failure. It does **not** explain board-D's 240 s failure unless
suspend entry took > 240 s (unlikely).

Secondary variant (H4): `alarm_secs` is computed from CLOCK_REALTIME at
vrtc-suspend time — a chrony/NTP step between arming and suspend entry skews it
(armed on a box whose RTC reset to 1970 and got stepped: alarm lands in the
"past"). Fleet boxes have no RTC battery — wall clock is meaningless until
NTP settles, so early-boot suspend tests are extra-exposed.

## Fact 2 — the vendor "time_out" knob IS the same VRTC alarm register

ROADMAP's EXP-E lead said `debug_reg 0xc81000a8` is "a writable time_out
knob — likely the BL30 suspend timeout". Address identity now proven:

- Vendor `amlogic, pm` DT node (gx_pm.c, deadpool 4.9 + gxlx2_p291 vendor
  DTS found on the web): `reg = <0x0 0xc81000a8 0x4  0x0 0xc810023c 0x4>` —
  debug_reg = **0xc81000a8**, exit_reg = 0xc810023c.
- Armbian fleet patch `meson-gx-dts-add-support-for-GX-PM-and-VRTC.patch`:
  `vrtc: rtc@a8 { reg = <0x0 0x000a8 0x4> }` inside the AO-ctrl bus
  (base 0xc8100000) → VRTC alarm register = **0xc81000a8**. Same register.
- Mainline `meson-g12-common.dtsi` has the identical pattern (`vrtc: rtc@a8`).
- Vendor gx_pm.c probe (gcsuri 4.9 snapshot) even does `writel(0x0, debug_reg)`
  at init — clearing the alarm countdown.

So the vendor "time_out" is not a separate BL30 clamp — it is the **same
single countdown register** the kernel RTC alarm uses. The vendor Android
flow writes it before suspend; the mainline flow writes it during device
suspend. Whoever writes last before BL30 latches wins.

## Fact 3 — fleet-kernel config facts (17:1x entry, verified in board 7.2 worktree)

- `CONFIG_RTC_DRV_MESON_VRTC=m` — the vrtc driver is a **module** on the
  fleet kernel. If it is not loaded at suspend time, there is NO alarm write
  at all and every suspend is a guaranteed brick. All exp scripts now
  pre-check `/sys/class/rtc/rtc0/wakealarm` exists before touching anything.
- EXP-F's clear step is sound: `wakealarm_store(0)` (drivers/rtc/sysfs.c)
  goes through the disable branch → `rtc_set_alarm(enabled=0)` →
  `meson_vrtc_set_alarm()` stores `alarm_time = 0` → the driver's suspend
  skips the HW write → the ko's pre-written countdown survives untouched.
- `meson_vrtc_resume()` unconditionally zeroes `alarm_time` AND the HW
  register — so an early button-wake after a pre-written backstop leaves no
  stale countdown behind.
- Safety patch `patches/0001-*` verified `git apply --check` CLEAN against
  the actual fleet worktree (7.2__meson64__arm64), not just 7.4-rc5.
- Backstop upgrade path once EXP-F validates: exp-ab.sh's RTC backstop can
  move from "≤8 s rtcwake (elapsed-window exposed)" to "pre-write 60 s via
  ko debug attr" — the pre-write removes the window that killed board-A.

### Consequence (Hypothesis H2 — BL30 interaction)
If BL30's SYSTEM_SUSPEND handler reads/clears/reprograms 0xc81000a8 during
suspend entry (after the kernel's suspend-phase write), the kernel's alarm is
clobbered → wake never fires, at ANY duration. Intermittency would then be
a race between the suspend write and BL30 entry. This is the only remaining
candidate that explains board-D's 240 s failure. Untestable without a board;
EXP-F discriminates it.

### Hypothesis H3 — per-board VRTC entry gating
The countdown needs the RTC entry to survive suspend on the standby rail.
board-C woke 2/2 at 8 s but board-A failed at 8 s — could be per-board silicon/
strap variance rather than timing. Discriminated by EXP-F on multiple boards.

## Experiment queue update

**EXP-F (NEW, highest value — one suspend per run):** pre-write the alarm
countdown via the test ko's writable `debug` attr (same register, written
from userspace BEFORE the freeze), clear any vrtc alarm so the driver's
suspend path skips its write, then `systemctl suspend`:
```
echo 0 > /sys/class/rtc/rtc0/wakealarm      # vrtc alarm_time = 0 → suspend write skipped
echo 60 > /sys/kernel/gxl_wake/debug       # HW countdown = 60 s, written pre-freeze
cat /sys/kernel/gxl_wake/debug             # readback proves write stuck
systemctl suspend                           # wake at ~60 s?
```
- Wakes at ~N s ⇒ H1/H4 confirmed (the write-at-suspend window is the bug);
  the pre-write recipe becomes our standard backstop for ALL suspend
  experiments (no elapsed-window: register armed before freeze starts).
- Stays dark ⇒ H2/H3 confirmed (BL30 clobber or dead entry) — EXP-E's
  dynamic-debug readout then tells whether the kernel even wrote its value.
Note: after a successful wake, `meson_vrtc_resume()` writes 0 to the
register — readback after resume always shows 0; the wake timing IS the
measurement.

**EXP-E (revised):** add `echo 'file rtc-meson-vrtc.c +p' >
/sys/kernel/debug/dynamic_debug/control` before each rung — the printed
`alarm_secs` value directly confirms/denies H1 per attempt (≤0 + "already
passed" error in dmesg = H1).

## Safety fix (drafted, not yet posted)

`patches/0001-rtc-meson-vrtc-abort-suspend-on-elapsed-alarm.patch` —
makes `meson_vrtc_suspend()` return `-EBUSY` when the alarm has already
elapsed, converting the silent brick into a refused suspend. Upstreamable
as-is (driver unchanged since the Fixes: commit; no Armbian patch touches
it — verified against meson64-7.2 archive). Posting awaits my decision
(same policy as the GE2D/HDMI series).

## Doctrine until resolved

- **No unattended suspend on any fleet board** (already ROADMAP doctrine —
  now with a mechanism: even the ≤8 s recipe can silently brick).
- When user-present: run EXP-F first (single 60 s pre-write run on board-C,
  the only board with serial), then EXP-E ladder with dynamic-debug on.
- If EXP-F validates, all future suspend tests use the pre-write backstop
  with generous N (60–120 s) instead of rtcwake — the elapsed-window
  disappears because the register is armed before the freeze.


## 2026-12-13 01:4x — EXP-G Stage 2: pre-write LATCHES; rate is ~8 Hz, not 32.768 kHz (M4)

Two prewrite runs on board-B (fixed ko 96027d8d live + HW-verified, wake-test ko live,
wakealarm cleared so the driver skips its suspend write, ko `debug` attr writes V
directly to 0xc81000a8):

- **V=8: RESUMED.** entry->exit span **1.046 s**, exit_reg nibble **7 (AUTO/time_out)**
  => the countdown fired. Consequences: (1) the ko pre-write **latches into BL30**
  (H2 "BL30 clobbers the reg at entry" is DEAD); (2) 1-Hz seconds theory DEAD at V=8
  (predicted ~9 s span); (3) M2 (32.768 kHz) predicted ~0.24 ms countdown => span
  should equal pure overhead (1.2-1.4 s seen in EXP-D) — 1.046 s is consistent but
  so is a **~1.0 s real countdown** (8 Hz entry).
- **V=32768: DARK at +420 s.** M2 predicted a ~1.0 s countdown => ~2 s span — NOT
  observed => **M2 (32.768 kHz) is DEAD** (caveat: board dark, its exp-g.log unread;
  assumes suspend happened — readback gate + immediate-dark pattern say yes).

**Model M4: countdown entry ~ 8 Hz (= 32.768 kHz / 4096).** Fits V=8 (1.0 s
countdown), fits V=32768 = 4096 s ~ 68 min. **Falsifiable prediction: .136
self-wakes ~ 02:54-02:56 CET** (suspend start ~01:47 + 68 min) — check BEFORE any
power cycle; if it returns then, M4 is confirmed with a live prediction.
Alternative: narrow countdown field (0x8000 overflows => latched 0 => never fires)
— discriminated by the V=1024 rung (M2: 31 ms, M4: 128 s, both wake => safe rung)
and V=4096 (M4: 512 s; 12-bit-field theory: dark).

Reconciliation of historical data under M4: every "<=8 s alarm fires" was a ~1 s
wake; the ">=15 s dead" cases were board-identity, not duration — board-C EXP-F 60 s
UART-proved wake-then-resume-crash (01:3x entry), board-D-wifi 240 s = 30 s wake on a
WiFi-only board whose phy-relink hook covers end0 only (alive-but-deaf class).
The EXP-D "2-15 ms freeze" figures CONTRADICT M4 (1 s countdown) — re-verify
from board-B/board-A persistent journals when the boards return before trusting them.

Patch-series impact: **0003 candidate (secs->entries x32768 conversion) is BLOCKED**
— wrong factor if M4 holds (x8). Rate must be pinned (V=1024 rung) before any
conversion patch or the upstream cover letter may mention durations at all.
EXP-A's 23:2x "no-alarm suspend stayed DARK => no unconditional AO-GPIO wake"
conclusion is POISONED: board-B ran the old ko then (dead-code clear => stale
alarm_time => suspend either refused via 0001 or re-armed a stale countdown) —
EXP-A stays open and needs the user press round anyway.

## 2026-12-13 02:1x — FREEZE-DURATION RE-VERIFICATION (the open item above): CLOSED

Raw evidence for the 23:2x "2-15 ms freeze" figures is UNRECOVERABLE: it lived
only in live dmesg of board-A's 22:31 boot — that boot's journald was still volatile
(persistence enabled 00:1x but the flush archived only what was in RAM at that
moment; `journalctl -b -1` on the current board contains no PM lines from 23:2x),
kern.log was truncated at the 00:48 rsyslog restart with no rotation archive, and
the board-side /root/exp-d*.log hold only the 95-byte rtcwake banners.

Adjudication therefore rests on the SURVIVING measurements, all entry->exit spans:
- board-A EXP-D runs (read live at the 00:1x entry, before that boot was lost):
  1.2 s and 1.4 s for "8 s" alarms (stock driver wrote remaining ~6-8 as the
  countdown value).
- board-B EXP-G V=8 prewrite (01:39 entry, fixed awk, kernel PM stamps): 1.046 s.

Under M4 (8 Hz entry): value 7-8 => 0.875-1.0 s freeze + ~0.05-0.4 s entry/exit
overhead => predicted spans 0.9-1.4 s — FITS all three observations.
Under M2 (32.768 kHz): value 7-8 => 0.23-0.24 ms freeze => spans would be pure
overhead, and the 23:2x ms figures become the ONLY consistent reading — but M2 is
independently DEAD (V=32768 DARK >420 s; M2 predicted ~1 s).
=> VERDICT: the 23:2x ms-freeze figures were an overhead-only misparse (same awk
bug class later proven in exp-g.sh); they are FORMALLY DISCOUNTED. All trustworthy
duration data is consistent with M4. No contradiction remains.

Follow-up when board-B returns (self-wake ~02:55 or power cycle): pull the V=8 run's
exact PM stamps from its now-persistent journal (`journalctl -k --since ...` of
that boot) as a second independent read of the 1.046 s span, then run the V=1024
rung to pin the rate.

## 2026-12-13 03:2x — M4 FALSIFIED AT V=32768: the countdown field is NARROWER than 16 bits

The M4 (~8 Hz entry) self-wake prediction for board-B was checked continuously
(m4-watch.sh + direct pings) from 02:34 through 03:22:36. Verdict: **DARK — never
woke.** Timing margin: the V=32768 suspend entry cannot be later than the 01:39
entry's own +420 s poll end (~02:0x), so entry <= ~02:02; M4 predicted wake at
entry + 4096 s <= ~03:10; the board was still ARP-INCOMPLETE at 03:22 — >12 min
past the latest possible window, with phy-relink proven-working on board-B's wired
end0 (it answered pings within seconds after the V=8 resume in the same boot).
Not a deaf-wake: the alarm genuinely never fired.

Data table (healthy-resume boards only; board-C/board-D-wifi cases confounded, see 01:4x):
| value written to 0xc81000a8 | readback | fired? | observed span |
|---|---|---|---|
| 7-8 (stock suspend-time write, EXP-D x2 on board-A) | — | YES | 1.2 / 1.4 s |
| 8 (ko prewrite, board-B) | 0x00000008 | YES | 1.046 s |
| 32768 (ko prewrite, board-B) | 0x00008000 | **NO (>80 min)** | — |

=> A CONSTANT entry rate is DEAD: 8 Hz fits the small values but predicts the
32768 wake that did not happen; 1 Hz is dead at V=8 (1.046 s << 8 s); 32.768 kHz
was killed at 01:4x. The rate model must be value-dependent OR the value is
truncated before BL30 consumes it.

**Leading theory T1 — 15-bit countdown field:** 32768 = 0x8000 is EXACTLY the
first value outside a 15-bit field; if BL30 masks the reg to bits [14:0], the
effective countdown written was 0 = "no alarm" -> never fires, while the 32-bit
register readback still shows 0x8000 (the readback gate proves the WRITE landed,
not what BL30 PARSED). T1 explains every row above with rate = 8 Hz for all
in-field values. Alt T2 — a small-value window (only countdowns <= ~8 fire):
revives the old duration-ceiling model as a VALUE ceiling; T1 and T2 are
indistinguishable at V=32768 but split cleanly at V=1024.

**Discriminator queued (V=1024 rung, needs board-B power cycle first):**
- T1: 1024 fits any field >= 11 bits -> fires at 1024/8 = **128 s** (8 Hz re-probe
  at a second point = rate pinned).
- T2: 1024 > window -> DARK again (one more power cycle).
If T1 confirms, the 0003 conversion patch = secs x 8 with a clamp at 32767
(max ~68 min alarm) — and the historical board-D-wifi-240 s / board-C-60 s DARKs stay
explained by board identity (both fit in a 15-bit field and should have fired).

Consequences for the fleet: unattended RTC backstops are trustworthy ONLY for
durations <= ~4095 s (8 Hz x 15-bit max = 68 min ceiling) once 0001+0002 are
live — pending the V=1024 confirmation. EXP-A/B press rounds and the .197
Stage-1 serial rerun are otherwise unchanged.

State: board-B DARK (5th power cycle owed; on-disk fully armed, board-side
/root/exp-g.log will independently confirm the V=32768 entry stamp + readback on
next boot), board-C DARK (4th cycle owed), board-A/board-D-wifi UP + safe (old-ko refuse mode).

## 2026-12-13 03:3x — consolidated model + press-round backstop redesign

**Model ledger after the V=32768 DARK:** pure-M4 (8 Hz, unbounded field) is dead;
TWO composite models survive every data point: **M4+T1** (8 Hz entry + 15-bit
field) and **M2+T1** (32.768 kHz entry + 15-bit field — the 01:4x "M2 dead"
verdict assumed an unbounded field; 32768=0x8000 overflow rescues it). The rate
is pinned at only ONE point: V=8 -> ~1.0 s span (overhead unsplit, so true rate
>= ~8 Hz, upper bound open). The V=1024 rung discriminates all three outcomes:
~128 s span => M4+T1 (rate pinned at 2nd point); ~1 s span => M2+T1 (rate is
the fast clock, all practical durations are ms); DARK => T2 (value window) —
only the last costs a power cycle.

**CONSEQUENCE (kit bug found by this audit): the exp-ab.sh RTC backstop was
actively broken for press rounds.** `wakealarm +8` writes countdown 8 => fires
~1 s after entry => the board wakes BEFORE the user's press; worse, the "press
window <= 8 s" doctrine was built on the dead seconds model. FIXED: exp-ab.sh
backstop = ko `debug` PRE-WRITE V = 8*WAIT (wakealarm cleared; fixed ko skips
the suspend write => pre-write survives — the exact mechanism the V=8 rung
proved). Failure directions are benign: if the true rate is faster than 8 Hz
the backstop fires EARLY (invalid test, board safe); it can never fire later
than WAIT. Trust gate upgraded to a register-level probe (arm 300 -> reg!=0,
clear -> reg==0) that discriminates stock / old-patched / fixed-live in one
shot without dyndbg. Runbook §0/§1 + exp-f-prod recommendation updated (a plain
60 s alarm = ~7.5 s wake under any surviving model — it validates nothing).

State: board-B DARK (5th cycle owed), board-C DARK (4th; UART re-probed echo-dead
03:3x), board-A/board-D-wifi UP old-ko-live (suspend refuses = safe). NEW tooling:
scripts/uart-stamp.py — per-line host-clock-stamped UART capture (ms), closes
the stage-1-rerun "no arrival timestamps" caveat; smoke-tested on ttyUSB0.
