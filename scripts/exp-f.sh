#!/bin/sh
# EXP-F (ko pre-write form): pre-write the VRTC alarm countdown via the test
# ko's `debug` attr, bypassing the rtcwake/vrtc-driver write-at-suspend path.
# (run as root ON the board; requires gxl-wake-test.ko loaded)
#
# SUPERSEDED for normal use by scripts/exp-f-prod.sh (production form: plain
# rtcwake with the 0002-patched vrtc live — same semantics, host-orchestrated,
# gated). Keep this variant only as a fallback when the patched vrtc is NOT
# live but a pre-write test is still wanted (user-present only).
#
# WHY: 0xc81000a8 is BOTH the vendor "time_out" knob AND the mainline VRTC
# alarm register (see docs/alarm-wake-flakiness-analysis.md). The mainline
# driver only programs it in its suspend callback as a relative countdown — if
# suspend entry eats the window, the box sleeps forever with no wake source
# (board-A EXP-D failure signature). Writing the countdown BEFORE the freeze
# removes that window. Discriminates H1 (entry-latency) from H2 (BL30
# clobber at suspend entry) / H3 (dead entry on this board).
#
# Usage: exp-f.sh <seconds>   # e.g. exp-f.sh 60
# SAFETY: until EXP-F itself is validated, a lost wake = physical power
# cycle. Run only with the user present. >8s still needs FORCE=1 by
# doctrine (the guard exists to stop unattended use, not because pre-write
# is believed broken at >8s).
set -e

D=${1:?usage: exp-f.sh <seconds>}
LOG=/root/exp-f.log
exec >>"$LOG" 2>&1
echo "=== $(date -Is) EXP-F start d=$D FORCE=${FORCE:-0}"

lsmod | grep -q gxl_wake_test || { echo "FATAL: gxl-wake-test.ko not loaded"; exit 1; }
# vrtc is a MODULE on the fleet kernel (CONFIG_RTC_DRV_MESON_VRTC=m): if it
# isn't loaded, suspend has NO alarm write path at all -> guaranteed brick.
[ -e /sys/class/rtc/rtc0/wakealarm ] || { echo "FATAL: no /sys/class/rtc/rtc0/wakealarm — meson-vrtc module not loaded"; exit 1; }

if [ "$D" -gt 8 ] && [ "${FORCE:-0}" != 1 ]; then
    echo "REFUSED: d=${D}s >8s without FORCE=1 (user-present rule)."
    exit 1
fi

# make sure the vrtc driver has no software alarm -> its suspend-callback write
# is skipped and our pre-written register value survives to BL30 untouched
echo 0 > /sys/class/rtc/rtc0/wakealarm
echo "wakealarm cleared: [$(cat /sys/class/rtc/rtc0/wakealarm)]"

echo "$D" > /sys/kernel/gxl_wake/debug
RB=$(cat /sys/kernel/gxl_wake/debug)
echo "alarm reg pre-written: wrote ${D}s, readback ${RB}"

BOOT_BEFORE=$(cat /proc/sys/kernel/random/boot_id)
T0=$(date +%s)
if ! systemctl suspend; then
    # EXP-F clears wakealarm first, so alarm_time==0 and even the patched
    # driver must NOT refuse here — a refusal means something else holds
    # a stale software alarm (e.g. a previous test left one elapsed).
    echo "=== $(date -Is) SUSPEND REFUSED — unexpected with wakealarm=0;"
    echo "    check 'cat /sys/class/rtc/rtc0/wakealarm' + dmesg for who armed it."
    echo "=== DONE refused d=$D"
    exit 2
fi
T1=$(date +%s)

echo "=== $(date -Is) RESUMED after $((T1-T0))s (pre-wrote ${D}s)"
echo "alarm reg after resume: $(cat /sys/kernel/gxl_wake/debug) (vrtc resume zeroes it — expected 0)"
echo "exit_reg after:  $(cat /sys/kernel/gxl_wake/exit)"
BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)
[ "$BOOT_AFTER" = "$BOOT_BEFORE" ] \
    && echo "verdict: RESUMED (same boot_id)" \
    || echo "verdict: REBOOTED mid-test — check pstore"
dmesg | grep -iE "gxl_wake|already passed|suspend exit|pm: |rtc" | tail -20
echo "=== DONE exp-f d=$D"
