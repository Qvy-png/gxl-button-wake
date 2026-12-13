#!/usr/bin/env bash
# Turnkey USER-PRESENT press battery: runs the EXP-A/B rounds back-to-back on a
# bench board so the live session is one command + N physical presses.
#
# usage: press-battery.sh <ip> [wait_s] ["arm0 arm2 arm6"]
#   wait_s  backstop ceiling per round (ko pre-write V=8*WAIT; fires AT OR
#           BEFORE wait_s under the >=8Hz rate floor — early wake = invalid
#           round, board-safe). Default 60. Ceiling 4095 (T1 15-bit field).
#   modes   round order; default "arm0 arm2 arm6" — arm0 FIRST per BL31 RE §6
#           (2026-12-13: no AP-callable SMC arms a wake source, so the arm2/
#           arm6 SMC component is INERT and every round is EXP-A semantics;
#           arm2 kept for its ir_arm PIN_SEL mux delta, arm6 as control).
#
# Each round = one suspend. The user shorts GPIOAO_7->GND (docs/button-test-guide.md)
# AFTER the FROZEN prompt. Verdict key: exit nibble 2=REMOTE-wake, 6=POWER_KEY-wake,
# 7=backstop/tick wake (round invalid — retry with bigger wait_s), 0=no wake rewrite.
#
# PREFLIGHT GATES (abort before wasting a press):
#  - board pings, kernel 7.2.15-edge-meson64
#  - /root/gxl-wake-test.ko md5 == ir_arm build (auto re-stages via deploy-test-ko.sh)
#  - exp-ab.sh staged to /root
# The per-round vrtc TRUST GATE lives inside exp-ab.sh (register-level arm/clear
# probe) — a board with old/stock vrtc live aborts there, before the freeze.
#
# SAFETY: rounds stay user-present until the V=1024 rung passes on .136 (T2
# "mid-range values never fire" is not yet excluded — a lost wake = power cycle).
# If a round does not return within wait_s+240s the battery ABORTS (board likely
# stuck in suspend — needs physical power cycle; do not re-run against it).
set -u

IP=${1:?usage: press-battery.sh <ip> [wait_s] ["arm0 arm2 arm6"]}
WAIT=${2:-60}
MODES=${3:-"arm0 arm2 arm6"}
REPO="$(cd "$(dirname "$0")/.." && pwd)"
KO_MD5=2aaadbb9ac945ada8a316d1ac3d6824a   # ir_arm build (ROADMAP 05:1x ledger)
SSH="ssh -o BatchMode=yes -o ConnectTimeout=6 root@$IP"

say() { echo "[$(date +%H:%M:%S)] $*"; }

# ---------- preflight ----------
ping -c1 -W1 "$IP" >/dev/null 2>&1 || { say "FATAL: $IP dark"; exit 1; }
KVER=$($SSH 'uname -r') || { say "FATAL: ssh dead"; exit 1; }
[ "$KVER" = 7.2.15-edge-meson64 ] || { say "FATAL: kernel $KVER (ko vermagic mismatch)"; exit 1; }
STAGED=$($SSH 'md5sum /root/gxl-wake-test.ko 2>/dev/null | cut -d" " -f1' || true)
if [ "$STAGED" != "$KO_MD5" ]; then
    say "staging ko + exp-ab.sh (found ${STAGED:-none})"
    bash "$REPO/scripts/deploy-test-ko.sh" "$IP" >/dev/null || { say "FATAL: deploy failed"; exit 1; }
fi
$SSH 'test -f /root/exp-ab.sh' || scp -q "$REPO/scripts/exp-ab.sh" root@$IP:/root/
$SSH 'rm -f /root/battery-round.out' 2>/dev/null
say "preflight OK — rounds: $MODES (wait ${WAIT}s each)"
echo "USER: have the GPIOAO_7->GND jumper ready; press ONLY after the FROZEN prompt."

