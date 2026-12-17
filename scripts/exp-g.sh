#!/bin/bash
# exp-g.sh <board-ip> [--prewrite V] — EXP-G: settle the alarm-UNITS model M2
# (countdown reg 0xc81000a8 consumed as ~32.768 kHz ENTRYS, not seconds) and the
# board-C-vs-board-A contradiction (EXP-F 60s DARK on board-C vs ms-wakes on board-A/board-B).
#
# WHY board-C ONLY (with serial): both stages can end DARK; the UART log is the
# verdict either way (ms-wake + resume logs = woke-and-crashed class; silence =
# never fired). USER-PRESENT REQUIRED (power adapter in hand) — FORCE=1 enforces.
#
# STAGE 1 (default): plain `rtcwake -d /dev/$RTC -m no -s 60` + suspend (EXP-F rerun WITH
#   UART forensics this time).
#   M2 predicts: wake in ~2ms (60 entries), board survives -> EXP-F's DARK was
#     candidate (a): woke-in-ms + resume crash on marginal board-C silicon.
#   Seconds model predicts: DARK again (already observed once).
#   UART during the window is the discriminator: 'Enabling non-boot CPUs' =
#   it DID wake; pure silence = never fired.
#
# STAGE 2 (--prewrite V): clear wakealarm (patched driver SKIPS its suspend
#   write when alarm_time==0 — source-proven 17:1x), write V directly to the
#   ko `debug` attr, suspend immediately. No RTC backstop possible (rtcwake's
#   0002 arm-time write would clobber V — same register).
#   V=32768: M2 predicts ~1.0s freeze; seconds theory predicts 9h DARK.
#   This is the clean rate proof: measured freeze ~= V/32768 s => M2 CONFIRMED
#   and the 0003 candidate (secs->entries x32768 conversion) is unblocked.
#   NOTE: pre-write latching into BL30 is itself unproven (that is EXP-F's ko
#   form question); DARK with a small V => pre-write does not latch OR M2 dead —
#   read the UART + try Stage 1 to discriminate.
#
# GATES: ssh up; on-disk vrtc md5 == patched; FUNCTIONAL live-patched probe
#   (0002 marker); gxl-wake-test ko live (Stage 2 needs /sys/kernel/gxl_wake/debug);
#   FORCE=1 mandatory (user-present doctrine).
#
# Usage: FORCE=1 exp-g.sh board-C            # Stage 1
#        FORCE=1 exp-g.sh board-C --prewrite 32768   # Stage 2
# BEFORE RUNNING: arm UART capture (one process per port!):
#   stty -F /dev/ttyUSB0 115200 raw -echo -hupcl
#   (tracked bg) python3 -u -c "import sys;[sys.stdout.write(open('/dev/ttyUSB0','rb').read(1).decode('latin1')) for _ in iter(lambda:0,1)]" > ~/exp-g-uart.log
#   (or the skill's timeout-cat pattern) — Amlogic prints NOTHING after boot,
#   so the capture MUST be running before the freeze.
set -u
IP=${1:?usage: exp-g.sh <board-ip> [--prewrite V]}
MODE=${2:-stage1}
V=${3:-}
PATCHED_MD5=96027d8d6afddf2a5136eb97649d6263
SSH="ssh -o BatchMode=yes -o ConnectTimeout=6 root@$IP"

