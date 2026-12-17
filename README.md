# gxl-button-wake — waking an Amlogic GXLX2 box with a physical button

The setup: an S905L2 TV box running mainline Linux, deep suspend
(`mem` sleep), and I want a physical push-button on GPIOAO_7 (the old IR
receiver line — I desoldered the TSOP and jumpered a switch to GND) to
wake it. A wall-panel-style controller that sleeps until you press it.

Short version of where this landed: **RTC-alarm wake works and is shipped;
GPIO wake is blocked inside Amlogic's closed BL30 suspend firmware**, and
this repo contains the reverse-engineering that proves it plus the exact
patch that would fix it if the blob were ours to patch.

## What works

- Deep suspend + RTC alarm wake on meson-gxlx2, mainline 7.2-edge. The
  wake-capable RTC (`vrtc`) needed two small driver fixes, in `dt/` and the
  worklog: elapsed-time alarms are now honored (the driver previously
  refused them with -EBUSY in a way the hardware doesn't require).
- Button binding: `gpio-keys` on the AO pin initially failed with EINVAL
  because the meson GPIO irqchip and gpio-keys disagree on edge
  triggering; the working devicetree form uses the `interrupts-extended`
  `&gpio_intc ... EDGE_FALLING` binding instead of `gpios`. It binds, arms,
  and you see the key event — on wake. Which is the problem below.

## Why GPIO wake doesn't happen

On GXL, exiting deep suspend is entirely the job of the BL30 firmware
running on the SoC's secure Cortex-M. The CBUS interrupt controller is
powered down in that state — a GPIO edge physically cannot wake anything
mainline controls. So the button press has to be detected *by BL30*.

`docs/bl30-re-findings.md` is the full RE trail: BL301 decrypted and
matched bit-exact against Stane1983's public GXL scp_task source, the
suspend handshake decoded (the d600/d604 writes are the secure task's
response, not hardware), the RTC alarm shown to be a software countdown on
a CBUS timer tick, and — the punchline — the fleet BL30's `detect_key`
routine has no branch for this GPIO at all. The button wake path isn't
broken in mainline; it simply doesn't exist in the firmware. The doc ends
with the recommended patch (a `detect_key` branch in bl301 plus the
matching cave handling) for anyone who wants to build a patched BL30.

## Contents

- `dt/` — board DTS/DTB with the button node and the vrtc fixes
- `patches/` — the two vrtc driver patches (these are upstreamable)
- `docs/bl30-re-findings.md` — the firmware RE, §1–§23
- `docs/exp-runbook.md`, `docs/aml3-production-deploy-runbook.md` — the
  experiment and deploy procedures
- `scripts/` — `bl30-emu.py` (a small emulator for the extracted BL30
  suspend task, used to verify the handshake model), `accept-vrtc.sh`,
  uart helpers
- `ROADMAP.md` — the dated work log, including the dead ends (the RTC
  rate model took three revisions to pin down)

## Practical state

For a battery wall-panel today: suspend + scheduled RTC wake works. For
button wake you need a patched BL30, which is a firmware build project of
its own (the fleet repack path via `gxlimg` is documented in the worklog).
I stopped short of shipping a patched boot chain — the analysis and the
patch design are here for when that changes.
