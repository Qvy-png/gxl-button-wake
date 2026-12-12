#!/bin/bash
# exp-f-prod.sh <board-ip> <seconds> — EXP-F in PRODUCTION form: plain
# `rtcwake -m no -s D` + suspend, NO gxl-wake-test.ko pre-write needed
# (patch 0002 programs the AO countdown at arm time — the vendor flow).
#
# This is the acceptance test for patches 0001+0002 and the gate that
# re-opens long-duration suspend experiments:
#   WAKE at ~D   => H1 (elapsed-window) CONFIRMED as root cause and FIXED;
#                   arm-time alarm survives to BL30 latch => long backstops
#                   become trustworthy for EXP-A/B button runs.
#   REFUSED      => suspend entry took > D s and 0001's -EBUSY net fired
#                   (patch works, D too small) — retry with larger D.
#   DARK         => patched ko was live and BL30 still never fired => H2/H3
#                   reopen (BL30 clobber / dead tick). Costs a power cycle.
#
# GATES (host side, before anything is armed):
#   - ssh reachable, on-disk vrtc ko md5 == patched build
#   - LIVE srcversion == disk (initramfs trap: uInitrd bundles its own copy;
#     a stock-live module turns this test into the exact brick it measures)
#   - D > 8 requires FORCE=1 (user-present doctrine until this test passes)
# The on-board body additionally proves the arm-time write actually ran
# (dynamic-debug marker) before attempting the freeze.
#
# Usage: exp-f-prod.sh 192.168.1.197 60   [FORCE=1 for D>8]
set -u
IP=${1:?usage: exp-f-prod.sh <board-ip> <seconds>}
D=${2:?usage: exp-f-prod.sh <board-ip> <seconds>}
PATCHED_MD5=985e62b99b6b2f35a1366766bb45ab45
SSH="ssh -o BatchMode=yes -o ConnectTimeout=6 root@$IP"

$SSH true || { echo "REFUSED: no ssh to $IP"; exit 1; }
DISK=$($SSH 'K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko; [ -f "$K" ] && md5sum "$K" | cut -d" " -f1 || echo none')
if [ "$DISK" != "$PATCHED_MD5" ]; then
    echo "REFUSED: on-disk vrtc ko is $DISK, not the patched build — run deploy-vrtc-patch.sh first"
    exit 1
fi
LIVE=$($SSH 'SL=$(cat /sys/module/rtc_meson_vrtc/srcversion 2>/dev/null); SD=$(modinfo -F srcversion /usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko 2>/dev/null); [ -n "$SL" ] && [ "$SL" = "$SD" ] && echo MATCH || echo "SKEW live=$SL disk=$SD"')
if [ "$LIVE" != "MATCH" ]; then
    echo "REFUSED: live vrtc module != on-disk patched ko ($LIVE). The initramfs copy wins at boot — redeploy with deploy-vrtc-patch.sh and reboot."
    exit 1
fi
if [ "$D" -gt 8 ] && [ "${FORCE:-0}" != 1 ]; then
    echo "REFUSED: d=${D}s >8s without FORCE=1 — this test is what PROVES long alarms fire; a loss costs a user power cycle. Run user-present with FORCE=1."
    exit 1
fi

# ---- on-board body (survives the ssh drop across suspend via setsid+nohup) ----
BODY=$(mktemp /tmp/exp-f-prod-body.XXXXXX)
cat >"$BODY" <<'EOF'
#!/bin/sh
set -e
D=$1
LOG=/root/exp-f-prod.log
exec >>"$LOG" 2>&1
echo "=== $(date -Is) EXP-F-PROD start d=$D"

[ -e /sys/class/rtc/rtc0/wakealarm ] || { echo "FATAL: no /sys/class/rtc/rtc0/wakealarm — vrtc module not loaded"; exit 1; }

# best-effort dyndbg: makes the 0002 arm-time marker visible AND captures the
# driver's alarm_secs prints (same forensics EXP-E wants)
if [ -w /sys/kernel/debug/dynamic_debug/control ]; then
    echo 'file rtc-meson-vrtc.c +p' > /sys/kernel/debug/dynamic_debug/control 2>/dev/null || true
    DYNDBG=1
else
    DYNDBG=0
    echo "WARN: dynamic_debug unavailable — arm-time marker check degraded (host srcversion gate still proves patched-live)"
fi

MARK_BEFORE=$(dmesg | grep -c "alarm armed at set time" || true)
echo 0 > /sys/class/rtc/rtc0/wakealarm
T_ARM=$(date +%s)
rtcwake -m no -s "$D"
RB=$(cat /sys/class/rtc/rtc0/wakealarm)
[ -n "$RB" ] || { echo "FATAL: wakealarm readback EMPTY after arm"; exit 1; }
sleep 1
MARK_AFTER=$(dmesg | grep -c "alarm armed at set time" || true)
if [ "$DYNDBG" = 1 ] && [ "$MARK_AFTER" -le "$MARK_BEFORE" ]; then
    echo "FATAL: dyndbg on but no 'alarm armed at set time' print — arm-time HW write did NOT run; ABORT before suspend"
    echo 0 > /sys/class/rtc/rtc0/wakealarm
    exit 1
