#!/bin/sh
# EXP-E: RTC alarm duration ladder.
# (run as root ON the board; requires gxl-wake-test.ko loaded)
#
# Fleet data so far: 8s alarms fired 2/2 with STOCK vrtc, then board-A FAILED an
# 8s stock backstop (2026-12-12 15:06) => intermittency, not duration. Root
# cause identified (docs/alarm-wake-flakiness-analysis.md): stock vrtc programs
# the HW alarm only in its suspend callback as a RELATIVE countdown — suspend
# entry latency can eat the window (H1) => sleeps with no wake source.
# The old "debug_reg is a separate BL30 time_out knob" hypothesis is DEAD
# (corrected 2026-12-12 16:4x): 0xc81000a8 IS the VRTC alarm register that
# mainline writes at suspend. `settimeout` below therefore = pre-write the
# alarm countdown (the ko form of EXP-F).
#
# PREREQUISITES for >8s rungs (2026-12-12 doctrine):
#   1. patched vrtc (0001+0002) LIVE — accept-vrtc.sh PASS proves it;
#   2. EXP-F production form PASS (exp-f-prod.sh) — proves the arm-time write
#      survives to BL30 latch; until then long rungs re-test a known-broken path.
# Run with `echo 'file rtc-meson-vrtc.c +p' > /sys/kernel/debug/dynamic_debug/control`
# enabled (exp-f-prod does this) so alarm_secs per attempt is captured.
#
# Usage:
#   exp-e.sh probe              # no suspend: dump alarm/exit regs + alarm state
#   exp-e.sh <duration_s>       # one rung: arm RTC +d, suspend, forensics
#   exp-e.sh settimeout <val>   # pre-write alarm countdown via ko `debug` attr
#
# SAFETY: a lost wake = board dark until PHYSICAL power cycle (no board-side
# net: wdt dies in suspend, proven). This script REFUSES >8 unless FORCE=1 is
# set, and must only be run while the user is present to power-cycle
# (piggyback on the EXP-A press-window session).
set -e

MODE=$1
D=${2:-8}
LOG=/root/exp-e.log
exec >>"$LOG" 2>&1
echo "=== $(date -Is) START mode=$MODE d=$D FORCE=${FORCE:-0}"

lsmod | grep -q gxl_wake_test || { echo "FATAL: gxl-wake-test.ko not loaded"; exit 1; }
# vrtc is a MODULE on the fleet kernel (CONFIG_RTC_DRV_MESON_VRTC=m): if it
# isn't loaded, suspend has NO alarm write path at all -> guaranteed brick.
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
[ -n "$RTC" ] || { echo "FATAL: no meson-vrtc rtc device — module not loaded"; exit 1; }

case "$MODE" in
probe)
    echo "debug_reg = $(cat /sys/kernel/gxl_wake/debug)"
    echo "exit_reg  = $(cat /sys/kernel/gxl_wake/exit)"
    echo "wakealarm = $(cat /sys/class/rtc/$RTC/wakealarm 2>/dev/null)"
    echo "pm_wakeup = $(cat /sys/power/pm_wakeup 2>/dev/null)"
    echo "=== DONE probe"
    exit 0
    ;;
settimeout)
    echo "$D" > /sys/kernel/gxl_wake/debug
    echo "debug_reg now $(cat /sys/kernel/gxl_wake/debug)"
    echo "=== DONE settimeout"
    exit 0
    ;;
esac

if [ "$D" -gt 8 ] && [ "${FORCE:-0}" != 1 ]; then
    echo "REFUSED: d=${D}s >8s risks a lost wake (needs user present to power-cycle)."
    echo "Re-run with FORCE=1 only when the user has confirmed they can power-cycle."
    exit 1
fi

BOOT_BEFORE=$(cat /proc/sys/kernel/random/boot_id)
echo "debug_reg before: $(cat /sys/kernel/gxl_wake/debug)"
echo "exit_reg before:  $(cat /sys/kernel/gxl_wake/exit)"

# arm RTC alarm at +D seconds
echo 0 > /sys/class/rtc/$RTC/wakealarm
echo "+$D" > /sys/class/rtc/$RTC/wakealarm
echo "wakealarm armed: $(cat /sys/class/rtc/$RTC/wakealarm)"

T0=$(date +%s)
if ! systemctl suspend; then
    # patched-vrtc refusal path: elapsed alarm aborts suspend instead of
    # bricking. Clear the stale alarm or every later suspend stays refused.
    echo "=== $(date -Is) SUSPEND REFUSED (elapsed-alarm refusal? check dmesg)"
    echo 0 > /sys/class/rtc/$RTC/wakealarm 2>/dev/null || true
    echo "=== DONE refused d=$D"
    exit 2
fi
T1=$(date +%s)

echo "=== $(date -Is) RESUMED after $((T1-T0))s (requested ${D}s)"
echo "debug_reg after: $(cat /sys/kernel/gxl_wake/debug)"
echo "exit_reg after:  $(cat /sys/kernel/gxl_wake/exit)"
BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)
[ "$BOOT_AFTER" = "$BOOT_BEFORE" ] && echo "verdict: RESUMED (same boot_id)" \
    || echo "verdict: REBOOTED mid-test (boot_id changed) — check pstore"
echo "dmesg tail:"
dmesg | grep -iE "gxl_wake|bl30|resume|suspend|rtc" | tail -25
echo "=== DONE d=$D"
