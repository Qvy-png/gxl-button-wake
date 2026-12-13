#!/usr/bin/env bash
# m4-watch.sh <ip> [deadline_epoch] — poll a board awaiting its M4-predicted self-wake,
# then dump the freeze-duration forensics that pin the VRTC tick rate.
#
# Context (ROADMAP 01:39 tick): .136 suspended with ko `debug` pre-write V=32768 into
# the VRTC countdown reg 0xc81000a8. Model M4 (tick ~8 Hz) predicts self-wake at
# entry+4096 s (~68 min); 1-Hz theory predicts ~9 h dark; field-width theory predicts
# never. First ping-back + the board's own PM stamps = the rate proof.
#
# On return: prints ALIVE wall-clock time, then the boot-0 kernel journal lines for
# PM suspend entry/exit (span = freeze duration; rate = V/span), the 0002 arm-time
# markers, and the V=8 rung spans from the same boot (independent re-read queued at
# 02:1x tick). Exit 0 = board returned, 1 = deadline passed still dark.
set -u
IP=${1:-192.168.1.136}
DEADLINE=${2:-$(( $(date +%s) + 4200 ))}
LOG=/home/qvy/.hermes/cache/scratch/m4-watch-${IP}.log
: > "$LOG"
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  if ping -c1 -W1 "$IP" >/dev/null 2>&1; then
    echo "ALIVE $(date '+%F %T')" | tee -a "$LOG"
    sleep 8   # let userspace settle after resume
    ssh -o BatchMode=yes -o ConnectTimeout=15 root@"$IP" '
      echo "boot: $(uname -r) uptime=$(cut -d. -f1 /proc/uptime)s"
      echo "--- PM + vrtc markers (boot 0) ---"
      journalctl -k -b 0 --no-pager 2>/dev/null | grep -E "PM: suspend (entry|exit)|alarm armed at set time|already passed|rtc_alarm_disable|refus" | tail -60
      echo "--- wakealarm now ---"
      cat /sys/class/rtc/rtc0/wakealarm 2>/dev/null
      echo "--- alarm reg readout needs ko; skip ---"
    ' 2>&1 | tee -a "$LOG"
    exit 0
  fi
  sleep 15
done
echo "TIMEOUT $(date '+%F %T') — $IP never returned (M4 falsified or wake failed; power cycle owed)" | tee -a "$LOG"
exit 1