# ---------- rounds ----------
for m in $MODES; do
    num=${m#arm}
    case "$num" in 0|2|6) : ;; *) say "bad mode '$m' — skipping"; continue ;; esac
    say "=== ROUND $m — one suspend; press when told ==="
    MARK=$($SSH 'wc -l < /root/exp-ab.log 2>/dev/null || echo 0' 2>/dev/null); MARK=${MARK:-0}

    # launch detached: the ssh session cannot survive the freeze; exp-ab.sh
    # appends its own forensics to /root/exp-ab.log (setsid pattern proven
    # by exp-f-prod.sh)
    $SSH "cd /root && setsid nohup sh exp-ab.sh $num $WAIT </dev/null >>/root/battery-round.out 2>&1 & echo LAUNCHED" >/dev/null || {
        say "FATAL: launch failed"; exit 1; }

    # phase 1: detect the freeze via the log, NOT ping — a stale ARP entry keeps
    # ping succeeding for minutes after the board freezes. ssh dying OR the
    # 'suspending' line appearing both mean freeze imminent; FATAL/REFUSED means
    # the round aborted pre-freeze (trust gate) — report and stop the battery.
    froze=0; aborted=0
    for _ in $(seq 1 30); do
        sleep 2
        NEW=$($SSH "tail -n +$((MARK + 1)) /root/exp-ab.log 2>/dev/null || true" 2>/dev/null)
        if [ $? -ne 0 ]; then froze=1; break; fi
        if echo "$NEW" | grep -q "suspending"; then sleep 6; froze=1; break; fi
        if echo "$NEW" | grep -qE "FATAL|REFUSED"; then aborted=1; break; fi
    done
    if [ "$aborted" = 1 ]; then
        say "ABORT: round $m died at a pre-freeze gate:"
        echo "$NEW"
        exit 2
    fi
    [ "$froze" = 1 ] && say "FROZEN — PRESS GPIOAO_7->GND NOW (window <= ${WAIT}s)" \
                    || say "WARN: no freeze signal after 60s+ — trust gate may have aborted; check verdict below"

    # phase 2: wait for return (press or backstop) — generous margin
    back=0
    for _ in $(seq 1 $(( (WAIT + 240) / 5 ))); do
        sleep 5
        if ping -c1 -W1 "$IP" >/dev/null 2>&1; then back=1; break; fi
    done
    if [ "$back" != 1 ]; then
        say "ABORT: board did not return within $((WAIT + 240))s — stuck in suspend."
        say "NEEDS PHYSICAL POWER CYCLE. Do NOT re-run the battery against it."
        exit 3
    fi
    sleep 10   # let exp-ab.sh finish post-resume forensics (ssh may need relink)

    # verdict: new exp-ab.log lines since MARK
    say "--- round $m verdict (new /root/exp-ab.log lines) ---"
    for _ in 1 2 3 4 5 6; do   # phy-relink may lag ssh availability
        OUT=$($SSH "tail -n +$((MARK + 1)) /root/exp-ab.log 2>/dev/null" 2>/dev/null) && [ -n "$OUT" ] && break
        sleep 10
    done
    echo "${OUT:-NO LOG READBACK — check board manually}"
    if echo "${OUT:-}" | grep -q "SUSPEND REFUSED"; then
        say "ABORT: suspend refused (old/stock vrtc live or stale alarm) — fix ko first."
        exit 2
    fi
    NIB=$(echo "${OUT:-}" | sed -n 's/.*exit after: 0x\([0-9a-fA-F]\).*/\1/p' | head -1)
    case "$NIB" in
        2) say "ROUND $m: *** BUTTON WAKE via REMOTE channel (nibble 2) — H-IR CONFIRMED ***" ;;
        6) say "ROUND $m: *** BUTTON WAKE via POWER_KEY pad (nibble 6) ***" ;;
        7) say "ROUND $m: backstop/tick wake (nibble 7) — press missed or rate >8Hz cut the window; retry bigger wait_s" ;;
        *) say "ROUND $m: exit nibble '$NIB' — no wake-classification rewrite (see log)" ;;
    esac
    say "round $m complete — re-arm jumper press for the next prompt"
done
say "BATTERY DONE — verdict key: 2=REMOTE-wake 6=POWER_KEY-wake 7=backstop(invalid) 0=no rewrite"
