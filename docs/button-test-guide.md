# Button wake test — physical guide (for the user)

Target: short GPIOAO_7 to GND while the box is suspended, to test whether the
firmware (BL30) wakes the box on that edge. No soldering needed for the test.

## Where GPIOAO_7 is

GPIOAO_7 is the **signal line of the IR receiver** — the small 3-pin module
(TSOP demodulator) sitting at the front edge of the board, behind the IR window.
Its pins, left→right as you face the module from the front (flat face toward you):

| Pin | Name  | Notes                                   |
|-----|-------|-----------------------------------------|
| 1   | OUT   | ← this is GPIOAO_7 (the one you short)  |
| 2   | GND   | ← the other end of your jumper          |
| 3   | VCC   | **NEVER touch/short this one**          |

(Pin order can vary by module batch — if the silkscreen differs, VCC is the one
wired to the 3.3 V rail; GND to the plane/many vias; the remaining pin that goes
to a single trace into the SoC side is OUT.)

**SAFETY: short OUT→GND only. Never connect OUT (or any SoC pin) to VCC —
backfeeding 3.3/5 V into the pin domain is the one way this test bites.**

## The test gesture

1. Strip one end of a jumper wire (or use a tweezer / paperclip).
2. When told "suspending now", touch the wire from **OUT to GND** for about
   half a second, once. A brief tap is enough — the DTB has an internal
   pull-up, so no external resistor is needed, and the hardware filter
   debounces the bounce.
3. Release. If the box wakes (LED/HDMI/network comes back), great; if not,
   the 8 s RTC backstop alarm returns it automatically.

## Session protocol (agent-coordinated)

- You power-cycle the bench box (board-B board-B preferred, board-A board-A also fine).
- Agent runs `scripts/first-boot.sh <ip> --deploy` and the prep battery, then
  pings you "SUSPEND IN 10s — jumper ready".
- ~5 s after suspend entry you get "SUSPENDED — press now" (or press blind in
  that window; the window is generous only up to ~8 s — the backstop alarm is
  ≤8 s by design).
- One tap per round. The agent reads `exit_reg` forensics after every wake.
- Rounds: EXP-A (no arming) → EXP-B (SMC-armed) → EXP-C if needed. Same gesture
  every round; only the board-side prep changes.

## Final hardware (after the test passes)

Replace the TSOP module with a momentary push button wired **between the OUT
pad (GPIOAO_7) and GND** — same two pads you just jumped. Press = pull low =
falling edge = wake. The VCC pin simply goes unused.
