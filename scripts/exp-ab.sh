#!/bin/sh
# EXP-A/B/D driver for a live bench board (run as root ON the board).
# Usage: exp-ab.sh <arm0|arm6> <wait_s>
#   arm0 = EXP-A (naked suspend, BL30 watches AO GPIO unconditionally?)
#   arm6 = EXP-B (SMC 0x82000042 POWER_KEY_WAKEUP before suspend)
# After the box wakes (jumper GPIOAO_7->GND by user, or RTC backstop),
# `cat /sys/kernel/gxl_wake/exit` + dmesg give the EXP-D forensics.
#
# SAFETY: no board-side recovery net exists (wdt dies in suspend, proven
# 2026-12-12). The RTC backstop alarm is armed at wait_s <= 8 ONLY —
# longer alarms have never been proven to fire (15/25/240s all failed).
# If wait_s > 8 this script refuses: a lost wake then costs a user
# power-cycle.
set -e

ARM=$1
WAIT=${2:-8}
KO=${KO:-/root/gxl-wake-test.ko}
LOG=/root/exp-ab.log

if [ "$ARM" != 0 ] && [ "$ARM" != 6 ]; then
    echo "usage: exp-ab.sh <arm0|arm6> [wait_s<=8]"; exit 1
fi
if [ "$WAIT" -gt 8 ] 2>/dev/null; then
    echo "REFUSED: backstop alarm must be <=8s (only proven-fire duration)"; exit 1
fi

exec >>"$LOG" 2>&1
echo "=== $(date -Is) START arm=$ARM wait=${WAIT}s"

# never let a synthesized key power the box off mid-test
mkdir -p /etc/systemd/logind.conf.d
printf '[Login]\nHandlePowerKey=ignore\n' > /etc/systemd/logind.conf.d/10-ignore-power.conf
systemctl daemon-reload

# ko is inert at load; loads only once
lsmod | grep -q gxl_wake_test || insmod "$KO"
# vrtc is a MODULE on the fleet kernel (CONFIG_RTC_DRV_MESON_VRTC=m): if it
# isn't loaded, suspend has NO alarm write path at all -> guaranteed brick.
[ -e /sys/class/rtc/rtc0/wakealarm ] || { echo "FATAL: no /sys/class/rtc/rtc0/wakealarm — meson-vrtc module not loaded"; exit 1; }

echo "exit_reg before: $(cat /sys/kernel/gxl_wake/exit)"
[ "$ARM" = 6 ] && echo 6 > /sys/kernel/gxl_wake/arm

# backstop: short RTC alarm so a lost wake still returns the board
echo "+$WAIT" > /sys/class/rtc/rtc0/wakealarm 2>/dev/null \
    || echo "$(($(date +%s) + WAIT))" > /sys/class/rtc/rtc0/wakealarm
echo "wakealarm: $(cat /sys/class/rtc/rtc0/wakealarm 2>/dev/null)"

echo "suspending $(date -Is)"
if ! systemctl suspend; then
    # With the patched vrtc ko an elapsed backstop alarm REFUSES the suspend
    # (that is the safety net working, not a bug). The button test is invalid.
    echo "=== $(date -Is) SUSPEND REFUSED by logind — backstop alarm likely"
    echo "    elapsed during suspend entry (patched-vrtc refusal = H1 caught)."
    echo "    Button test INVALID — re-run."
    echo 0 > /sys/class/rtc/rtc0/wakealarm 2>/dev/null || true
    echo "=== DONE (refused)"
    exit 2
fi
# resumed (or alarm woke us)
echo "=== $(date -Is) RESUMED boot_id=$(cat /proc/sys/kernel/random/boot_id)"
echo "exit after: $(cat /sys/kernel/gxl_wake/exit)"
echo "dmesg tail:"
dmesg | grep -iE "gxl_wake|bl30|resume|suspend" | tail -20
echo "=== DONE"