fi
if [ "$MARK_AFTER" -gt "$MARK_BEFORE" ]; then MK=seen; else MK=dyndbg-off; fi
echo "armed: wakealarm=$RB t_arm=$T_ARM arm-time-marker=$MK"

BOOT_BEFORE=$(cat /proc/sys/kernel/random/boot_id)
echo "suspending $(date -Is)"
if ! systemctl suspend; then
    sleep 5   # logind returns early; let a real suspend start (v1 lesson)
    if pgrep -x systemd-sleep >/dev/null 2>&1; then
        echo "=== AMBIGUOUS: systemctl suspend returned non-zero but suspend still in flight — watch the board"
        exit 3
    fi
    dmesg | grep "alarm time already passed" | tail -2
    echo "=== $(date -Is) SUSPEND REFUSED — entry latency exceeded ${D}s (0001 net works). Retry with larger D."
    echo 0 > /sys/class/rtc/rtc0/wakealarm
    echo "=== DONE refused d=$D"
    exit 2
fi
# resumed
T_RESUME=$(date +%s)
SLEPT=$((T_RESUME - T_ARM))
BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)
[ "$BOOT_AFTER" = "$BOOT_BEFORE" ] \
    && echo "boot_id: same (RESUMED)" \
    || echo "boot_id: CHANGED — REBOOTED mid-test, check pstore"
# kernel ground truth for actual sleep duration (userspace wall includes entry latency)
ENTRY=$(dmesg | awk '/PM: suspend entry/{gsub(/[\[\]]/,"",$1); e=$1} END{print e}')
EXIT=$(dmesg | awk '/PM: suspend exit/{gsub(/[\[\]]/,"",$1); x=$1} END{print x}')
if [ -n "$ENTRY" ] && [ -n "$EXIT" ]; then
    ACTUAL=$(awk -v a="$ENTRY" -v b="$EXIT" 'BEGIN{printf "%.1f", b-a}')
    echo "kernel PM slept ${ACTUAL}s (userspace wall ${SLEPT}s, armed ${D}s)"
else
    ACTUAL=$SLEPT
    echo "PM stamps not found in dmesg; using wall ${SLEPT}s"
fi
awk -v a="$ACTUAL" -v d="$D" 'BEGIN{
    if (a >= d-3 && a <= d+20)
        print "verdict: ON-TIME — arm-time alarm latched by BL30 and fired at ~" d "s: H1 CONFIRMED, 0001+0002 VALIDATED";
    else if (a < d)
        print "verdict: EARLY (" a "s < " d "s) — phantom wake; investigate before trusting any duration";
    else
        print "verdict: LATE (" a "s > " d "s) — countdown drift / suspend-phase recompute issue; do NOT trust durations yet";
}'
if [ -e /sys/kernel/gxl_wake/exit ]; then
    echo "exit_reg after: $(cat /sys/kernel/gxl_wake/exit) (expect nibble 3=RTC or 7=AUTO/time_out = alarm wake)"
fi
dmesg | grep -iE "rtc-meson-vrtc|alarm|suspend exit|suspend entry|pm: " | tail -25
echo "=== DONE exp-f-prod d=$D slept=$SLEPT"
EOF

$SSH 'rm -f /root/exp-f-prod.log'
scp -q -o BatchMode=yes "$BODY" "root@$IP:/root/exp-f-prod-body.sh" || { echo "scp failed"; exit 1; }
rm -f "$BODY"
echo "== launching on-board EXP-F-prod (d=${D}s); polling up to $((D+240))s"
$SSH "setsid nohup sh /root/exp-f-prod-body.sh $D >/dev/null 2>&1 </dev/null &" 2>/dev/null || true

DEADLINE=$(( $(date +%s) + D + 240 ))
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
    sleep 5
    OUT=$($SSH 'grep -E "=== DONE|SUSPEND REFUSED|FATAL|AMBIGUOUS" /root/exp-f-prod.log 2>/dev/null | tail -3' 2>/dev/null) && {
        if echo "$OUT" | grep -qE "=== DONE|REFUSED|FATAL|AMBIGUOUS"; then
            echo "== board reachable, final log:"
            $SSH 'cat /root/exp-f-prod.log'
            echo "$OUT" | grep -q "DONE exp-f-prod" && { echo "== RESULT: COMPLETED — read verdict line above"; exit 0; }
            echo "$OUT" | grep -q "DONE refused"   && { echo "== RESULT: REFUSED — patch net works, D too small"; exit 2; }
            echo "== RESULT: FATAL/AMBIGUOUS — see log"; exit 3
        fi
    }
done
echo "== RESULT: DARK — board did not return within $((D+240))s. If gates confirmed patched-live, this is H2/H3 (BL30 clobber / dead tick): power cycle required, and long alarms remain untrusted."
exit 4
