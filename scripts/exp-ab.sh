#!/bin/sh
# EXP-A/B/D driver for a live bench board (run as root ON the board).
# Usage: exp-ab.sh <arm0|arm2|arm6> <wait_s>
#   arm0 = EXP-A (naked suspend, BL30 watches AO GPIO unconditionally?)
#   arm6 = EXP-B (SMC 0x82000042 POWER_KEY_WAKEUP before suspend)
#   arm2 = EXP-B' (SMC reason=2 REMOTE — BL30 RE 2026-12-13 04:5x: AO NVIC
#          IRQ 8-11 = CBUS gpio_intc channels 0-3, and REMOTE(2)->IRQ9=channel 1.
#          GPIOAO_7 IS the vendor IR line, and the button DTB already allocates
#          a gpio_intc channel with PIN_SEL->input 7 at boot. If BL31 maps
#          reason=2 to the REMOTE descriptor bit, the channel arms for wake and
#          our button wakes the box. Check which channel mainline gave line 7:
#          cat /proc/interrupts | grep meson-gpio-irqchip — irq32 hwirq tells
#          the channel (hwirq 7 = input 7; channel = position in 64-71 block).)
# After the box wakes (jumper GPIOAO_7->GND by user, or RTC backstop),
# `cat /sys/kernel/gxl_wake/exit` + dmesg give the EXP-D forensics.
#
# SMC-ARM STATUS 2026-12-13 07:0x: BL31 RE §6 CLOSED the wake-arm hunt NEGATIVE
# — the 0x82000042 handler is a STATUS_REG3 bit-8 sticky flag, NOT a reason arm,
# and NO AP-callable SMC arms any wake source. arm2/arm6 SMC writes are INERT
# for wake (arm2's ir_arm PIN_SEL mux is still a real CBUS write and stays
# meaningful; the SMC component does nothing). Press rounds are therefore pure
# EXP-A semantics — run arm0 FIRST.
#
# SAFETY: no board-side recovery net exists (wdt dies in suspend, proven
# 2026-12-12). BACKSTOP MODEL FINAL 2026-12-13 §23: datasheet-pinned TIMERA
# entry = 1 ms timebase x reload 10 = 10 ms per decrement => freeze(V) = V x
# 100 x 10 ms = V SECONDS (AO_DEBUG_REG2 unit is plain seconds; the old
# "~8 Hz / ms-wake" readings were logind latency eating the alarm budget
# before the driver's suspend-time rewrite — H1 with correct units).
# Backstop form: DRIVER PATH — plain `rtcwake -m no -s WAIT` before suspend
# (fixed ko rewrites remaining at entry; fires ~(WAIT-latency)s). WAIT<=60
# sits inside the serial-PROVEN fires zone (stage-1 board-C ~57s fired).
# The 03:3x pre-write V=8*WAIT form is RETIRED: wrong rate (fires 8x too
# late under V x 1 s) AND the ko pre-write path is the sole suspect behind
# the never-fired rungs (V=1024/V=32768 were both pre-writes; every fired
# rung was a driver write). Press rounds stay USER-PRESENT until the
# exp-f-prod 120 driver-path rung on board-B settles WINDOW vs path defect.
# CRITICAL: requires the FIXED vrtc ko (96027d8d, clear-on-disable live) —
# the old 985e62b9 leaves a stale alarm_time that re-arms or refuses at suspend.
# Verified FUNCTIONALLY below (arm->reg!=0, clear->reg==0), not by md5
# (initramfs trap: disk fixed + old-live is the exact brick configuration).
set -e

ARM=$1
WAIT=${2:-8}
KO=${KO:-/root/gxl-wake-test.ko}
LOG=/root/exp-ab.log

