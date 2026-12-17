# Stock Android vendor DTBs — Phase-1 RE corroboration (2026-12-12)

Source: `~/Code/tvbox-extract/emmc_full_backup.img` (ampere A9 full eMMC dump —
same gxlx2 p291/board-D board family as the fleet). Carved artifacts: `dt/vendor-stock/`.

## Extraction recipe (corrects the dump-triage skill's "boot is encrypted" assumption)

The `boot` partition (MPT entry @ 0x4fc00000, 16 MiB) is **plaintext** in this dump:
`ANDROID!` header with kernel=9977224, ramdisk=1491314, second(DTB-table)=92509, and a
vendor-abused `pagesize=256` (offset math from the header is unreliable — the second stage
gzip actually sits at partition offset 0xaf1000; found by scanning for `\x1f\x8b\x08\x00`).

Decompressing that gzip yields the Amlogic multi-DTB table: magic `AML_` + u32 ver(2) +
u32 count(6), then 256 B of entries (name[24]-ish + u32 offset + u32 size), DTBs from 0x800.
Six DTBs, each 0xe800 bytes:

| file | amlogic-dt-id | DDR |
|---|---|---|
| dtb_00 | gxlx2_p291_1g | 2 GiB usable window 0x7ff00000 |
| dtb_01 | gxlx2_p291_2g | 3 GiB window |
| dtb_02 | gxlx2_p291_3g | (spdif/status deltas) |
| dtb_03 | gxlx2_p295_1g | — |
| dtb_04 | gxlx2_p295_2g | — |
| dtb_05 | gxlx2_p295_3g | — |

p291↔board-D delta ≈ 650 diff lines (memory regions, CMA sizes); within-type delta 16–67 lines.
Decompile needs `device-tree-compiler` (no host dtc; podman debian:trixie pattern).

## Corroborations of docs/phase1-ao-wake-re.md (each was previously inferred from public BSPs)

1. **`/pm` node**: `debug_reg = <0xc81000a8>`, `exit_reg = <0xc810023c>` — byte-exact match
   with the RE addresses used by gxl-wake-test/gxl-ao-wake.
2. **Alarm register identity, 4th proof**: `rtc { compatible = "amlogic, aml_vrtc";
   alarm_reg_addr = <0xc81000a8>; }` — the board's own firmware states alarm_reg == the pm
   debug_reg. Settles the 16:4x correction beyond dispute.
3. **NO AO gpio-intc node anywhere**: the DT declares exactly two interrupt controllers —
   the GIC and CBUS `interrupt-controller@9880` (`amlogic,meson-gxl-gpio-intc`,
   `channel-interrupts = <0x40..0x47>` = SPI 64–71, matching mainline). Phase-1 architecture
   CONFIRMED on real hardware firmware: deep-suspend wake is a BL30 feature, not a Linux
   AO irqchip — nothing to fold into our DTB on that front.
4. **Zero `wakeup-source` properties in the entire vendor DT** — vendor wake policy is
   entirely firmware/SMC-side, consistent with the SMC `0x82000042` arming design.
5. **SMC space sanity**: `secmon { in_base_func = <0x82000020>; out_base_func = <0x82000021>; }`
   — our wake-arm SMC 0x82000042 = in_base + 0x22, inside the vendor SMC function space.
6. **IR path is a dedicated AO block, not GPIO intc**: `rc@c8100580` (`amlogic, aml_remote`,
   reg 0xc8100580+0xc8100480, GIC SPI 196, pinctrl group `remote_input` function `remote`).
   The demod line (our GPIOAO_7 jumper point) is muxed into the IR controller block —
   which is DEAD in deep suspend unless BL30 watches it. No evidence either way here for
   EXP-A's "BL30 watches AO GPIO unconditionally?" — EXP-A stays the test.

## NEW LEAD for EXP-E: watchdog node `suspend_timeout = <6>` / `firmware_timeout = <6>`

The vendor `watchdog@0xffd0f0d0` node carries `suspend_timeout = <0x06>` and
`firmware_timeout = <0x06>` (seconds). Hypothesis E-GX6: BL30's suspend loop is given a
6 s window by the vendor stack and may treat "no wake within suspend_timeout" as its own
AUTO wake (resume nibble 7) or abort path. Correlation worth noting: our only PROVEN-firing
alarms were ≤8 s; every >8 s attempt failed. If BL30 clamps/aborts the suspend around a
6-ish-second window, the alarm-vs-window story gets sharper: EXP-E must read `exit_reg>>28`
after EVERY rung and accept {3,7} as alarm-family; a rung that "wakes" with nibble 7 at
~6 s regardless of alarm duration = E-GX6 confirmed. NOT yet evidence-grade (the board-D 240 s
dark-at-+450 s observation does not fit a benign 6 s abort — unless the abort path itself
hangs; dyn-debug + exit_reg reads will discriminate).

## What this does NOT change

- EXP-A/B/C/F scripts and the board-return chain: unchanged (this entry only added prior
  confidence + the EXP-E nibble rule restated).
- Patch series 0001+0002: unchanged; the arm-time write remains the vendor-proven flow
  (docs/vendor-vrtc-alarm-re.md), now with the board's own DT as a third citation.