[ "${FORCE:-0}" = 1 ] || { echo "REFUSED: EXP-G can end DARK by design — run user-present with serial capture armed, then FORCE=1."; exit 1; }
$SSH true || { echo "REFUSED: no ssh to $IP"; exit 1; }
DISK=$($SSH 'K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko; [ -f "$K" ] && md5sum "$K" | cut -d" " -f1 || echo none')
[ "$DISK" = "$PATCHED_MD5" ] || { echo "REFUSED: on-disk vrtc ko $DISK != patched — run deploy-vrtc-patch.sh + reboot first"; exit 1; }
LIVE=$($SSH 'D=/sys/kernel/debug/dynamic_debug/control
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
if ! echo "file rtc-meson-vrtc.c +p" > "$D" 2>/dev/null; then echo NODYNDBG; exit 0; fi
echo 0 > /sys/class/rtc/$RTC/wakealarm
rtcwake -d /dev/$RTC -m no -s 300
sleep 1
if dmesg | grep -q "alarm armed at set time"; then echo MATCH; else echo STOCK-LIVE; fi
echo 0 > /sys/class/rtc/$RTC/wakealarm
echo "file rtc-meson-vrtc.c -p" > "$D" 2>/dev/null
true' | tail -1)
[ "$LIVE" = "MATCH" ] || { echo "REFUSED: live vrtc probe = $LIVE (need patched-live)"; exit 1; }

if [ "$MODE" = "--prewrite" ]; then
    [ -n "$V" ] || { echo "usage: --prewrite V"; exit 1; }
    $SSH '[ -e /sys/kernel/gxl_wake/debug ]' || { echo "REFUSED: gxl-wake-test ko not live (no /sys/kernel/gxl_wake/debug) — deploy-test-ko.sh first"; exit 1; }
    BODY=$(mktemp /tmp/exp-g-body.XXXXXX)
    cat >"$BODY" <<'EOF'
#!/bin/sh
# Stage 2: pre-write V, no RTC alarm (driver suspend-write skipped when alarm_time==0)
D=$1
LOG=/root/exp-g.log
exec >>"$LOG" 2>&1
echo "=== $(date -Is) EXP-G stage2 prewrite V=$D"
[ -e /sys/kernel/gxl_wake/debug ] || { echo "FATAL: ko debug attr gone"; exit 1; }
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
[ -n "$RTC" ] || { echo "FATAL: no meson-vrtc rtc device"; exit 1; }
echo 0 > /sys/class/rtc/$RTC/wakealarm
echo "$D" > /sys/kernel/gxl_wake/debug
RB=$(cat /sys/kernel/gxl_wake/debug)
echo "debug reg: wrote $D readback $RB (must be 0x$(printf '%x' "$D") — latch-while-awake proven 23:5x entry)"
[ "$RB" = "0x$(printf '%08x' "$D")" ] || { echo "FATAL: readback mismatch — ABORT"; echo 0 > /sys/kernel/gxl_wake/debug; exit 1; }
BOOT_BEFORE=$(cat /proc/sys/kernel/random/boot_id)
echo "suspending $(date -Is)"
systemctl suspend
sleep 6
BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)
[ "$BOOT_AFTER" = "$BOOT_BEFORE" ] && echo "boot_id: same (RESUMED)" || echo "boot_id: CHANGED — rebooted"
ENTRY=$(dmesg | awk '/PM: suspend entry/{gsub(/[\[\]]/,"",$2); e=$2} END{print e}')
EXIT=$(dmesg  | awk '/PM: suspend exit/{gsub(/[\[\]]/,"",$2); x=$2} END{print x}')
if [ -n "$ENTRY" ] && [ -n "$EXIT" ]; then
    ACTUAL=$(awk -v a="$ENTRY" -v b="$EXIT" 'BEGIN{printf "%.3f", b-a}')
    echo "entry->exit span ${ACTUAL}s for V=$D (resume overhead ~0.2-1.4s sits on top of the countdown)"
    awk -v a="$ACTUAL" -v v="$D" 'BEGIN{
        t32=v/32768; t8=v/8;
        printf "countdown predictions: 32.768kHz=%.3fs  8Hz=%.1fs  1Hz=%ds\n", t32, t8, v;
        d32=a-t32; d8=a-t8; ds=a-v;
        if (d32<0) d32=-d32; if (d8<0) d8=-d8; if (ds<0) ds=-ds;
        if (d32<=d8 && d32<=ds) print "verdict: closest to 32.768kHz model (M2)";
        else if (d8<=ds) print "verdict: closest to 8Hz model (M4)";
        else print "verdict: closest to 1Hz seconds model"}'