if [ "$ARM" != 0 ] && [ "$ARM" != 2 ] && [ "$ARM" != 6 ]; then
    echo "usage: exp-ab.sh <arm0|arm2|arm6> [wait_s]  (wait_s = backstop seconds, fires ~wait_s post-entry)"; exit 1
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
# RTC device resolved BY NAME (2026-12-13): a driver rebind registers it as
# rtc1+ (rtc core IDA never reuses 0 after a leaked release — proven on board-A),
# so hardcoding rtc0 is wrong on any board that had a bind/unbind cycle.
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
[ -n "$RTC" ] || { echo "FATAL: no meson-vrtc rtc device — module not loaded"; exit 1; }
echo "RTC device: $RTC"

# TRUST GATE (2026-12-13 03:3x, register-level — replaces the dmesg-marker probe):
# arm 300 s -> reg must go non-zero (0002 arm-time write; stock leaves 0),
# clear     -> reg must go 0    (0002-FIX clear; old 985e62b9 leaves stale count).
# One probe discriminates stock / old-patched / fixed-live. The FIXED clear is
# what keeps the driver-path backstop honest (stale alarm_time from this very
# probe would leak into the suspend write), so this gate is load-bearing.
[ -e /sys/kernel/gxl_wake/debug ] || { echo "FATAL: gxl-wake-test ko not live (no debug attr)"; exit 1; }
rtcwake -d /dev/$RTC -m no -s 300
sleep 1
REG_ARM=$(( $(cat /sys/kernel/gxl_wake/debug) ))
echo 0 > /sys/class/rtc/$RTC/wakealarm
sleep 1
REG_CLR=$(( $(cat /sys/kernel/gxl_wake/debug) ))
if [ "$REG_ARM" -ne 0 ] && [ "$REG_CLR" -eq 0 ]; then
    echo "VRTC live = FIXED (arm->reg $REG_ARM, clear->reg $REG_CLR) — pre-write backstop will survive"
else
    echo "FATAL: live vrtc fails the functional clear probe (arm=$REG_ARM clear=$REG_CLR)."
    echo "       arm==0 => STOCK live; clear!=0 => old-patched 985e62b9 live."
    echo "       Deploy the FIXED ko (96027d8d) + reboot first (initramfs-verified)."
    echo "       FORCE=1 overrides at the cost of a possible user power-cycle."
    echo 0 > /sys/class/rtc/$RTC/wakealarm
    [ "${FORCE:-0}" = 1 ] || exit 1
fi

echo "exit_reg before: $(cat /sys/kernel/gxl_wake/exit)"
if [ "$ARM" = 2 ]; then
    # EXP-B' REMOTE route: BL30 arms gpio_intc CHANNEL 1 for IRQ9. BL30 RE
    # §8 (2026-12-13): its arm fn ALSO ORs (pin+10) into PIN_SEL and
    # 7<<(4*ch) into the +0xc filter at suspend entry — a potential clobber
    # of our mux, settled empirically by the PRE/POST peeks below.
    # (board-A live fact: mainline already put the button on ch1 edge+falling.)
    echo 1 > /sys/kernel/gxl_wake/ir_arm
    echo "ir_arm done (dmesg | grep ir_arm for reg delta)"
fi
[ "$ARM" != 0 ] && echo "$ARM" > /sys/kernel/gxl_wake/arm

# backstop (DRIVER PATH, §23): arm the RTC alarm for WAIT s; the fixed ko's
# suspend-time rewrite lands remaining~(WAIT-latency) at detect_key entry and
# freeze(V)=V*1s => fires ~(WAIT-latency)s after entry. Press must land
# before that; early backstop-fire = invalid round, never a lost board.
rtcwake -d /dev/$RTC -m no -s "$WAIT"
echo "backstop: wakealarm +${WAIT}s (driver path, fires ~${WAIT}s post-entry)"

