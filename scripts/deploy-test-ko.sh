#!/bin/bash
# Deploy gxl-wake-test kit to a bench board and verify it is live.
# usage: deploy-test-ko.sh <board-ip>
# Requires: ssh root@<ip> working (BatchMode key).
set -e
IP=$1
[ -z "$IP" ] && { echo "usage: $0 <board-ip>"; exit 1; }
REPO="$(cd "$(dirname "$0")/.." && pwd)"
KO=${KO:-$(cd "$(dirname "$0")/.." && pwd)/artifacts/gxl-wake-test.ko}
[ -f "$KO" ] || KO=/home/qvy/.hermes/cache/scratch/gxl-wake-test.ko

KVER=$(ssh -o BatchMode=yes root@$IP 'uname -r')
echo "board kernel: $KVER"
case "$KVER" in
  7.2.15-edge-meson64) : ;;
  *) echo "WARN: ko vermagic is 7.2.15-edge-meson64 — board runs $KVER, insmod WILL refuse"; exit 1 ;;
esac

scp -q "$KO" root@$IP:/root/gxl-wake-test.ko
scp -q "$REPO/scripts/exp-ab.sh" root@$IP:/root/exp-ab.sh
ssh root@$IP 'chmod +x /root/exp-ab.sh
  # verify identity of the staged ko (never trust a stale /root copy)
  md5sum /root/gxl-wake-test.ko'
md5sum "$KO"

# load + immediate unload check: module must be inert and removable
ssh root@$IP 'insmod /root/gxl-wake-test.ko && sleep 1 \
  && cat /sys/kernel/gxl_wake/exit && cat /sys/kernel/gxl_wake/debug \
  && rmmod gxl_wake_test && echo KO-LOAD-OK'
echo DEPLOY-OK