fi
echo "exit_reg: $(cat /sys/kernel/gxl_wake/exit 2>/dev/null) (nibble 3/7 = alarm-family)"
echo 0 > /sys/kernel/gxl_wake/debug
dmesg | grep -iE "rtc-meson-vrtc|alarm|suspend exit|suspend entry" | tail -20
echo "=== DONE exp-g stage2 V=$D"
EOF
    DVAL=$V
else
    BODY=$(mktemp /tmp/exp-g-body.XXXXXX)
    cat >"$BODY" <<'EOF'
#!/bin/sh
# Stage 1: plain 60s alarm rerun with UART as the witness
D=$1
LOG=/root/exp-g.log
exec >>"$LOG" 2>&1
echo "=== $(date -Is) EXP-G stage1 d=$D (UART capture MUST be running)"
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
[ -n "$RTC" ] || { echo "FATAL: no meson-vrtc rtc device"; exit 1; }
echo 0 > /sys/class/rtc/$RTC/wakealarm
rtcwake -d /dev/$RTC -m no -s "$D"
echo "suspending $(date -Is)"
systemctl suspend
sleep 6
ENTRY=$(dmesg | awk '/PM: suspend entry/{gsub(/[\[\]]/,"",$2); e=$2} END{print e}')
EXIT=$(dmesg  | awk '/PM: suspend exit/{gsub(/[\[\]]/,"",$2); x=$2} END{print x}')
if [ -n "$ENTRY" ] && [ -n "$EXIT" ]; then
    ACTUAL=$(awk -v a="$ENTRY" -v b="$EXIT" 'BEGIN{printf "%.3f", b-a}')
    echo "entry->exit span ${ACTUAL}s for a ${D}s alarm (overhead ~0.2-1.4s on top of countdown)"
    awk -v a="$ACTUAL" -v v="$D" 'BEGIN{
        t32=v/32768; t8=v/8;
        printf "countdown predictions: 32.768kHz=%.3fs  8Hz=%.1fs  1Hz=%ds\n", t32, t8, v;
        d32=a-t32; d8=a-t8; ds=a-v;
        if (d32<0) d32=-d32; if (d8<0) d8=-d8; if (ds<0) ds=-ds;
        if (d32<=d8 && d32<=ds) print "verdict: closest to 32.768kHz model (M2)";
        else if (d8<=ds) print "verdict: closest to 8Hz model (M4)";
        else print "verdict: closest to 1Hz seconds model"}'
fi
echo "exit_reg: $(cat /sys/kernel/gxl_wake/exit 2>/dev/null)"
dmesg | grep -iE "rtc-meson-vrtc|alarm|suspend exit|suspend entry" | tail -20
echo "=== DONE exp-g stage1 d=$D"
EOF
    DVAL=60
fi

$SSH 'rm -f /root/exp-g.log'
scp -q -o BatchMode=yes "$BODY" "root@$IP:/root/exp-g-body.sh" || { echo "scp failed"; exit 1; }
rm -f "$BODY"
echo "== launching EXP-G on $IP (d/prewrite=$DVAL); host polls 300s — WATCH THE UART LOG LIVE for the ms-wake-vs-silence verdict"
$SSH "setsid nohup sh /root/exp-g-body.sh $DVAL >/dev/null 2>&1 </dev/null &" 2>/dev/null || true
DEADLINE=$(( $(date +%s) + 300 ))
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
    sleep 5
    OUT=$($SSH 'grep -E "=== DONE|FATAL|verdict" /root/exp-g.log 2>/dev/null | tail -4' 2>/dev/null) && {
        if echo "$OUT" | grep -qE "=== DONE|FATAL"; then
            echo "== board reachable, full log:"
            $SSH 'cat /root/exp-g.log'
            echo "== RESULT: COMPLETED — combine with UART verdict (resume logs vs silence)"
            exit 0
        fi
    }
done
echo "== RESULT: DARK at +300s — read the UART capture: resume logs = woke-and-crashed (candidate a); silence = countdown never fired (M2 board-dependent / pre-write no-latch). Power cycle to recover."
exit 4
