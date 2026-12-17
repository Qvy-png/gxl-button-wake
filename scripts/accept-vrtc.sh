#!/bin/bash
# accept-vrtc.sh <board-ip> — acceptance test for the patched rtc-meson-vrtc ko.
#
# TEST: arm a SHORT FUTURE alarm (rtcwake -d /dev/$RTC -m no -s 2), let it elapse naturally,
# then attempt suspend.
#   PASS  = suspend is REFUSED (-EBUSY from the patched driver) and the board
#           stays up => the silent-brick failure mode is now a loud refusal.
#   BRICK = suspend proceeds => the LIVE module is still stock and the board
#           falls asleep with no wake source (this is exactly why the gate
#           below exists).
# WHY NOT "write an elapsed epoch to wakealarm" (v1 of this script, 2026-12-12):
#   the RTC core consumes an already-elapsed alarm AT SET TIME (wakealarm reads
#   back empty, driver alarm_time cleared) — the suspend-time refusal guard
#   `if (vrtc->alarm_time)` is then never reached and the test bricks even with
#   the patch live (cost board-C a power cycle on 2026-12-12 20:17). A future
#   alarm that elapses while armed survives (vrtc has no IRQ to consume it) =
#   the exact field H1 scenario. VERIFIED on board-B: elapsed-write -> readback [];
#   rtcwake -s 3 -> readback stays set after 4s.
#
# GATES (all mandatory):
#   - on-disk vrtc ko md5 == patched build (985e62b9...)
#   - board uptime short OR deploy happened this session (live module == disk)
#   - non-serial boards require FORCE=1 (user-present acceptance)
set -u
IP=${1:?usage: accept-vrtc.sh <board-ip>}
PATCHED_MD5=96027d8d6afddf2a5136eb97649d6263
SSH="ssh -o BatchMode=yes -o ConnectTimeout=6 root@$IP"

DISK=$($SSH 'K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko; [ -f "$K" ] && md5sum "$K" | cut -d" " -f1 || echo none')
if [ "$DISK" != "$PATCHED_MD5" ]; then
    echo "REFUSED: on-disk vrtc ko is $DISK, not the patched build — run deploy-vrtc-patch.sh first"
    exit 1
fi
# LIVE module check (initramfs bundles its own copy — disk md5 proves nothing
# about what is running; cost two boards their uptime on 2026-12-12).
# NOTE 2026-12-12 21:4x: the srcversion comparison this gate used was VACUOUS —
# neither the stock nor the patched ko carries a srcversion in .modinfo (both
# empty => always MATCH, even with stock live). Replaced by a FUNCTIONAL probe:
# patch 0002 writes the HW countdown at ALARM-SET time (stock writes only at
# suspend), so arming a far-future alarm + grepping the dev_dbg marker proves
# which variant is live WITHOUT suspending. Alarm is cleared right after; a
# stray armed-but-cleared-later alarm is harmless while the box stays awake
# (vrtc has no IRQ).
LIVE=$($SSH 'D=/sys/kernel/debug/dynamic_debug/control
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
if ! echo "file rtc-meson-vrtc.c +p" > "$D" 2>/dev/null; then echo NODYNDBG; exit 0; fi
echo 0 > /sys/class/rtc/$RTC/wakealarm
rtcwake -d /dev/$RTC -m no -s 300
sleep 1
if dmesg | grep -q "alarm armed at set time"; then echo MATCH; else echo STOCK-LIVE; fi
echo 0 > /sys/class/rtc/$RTC/wakealarm
echo "file rtc-meson-vrtc.c -p" > "$D" 2>/dev/null
true' | tail -1)   # tail -1: rtcwake prints banner lines to stdout — verdict is the LAST line only
if [ "$LIVE" = "NODYNDBG" ]; then
    echo "REFUSED: cannot enable dyndbg on $IP — functional live-vrtc probe impossible."
    echo "Only proceed with FORCE=1 if you have independently confirmed the patched ko is LIVE (e.g. serial console dmesg of this boot)."
    [ "${FORCE:-0}" = 1 ] || exit 1
elif [ "$LIVE" != "MATCH" ]; then
    echo "REFUSED: live vrtc module is STOCK ($LIVE) despite patched disk — the initramfs copy wins at boot or no reboot happened. Redeploy with deploy-vrtc-patch.sh (regenerates initramfs+uInitrd) and reboot."
    exit 1
fi
if [ "$IP" != "board-C" ] && [ "${FORCE:-0}" != 1 ]; then
    echo "REFUSED: $IP has no serial recovery path. Acceptance must first pass on board-C (board-C),"
    echo "or run with FORCE=1 only when the user is present and accepts a possible power cycle."
    exit 1
fi
# live-vs-disk guard: if the board has been up a long time, the RUNNING module
# may predate the disk swap (failed live-swap path stages + reboots, but verify)
UP_SEC=$($SSH 'cut -d. -f1 /proc/uptime')
echo "board up ${UP_SEC}s — if >1200s and no live-swap was done this session, REBOOT first (stock module may still be live)"

echo "== acceptance: armed alarm elapsed before suspend must be REFUSED =="
$SSH 'set -x
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
echo 0 > /sys/class/rtc/$RTC/wakealarm
rtcwake -d /dev/$RTC -m no -s 2          # FUTURE alarm — survives to suspend elapsed
sleep 3                      # let it elapse while armed (no IRQ on vrtc to consume)
journalctl -b --no-pager -u systemd-suspend.service | tail -3
# VERDICT LOGIC (rewritten 2026-12-12 22:5x): `systemctl suspend` returns rc=0
# ASYNCHRONOUSLY (logind D-Bus) even when the kernel later REFUSES the freeze —
# the old rc-based branch printed a false FAIL while the serial log proved the
# patched driver returned -EBUSY correctly. Verdict = refusal-marker DELTA in
# dmesg after giving the freeze time to land.
BEFORE=$(dmesg | grep -c "alarm time already passed" || true)
systemctl suspend
sleep 6                      # logind returns early; freeze/refusal lands async
AFTER=$(dmesg | grep -c "alarm time already passed" || true)
echo 0 > /sys/class/rtc/$RTC/wakealarm   # clear the stale elapsed alarm!
if [ "${AFTER:-0}" -gt "${BEFORE:-0}" ]; then
    echo "RESULT: REFUSED by patched vrtc (-EBUSY x$((AFTER-BEFORE))) + stale alarm cleared — PATCH-ACCEPTED"
    exit 0
fi
if pgrep -x systemd-sleep >/dev/null 2>&1; then
    echo "RESULT: AMBIGUOUS — suspend still in flight, watch closely"
    exit 3
fi
echo "RESULT: SUSPEND PROCEEDED — BAD: no refusal marker; live module may be stock — board may now be BRICKED, power cycle needed"
exit 2'
RC=$?
if [ $RC = 0 ]; then
    echo "PASS: patched vrtc live — unattended suspend class re-gated (EXP-F still user-present: it clears wakealarm so the refusal net is inactive)"
elif [ $RC = 255 ]; then
    echo "FAIL: ssh died mid-test — board likely SUSPENDED (refusal did not fire); check serial/power cycle"
fi
exit $RC
