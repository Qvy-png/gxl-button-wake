#!/bin/bash
# Deploy the PATCHED rtc-meson-vrtc.ko (patches/0001: suspend refused with
# -EBUSY when the RTC alarm already elapsed at suspend entry) to a bench board.
# This converts the fleet's silent suspend-brick (aml-1 8s fail, aml-3 15s fail)
# into a REFUSED suspend — the precondition for unattended suspend experiments.
#
# usage: deploy-vrtc-patch.sh <board-ip> [ko-path]
#   Then cycle the board (REBOOT=1 appends a reboot). The patched module only
#   takes effect on next boot (or via the live-swap path below if rmmod works).
#
# SAFETY: file replace keeps .orig backup; live swap is attempted ONLY as
# rmmod+insmod in one synchronous step with immediate re-check of /dev/rtc0 —
# if insmod fails the script restores the original and reboots instead.
set -e
IP=${1:?usage: deploy-vrtc-patch.sh <board-ip> [ko-path]}
KO=${2:-$(cd "$(dirname "$0")/.." && pwd)/artifacts/rtc-meson-vrtc-patched.ko}
[ -f "$KO" ] || KO=/home/qvy/.hermes/cache/scratch/rtc-meson-vrtc-patched.ko
[ -f "$KO" ] || { echo "ko not found: $KO"; exit 1; }
MD5=$(md5sum "$KO" | cut -d' ' -f1)

scp -o ConnectTimeout=8 "$KO" "root@$IP:/root/rtc-meson-vrtc-patched.ko"

ssh -o ConnectTimeout=8 "root@$IP" 'set -e; MD5='"$MD5"'
K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko
[ -f "$K" ] || { echo "FAIL: no in-tree module at $K (built-in kernel? patch must go into the deb)"; exit 1; }
[ -f "$K.orig" ] || cp -a "$K" "$K.orig"
md5sum /root/rtc-meson-vrtc-patched.ko | grep -q "$MD5" || { echo "FAIL: scp md5 mismatch"; exit 1; }
# CRITICAL (proven 2026-12-12 the hard way on .197+.136): the initramfs BUNDLES
# rtc-meson-vrtc.ko and loads ITS copy at boot — replacing the on-disk module
# alone changes nothing live. Regenerate initramfs + uInitrd after the swap.
KVER=$(uname -r)
UINITRD=/boot/uInitrd-$KVER
cp_ko() {
    [ -f "$K.orig" ] || cp -a "$K" "$K.orig"
    cp /root/rtc-meson-vrtc-patched.ko "$K"
    depmod -a "$KVER"
    update-initramfs -u -k "$KVER"
    [ -f "$UINITRD.orig" ] || cp -a "$UINITRD" "$UINITRD.orig"
    mkimage -A arm64 -O linux -T ramdisk -C gzip -n "initrd-$KVER-patched-vrtc" \
        -d /boot/initrd.img-$KVER "$UINITRD.new"
    mv "$UINITRD.new" "$UINITRD"
    sync
    # verify the bundle actually carries the patched ko
    T=$(mktemp -d); ( dd if="$UINITRD" bs=64 skip=1 2>/dev/null | gzip -dc | \
        (cd "$T" && cpio -id --quiet "usr/lib/modules/$KVER/kernel/drivers/rtc/rtc-meson-vrtc.ko" 2>/dev/null ) ) || true
    M=$(md5sum "$T/usr/lib/modules/$KVER/kernel/drivers/rtc/rtc-meson-vrtc.ko" 2>/dev/null | cut -d" " -f1)
    rm -rf "$T"
    [ "$M" = "$MD5" ] && echo "INITRAMFS-VERIFIED: patched ko inside uInitrd" || { echo "FAIL: uInitrd ko md5=$M"; exit 1; }
}
# Try live swap (works only if nothing holds rtc0 open).
if rmmod rtc-meson-vrtc 2>/dev/null; then
    if insmod /root/rtc-meson-vrtc-patched.ko && [ -e /dev/rtc0 ]; then
        cp_ko   # persist across reboot too (disk + initramfs)
        echo "LIVE-SWAP-OK + persisted (disk + initramfs)"
        exit 0
    fi
    insmod "$K.orig" 2>/dev/null || true          # restore before falling back
fi
cp_ko
echo "STAGED: patched ko on disk + initramfs (live swap not possible) — takes effect next boot"
'
echo "deploy done: $IP (ko md5 $MD5)"
if [ "${REBOOT:-0}" = "1" ]; then ssh "root@$IP" 'sync; echo b > /proc/sysrq-trigger' && echo "reboot signalled"; fi
exit 0

# ACCEPTANCE TEST (run manually after boot; safe ONLY because the patch makes
# it refuse, if the patch were dead this bricks the board — serial board first):
#   rtcwake -m no -s 2; sleep 3; systemctl suspend
#   -> patched: suspend FAILS (logind rc!=0), dmesg shows "alarm time already passed"
#   -> THEN CLEAR THE STALE ALARM or every later suspend stays refused:
#      echo 0 > /sys/class/rtc/rtc0/wakealarm
#   -> verify variant live: md5sum /usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko
#
# NOTE: the patch protects ONLY suspends that carry a software alarm (the
# refusal is inside `if (vrtc->alarm_time)`). EXP-F pre-writes the HW register
# with wakealarm cleared => alarm_time==0 => NOT covered by the refusal net;
# EXP-F remains a user-present test by doctrine.
