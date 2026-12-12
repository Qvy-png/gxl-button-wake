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
# CRITICAL (2026-12-12 21:4x): even <=8s is NOT trustworthy with the STOCK
# vrtc driver live — aml-1 bricked on an 8s stock backstop (H1: stock writes
# the HW countdown only at suspend; entry latency can eat the window). The
# backstop is only a net when the PATCHED ko (0001 refusal + 0002 arm-time
# write) is LIVE — verified functionally below, not by disk md5 (initramfs
# trap: disk patched + stock live is the exact brick configuration).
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

# TRUST GATE (2026-12-12 21:4x): functional proof the PATCHED vrtc is live
# before relying on the backstop. 0002 writes the HW countdown at alarm-SET
# time (stock: only at suspend), so a far-future arm + marker grep identifies
# the live variant without suspending. Alarm cleared immediately after
# (harmless while awake — vrtc has no IRQ to fire it).
echo "file rtc-meson-vrtc.c +p" > /sys/kernel/debug/dynamic_debug/control 2>/dev/null || true
rtcwake -m no -s 300
sleep 1
if dmesg | grep -q "alarm armed at set time"; then
    echo "VRTC live = PATCHED — backstop trustworthy"
else
    echo "FATAL: live vrtc looks STOCK — the <=8s backstop is NOT trustworthy"
    echo "       (this is exactly how aml-1 bricked on 8s, H1 entry-latency)."
    echo "       Run deploy-vrtc-patch.sh + reboot first. FORCE=1 overrides at"
    echo "       the cost of a possible user power-cycle."
    echo 0 > /sys/class/rtc/rtc0/wakealarm
    [ "${FORCE:-0}" = 1 ] || exit 1
fi
echo 0 > /sys/class/rtc/rtc0/wakealarm
echo "file rtc-meson-vrtc.c -p" > /sys/kernel/debug/dynamic_debug/control 2>/dev/null || true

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
