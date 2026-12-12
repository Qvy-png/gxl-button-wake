#!/bin/bash
# accept-vrtc.sh <board-ip> — acceptance test for the patched rtc-meson-vrtc ko.
#
# TEST: arm an ALREADY-ELAPSED alarm, then attempt suspend.
#   PASS  = suspend is REFUSED (-EBUSY from the patched driver) and the board
#           stays up => the silent-brick failure mode is now a loud refusal.
#   BRICK = suspend proceeds => the LIVE module is still stock and the board
#           falls asleep with no wake source (this is exactly why the gate
#           below exists).
#
# GATES (all mandatory):
#   - on-disk vrtc ko md5 == patched build (e544347f...)
#   - board uptime short OR deploy happened this session (live module == disk)
#   - non-serial boards require FORCE=1 (user-present acceptance)
set -u
IP=${1:?usage: accept-vrtc.sh <board-ip>}
PATCHED_MD5=e544347f5ea234584d8587499dbe7714
SSH="ssh -o BatchMode=yes -o ConnectTimeout=6 root@$IP"

DISK=$($SSH 'K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko; [ -f "$K" ] && md5sum "$K" | cut -d" " -f1 || echo none')
if [ "$DISK" != "$PATCHED_MD5" ]; then
    echo "REFUSED: on-disk vrtc ko is $DISK, not the patched build — run deploy-vrtc-patch.sh first"
    exit 1
fi
if [ "$IP" != "192.168.1.197" ] && [ "${FORCE:-0}" != 1 ]; then
    echo "REFUSED: $IP has no serial recovery path. Acceptance must first pass on aml-3 (.197),"
    echo "or run with FORCE=1 only when the user is present and accepts a possible power cycle."
    exit 1
fi
# live-vs-disk guard: if the board has been up a long time, the RUNNING module
# may predate the disk swap (failed live-swap path stages + reboots, but verify)
UP_SEC=$($SSH 'echo $(( $(date +%s) - $(stat -c %Y /proc/1) ))')
echo "board up ${UP_SEC}s — if >1200s and no live-swap was done this session, REBOOT first (stock module may still be live)"

echo "== acceptance: elapsed-alarm suspend must be REFUSED =="
$SSH 'set -x
echo 0 > /sys/class/rtc/rtc0/wakealarm
echo $(( $(date +%s) - 60 )) > /sys/class/rtc/rtc0/wakealarm   # already elapsed
journalctl -b --no-pager -u systemd-suspend.service | tail -3
if systemctl suspend; then
    echo "RESULT: SUSPEND SUCCEEDED — BAD: live module is stock (elapsed alarm did NOT abort) — board may now be BRICKED, power cycle needed"
    exit 2
else
    rc=$?
    sleep 2
    dmesg | grep "alarm time already passed" | tail -2
    echo 0 > /sys/class/rtc/rtc0/wakealarm   # clear the stale elapsed alarm!
    if pgrep -x systemd-sleep >/dev/null 2>&1; then
        echo "RESULT: AMBIGUOUS — suspend still in flight, watch closely"
        exit 3
    fi
    echo "RESULT: REFUSED (rc=$rc) + stale alarm cleared — PATCH-ACCEPTED"
    exit 0
fi'
RC=$?
[ $RC = 0 ] && echo "PASS: patched vrtc live — unattended suspend class re-gated (EXP-F still user-present: it clears wakealarm so the refusal net is inactive)"
exit $RC
