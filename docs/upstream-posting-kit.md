# Upstream posting kit — rtc: meson-vrtc alarm fixes (patches 0001+0002)

Status: **RE-SCOPED 2026-12-13 (M2 reframe) — NOT POSTED.** accept-vrtc.sh PASS
achieved 2026-12-12 23:0x on board-C (serial-proved -EBUSY refusal) → the 0001
claim is field-hard. exp-f-prod.sh 60s = DARK verdict → the "wakes on time"
claim for 0002 is RETRACTED and must not be sent: the 23:2x ALARM-UNITS
discovery (docs/alarm-wake-flakiness-analysis.md + ROADMAP ENTRY 23:2x) shows
the countdown reg behaves as fast entries (ms-scale wakes for "8s" alarms) and
long countdowns never fire regardless of write time — a BL30-side anomaly a
0003 candidate may later address (awaits EXP-G rate proof).
Posting options for the user: (A) post 0001 alone now — silent-brick→refusal
fix fully field-proven, no unverified claims; (B) post 0001+0002 with the
re-worded cover letter below (0002 justified by vendor-flow parity +
stale-countdown clear, no wake-timing claim); (C) hold the series until EXP-G
settles the entry-rate model. Maintainers will ask "tested on hardware?" —
option A/B wording only asserts what the serial evidence backs.

## Verification matrix (2026-12-12 22:2x entry)

| Check | Result |
|---|---|
| `git apply --check` 0001 vs upstream master tip (v7.4-rc6, 007722b8211f) | CLEAN |
| `git apply --check` 0002 vs master+0001 | CLEAN |
| `git apply --check` both vs board 7.2 fleet worktree | CLEAN (done 17:4x/18:0x entries) |
| `checkpatch.pl --strict --no-tree` 0001 | 0 errors, 0 warnings, 0 checks |
| `checkpatch.pl --strict --no-tree` 0002 | 0 errors, 0 warnings, 0 checks |
| `Fixes: 6ef35398e827` exists upstream | YES ("rtc: Add Amlogic Virtual Wake RTC") |
| Context drift master vs fleet 7.2 | master carries one extra file touch (4dd10fbbeb9c treewide devm_kmalloc_obj) — hunks unaffected, both trees apply clean |

Verification method: `git worktree add --detach` from the board build tree's
bare kernel clone (`master` = Linus tip), apply + checkpatch there.

## Routing (from MAINTAINERS + git log of the file)

- **To:** Alexandre Belloni `<alexandre.belloni@bootlin.com>` (RTC subsystem maintainer)
- **Cc:** `linux-rtc@vger.kernel.org` (F: drivers/rtc/)
- **Cc:** `linux-amlogic@lists.infradead.org` (SoC list — field evidence is Amlogic-only)
- **Cc:** Neil Armstrong `<narmstrong@baylibre.com>` (original driver author, 6ef35398e827)
- **Cc:** Martin Blumenstingl `<martin.blumenstingl@googlemail.com>` (most recent substantive change to the file)

Note: the "AMLOGIC RTC DRIVER" MAINTAINERS section covers only the A4 driver
(rtc-amlogic-a4.c) — do NOT route there for meson-vrtc; the RTC subsystem entry
owns `drivers/rtc/`.

## Regenerate for sending (fixes series numbering 1/2 + diffstat)

The stored patches carry `[PATCH]`/`[PATCH 2/2]` inconsistently and 0002 lacks
a diffstat line. Re-generate from a real branch before sending:

```bash
cd <bare-kernel-clone>   # has master
git worktree add /tmp/vrtc-post master
cd /tmp/vrtc-post
git am ~/Code/gxl-button-wake/patches/0001-*.patch ~/Code/gxl-button-wake/patches/0002-*.patch
git format-patch -2 --cover-letter -o ~/Code/gxl-button-wake/outgoing/
# fill in the cover letter below, then:
git send-email --to=alexandre.belloni@bootlin.com \
  --cc=linux-rtc@vger.kernel.org --cc=linux-amlogic@lists.infradead.org \
  --cc=narmstrong@baylibre.com --cc=martin.blumenstingl@googlemail.com \
  ~/Code/gxl-button-wake/outgoing/0000-*.patch
```

(Per fleet GitHub rules the agent does not post to external lists — this kit
hands the user a ready send.)

## Cover letter draft

```
Subject: [PATCH 0/2] rtc: meson-vrtc: fix silent-brick alarm handling

The meson-vrtc driver programs the AO hardware countdown only during
suspend, as a relative alarm_time - now. On Amlogic GXLX2 boxes this
produced a field-observed silent brick: when suspend entry eats the
remaining window (loaded 1GB box, or CLOCK_REALTIME step), the driver
prints "alarm time already passed" and the suspend PROCEEDS with no
wake source — the driver never requests an IRQ, so nothing can wake
the board except a power cycle. Reproduced intermittently with
`rtcwake -m no -s 8 && systemctl suspend` (8s alarms failed to fire
even at short durations).

The Amlogic vendor driver (4.9 BSP, drivers/amlogic/vrtc/aml_vrtc.c)
does not have this problem because it programs the countdown at
set_alarm time, and the AO suspend firmware latches it at entry.

Patch 1 converts the failure mode into a refused suspend (-EBUSY).
Patch 2 mirrors the vendor arm-time programming (and additionally
clears the HW countdown on alarm disable — the vendor leaves a stale
countdown, a latent phantom-wake bug).

Both tested on Amlogic GXLX2 (S905L2) boards with kernel 7.2.15-edge
fleet builds: with patch 1 live, an elapsed-alarm suspend is refused
instead of bricking the board (serial-confirmed: "alarm time already
passed: -2s" followed by platform_pm_suspend returning -EBUSY). Patch 2
aligns the driver with the vendor arm-time flow that ships in production
on this silicon, and clears the hardware countdown on alarm disable so a
stale value can never outlive the clear.

qvy (2):
  rtc: meson-vrtc: abort suspend when the alarm has already elapsed
  rtc: meson-vrtc: program the hardware alarm at set_alarm time

 drivers/rtc/rtc-meson-vrtc.c | 42 ++++++++++++++++++++++++++++++++++--
 1 file changed, 40 insertions(+), 2 deletions(-)
```

HONESTY RULE (2026-12-13 re-scope): the cover letter above asserts ONLY the
refusal-path evidence (field-proven on board-C serial) and vendor-flow parity.
Do NOT add any "long alarms now wake on time" sentence — exp-f-prod 60s came
back DARK on the same board (see ROADMAP ENTRY 23:2x→00:2x: the countdown
register shows a entry-vs-seconds anomaly on this BL30 that neither patch
claims to fix). If option (A) is chosen, drop patch 2 and the "Together with"
paragraph from 0001's message stays valid as-is.

## Known open questions a reviewer may raise

- "Why keep the suspend-phase refresh in 0002?" → absolute-deadline accuracy
  across long awake periods (arm-time value is a snapshot countdown; the
  refresh re-computes remaining time at entry). Documented in-patch.
- "-EBUSY side effect: pending elapsed alarm blocks later suspends until
  cleared" → deliberate, documented in 0001 message; the RTC core consumes
  elapsed alarms at set-time only when an IRQ exists — vrtc has none, so a
  pending alarm is genuinely unsatisfiable.
- Whether BL30 latches the AO countdown at entry or watches it live: field
  behavior (vendor flow works) proves latch-at-entry is sufficient; EXP-F
  production run on our boards is the direct confirmation.