# BL30 WRITE CAPTURE (2026-12-13 05:4x, WIDENED 07:4x): diff gpio_intc regs
# across the freeze to see exactly what BL30 wrote at suspend entry.
# Window 1 (0xc1109880 x32): EDGE_POL/PIN_SEL0/PIN_SEL1/FILTER (+0x00..0x0c)
#   PLUS the drifting words at +0x40..+0x58 (0xc11098c0..0xc11098dc) which
#   change while awake (timer/PWM-like) => their PRE/POST delta is a FREE
#   domain-power probe: frozen across suspend = block loses power in deep
#   suspend (hard-wired GPIOAO wake line then must be a dedicated sampler,
#   not this block); still running = CBUS stays powered (latch plausible).
# Window 2 (0xc1109900 x24): covers 0xc1109940 = TIMER_MUX of the CBUS timer
#   block (timer_abcde@9940 — meson8 dtsi + BL30's own writes prove it, docs §15;
#   the §7/§11 "wake-handshake bit10" reading was WRONG — bit10 is the TIMERE
#   clock field). Awake baseline board-A: 0x000f310c = TIMERB 1MS periodic (BL30's
#   1 s suspend entry, reload 1000 @0x9948) + TIMERE 1US. PRE/POST value now =
#   second CBUS domain-power probe (TIMERB counter 0x9948 continuity), NOT a
#   wake arbiter — the press itself + exit nibble is the sole hard-wired-line arbiter.
if [ -e /sys/kernel/gxl_wake/peek ]; then
    echo "0xc1109880 32" > /sys/kernel/gxl_wake/peek
    echo "0xc1109900 24" > /sys/kernel/gxl_wake/peek
    echo "PRE-SUSPEND gpio_intc 0xc1109880 x32:"
    dmesg | grep -A4 'peek 0xc1109880 x32:' | tail -4
    echo "PRE-SUSPEND timer-window 0xc1109900 x24 (0xc1109940 TIMER_MUX = first word of +0040 line):"
    dmesg | grep -A3 'peek 0xc1109900 x24:' | tail -3
fi

echo "suspending $(date -Is)"
if ! systemctl suspend; then
    # With the fixed ko a refusal should NOT happen; if it does, a stale
    # elapsed alarm_time is live (old ko) — the trust gate missed it.
    echo "=== $(date -Is) SUSPEND REFUSED by logind — unexpected with driver-path"
    echo "    backstop (stale alarm_time? old ko live?). Button test INVALID — re-run."
    echo 0 > /sys/class/rtc/$RTC/wakealarm 2>/dev/null || true
    echo "=== DONE (refused)"
    exit 2
fi
# resumed (by press or by backstop)
# CRITICAL cleanup: if the PRESS woke the board, the backstop alarm is still
# pending — the RTC core re-arms it at resume (stale alarm_time -> next round's
# driver suspend-write lands a huge remaining -> early phantom wake or 0001
# refusal). Clear unconditionally the moment we are back.
echo 0 > /sys/class/rtc/$RTC/wakealarm 2>/dev/null || true
# VERDICT KEY: exit nibble 6 (POWER_KEY) or 2 (REMOTE = arm2 channel route)
# = button wake; 7 (AUTO) = backstop alarm wake (freeze(V)=V*1s, §23) —
# if no press happened, or the wake came well before WAIT s, the round was
# too short or the entry latency ate the budget (retry with bigger WAIT).
echo "=== $(date -Is) RESUMED boot_id=$(cat /proc/sys/kernel/random/boot_id)"
echo "exit after: $(cat /sys/kernel/gxl_wake/exit)"
if [ -e /sys/kernel/gxl_wake/peek ]; then
    echo "0xc1109880 32" > /sys/kernel/gxl_wake/peek
    echo "0xc1109900 24" > /sys/kernel/gxl_wake/peek
    echo "POST-RESUME gpio_intc 0xc1109880 x32:"
    dmesg | grep -A4 'peek 0xc1109880 x32:' | tail -4
    echo "POST-RESUME timer-window 0xc1109900 x24 (0xc1109940 TIMER_MUX = first word of +0040 line):"
    dmesg | grep -A3 'peek 0xc1109900 x24:' | tail -3
    echo "   (diff vs PRE-SUSPEND lines = what BL30 wrote at suspend entry;"
    echo "    TIMERB counter 0xc1109948 continuity across the freeze = CBUS domain-power probe)"
fi
echo "dmesg tail:"
dmesg | grep -iE "gxl_wake|bl30|resume|suspend" | tail -20
echo "=== DONE"
