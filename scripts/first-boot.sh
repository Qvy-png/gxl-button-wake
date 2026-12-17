#!/bin/bash
# first-boot.sh <board-ip> [--deploy]
# One-shot recovery battery to run the MOMENT a dark bench board returns.
# Read-only by default: verifies every precondition the EXP queue needs and
# prints a verdict + next step. --deploy additionally stages the test ko and
# the patched rtc-meson-vrtc ko (via the existing deploy scripts).
#
# WHY: board-return windows are precious (user powers a box on, then may walk
# away). This compresses the ROADMAP "NEXT when a board returns" checklist
# into one command so a entry can go from "board up" to "EXP-F armed" fast.
set -u
IP=${1:?usage: first-boot.sh <board-ip> [--deploy]}
shift || true
DEPLOY=0
for a in "$@"; do [ "$a" = "--deploy" ] && DEPLOY=1; done

REPO="$(cd "$(dirname "$0")/.." && pwd)"
KO_TEST_MD5=2aaadbb9ac945ada8a316d1ac3d6824a
KO_VRTC_MD5=96027d8d6afddf2a5136eb97649d6263

# single ssh round-trip: the boards are flaky, minimize connections
OUT=$(ssh -o BatchMode=yes -o ConnectTimeout=6 "root@$IP" 'sh -s' <<'REMOTE'
echo "BOOT_ID=$(cat /proc/sys/kernel/random/boot_id)"
echo "BOOTED_AT=$(uptime -s)"
echo "KVER=$(uname -r)"
echo "LOAD=$(cat /proc/loadavg | cut -d" " -f1-3)"
# gpio-keys bound + AO_7 irq armed (Phase-0 gate)
grep -qE "meson-gpio-irqchip[[:space:]]+7[[:space:]]" /proc/interrupts \
  && echo "BUTTON_IRQ=armed" || echo "BUTTON_IRQ=MISSING"
grep -l gpio-keys /sys/class/input/input*/name >/dev/null 2>&1 \
  && echo "GPIO_KEYS=bound" || echo "GPIO_KEYS=MISSING"
# logind must NOT power the box off on a KEY_POWER event
grep -hE "^[[:space:]]*HandlePowerKey=ignore" /etc/systemd/logind.conf \
     /etc/systemd/logind.conf.d/*.conf 2>/dev/null | grep -q . \
  && echo "POWERKEY=ignore" || echo "POWERKEY=DANGEROUS"
# vrtc module + rtc0 (no rtc0 = every suspend is a guaranteed brick)
RTC=$(for r in /sys/class/rtc/rtc*; do grep -q meson-vrtc "$r/name" 2>/dev/null && basename "$r"; done | head -1)
[ -n "$RTC" ] && echo "RTC0=present($RTC)" || echo "RTC0=MISSING"
lsmod | grep -q "^rtc_meson_vrtc" && echo "VRTC=loaded" || echo "VRTC=not-loaded"
echo "WAKEALARM=[$(cat /sys/class/rtc/$RTC/wakealarm 2>/dev/null)]"
# which vrtc variant is on disk (patched ko converts silent brick -> refusal)
K=/usr/lib/modules/$(uname -r)/kernel/drivers/rtc/rtc-meson-vrtc.ko
[ -f "$K" ] && echo "VRTC_DISK_MD5=$(md5sum "$K" | cut -d" " -f1)" || echo "VRTC_DISK_MD5=none"
# LIVE-vs-DISK skew: the initramfs bundles its own copy and loads IT at boot
# (2026-12-12 lesson: disk patched + initramfs stock = stock live, silent brick).
# The old srcversion comparison was VACUOUS (neither stock nor patched ko
# carries a srcversion in .modinfo — both empty => always "matches").
# FUNCTIONAL probe instead: patch 0002 writes the HW countdown at ALARM-SET
# time, so arming a far-future alarm and grepping the dev_dbg marker tells
# patched-live from stock-live WITHOUT suspending (alarm cleared after;
# harmless while awake — vrtc has no IRQ).
D=/sys/kernel/debug/dynamic_debug/control
if echo "file rtc-meson-vrtc.c +p" > "$D" 2>/dev/null; then
    echo 0 > /sys/class/rtc/$RTC/wakealarm 2>/dev/null
    rtcwake -d /dev/$RTC -m no -s 300 2>/dev/null
    sleep 1
    if dmesg | grep -q "alarm armed at set time"; then echo "VRTC_LIVE=patched"
    else echo "VRTC_LIVE=stock"; fi
    echo 0 > /sys/class/rtc/$RTC/wakealarm 2>/dev/null
    echo "file rtc-meson-vrtc.c -p" > "$D" 2>/dev/null
else
    echo "VRTC_LIVE=unprobed"
fi
# phy-relink hook (post-resume network self-recovery)
[ -f /usr/lib/systemd/system-sleep/10-phy-relink ] \
  && echo "PHY_RELINK=deployed" || echo "PHY_RELINK=MISSING"
# sleep policy gate
grep -h AllowSuspend /etc/systemd/sleep.conf /etc/systemd/sleep.conf.d/*.conf 2>/dev/null \
  | grep -v "^#" | tr -d " " | paste -sd, - | sed "s/^/SLEEP_CONF=/"
# cpu-boost must stay disabled fleet-wide (clock policy)
ls /sys/firmware/devicetree/base/cpu-boost >/dev/null 2>&1 \
  && echo "BOOST_NODE=present($(cat /sys/firmware/devicetree/base/cpu-boost/status 2>/dev/null | tr -d "\0"))" \
  || echo "BOOST_NODE=absent"
# test ko staged?
[ -f /root/gxl-wake-test.ko ] && echo "KO_TEST_STAGED=$(md5sum /root/gxl-wake-test.ko | cut -d" " -f1)" || echo "KO_TEST_STAGED=no"
REMOTE
) || { echo "FATAL: ssh to $IP failed (board not up or not root-ssh-able)"; exit 1; }

echo "== first-boot battery: $IP =="
echo "$OUT"
FAIL=0
v(){ k=$(echo "$OUT" | grep "^$1=" | head -1 | cut -d= -f2-)
     case "$k" in *MISSING*|*DANGEROUS*|none|no) echo "FAIL $1=$k"; FAIL=1;; *) echo " ok  $1=$k";; esac; }
v BUTTON_IRQ; v GPIO_KEYS; v POWERKEY; v RTC0; v PHY_RELINK
case "$OUT" in *"VRTC=not-loaded"*|*"RTC0=MISSING"*) echo "FAIL VRTC module not live"; FAIL=1;; esac
# skew gate: patched on disk but STOCK live = initramfs copy won the boot
# (or no reboot happened after a staged deploy) — the trap that bricked board-C/.136
DISKMD5=$(echo "$OUT" | grep '^VRTC_DISK_MD5=' | cut -d= -f2)
LIVEV=$(echo "$OUT" | grep '^VRTC_LIVE=' | cut -d= -f2)
if [ "$DISKMD5" = "$KO_VRTC_MD5" ] && [ "$LIVEV" = "stock" ]; then
    echo "FAIL live vrtc is STOCK while disk is patched (initramfs trap / no reboot) — rerun deploy-vrtc-patch.sh + reboot"; FAIL=1
elif [ "$LIVEV" = "unprobed" ]; then
    echo "WARN VRTC_LIVE unprobed (no dyndbg?) — accept-vrtc.sh will refuse without FORCE"
fi
# exact-token match: AllowSuspendThenHibernate=no must NOT trip this check
case "$OUT" in *"AllowSuspend=no"*) echo "FAIL AllowSuspend=no still set somewhere"; FAIL=1;; esac
case "$OUT" in *"BOOST_NODE=present(disabled)"*|*"BOOST_NODE=absent"*) : ;; *) echo "FAIL cpu-boost NOT disabled"; FAIL=1;; esac
case "$OUT" in *"WAKEALARM=[]"*|*"WAKEALARM=[0]"*) : ;; *) echo "WARN stale wakealarm armed — clear before any suspend test";; esac

if [ "$DEPLOY" = 1 ] && [ "$FAIL" = 0 ]; then
    # journald persistence: the volatile journal silently destroyed the .178
    # wdt-check boot forensics (2026-12-12) — a board that wakes-in-ms then
    # crashes/resumes leaves NO trace without it. Cap 50M (1GB-RAM boxes).
    echo "== enabling persistent journald (50M cap) =="
    ssh -o BatchMode=yes -o ConnectTimeout=6 "root@$IP" \
      'mkdir -p /etc/systemd/journald.conf.d /var/log/journal && printf "[Journal]\nStorage=persistent\nSystemMaxUse=50M\n" > /etc/systemd/journald.conf.d/90-persistent.conf && journalctl --flush' \
      && echo "JOURNALD=persistent" || echo "WARN journald persist enable failed"
    echo "== deploying kits =="
    "$REPO/scripts/deploy-test-ko.sh" "$IP" || { echo "FAIL test-ko deploy"; exit 1; }
    "$REPO/scripts/deploy-vrtc-patch.sh" "$IP" || { echo "FAIL vrtc deploy"; exit 1; }
    echo "deploy done — verify VRTC_DISK_MD5=$KO_VRTC_MD5 took effect (live swap or reboot), then run accept-vrtc.sh"
elif [ "$DEPLOY" = 1 ]; then
    echo "REFUSED deploy: fix FAIL lines first"
else
    echo "verdict: $([ $FAIL = 0 ] && echo ALL-GREEN || echo SEE-FAILS)"
    echo "next: rerun with --deploy, then scripts/accept-vrtc.sh $IP (serial board preferred)"
fi
exit $FAIL
