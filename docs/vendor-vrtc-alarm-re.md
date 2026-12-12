# Vendor VRTC/PM alarm flow — RE from deadpool 4.9 sources (2026-12-12 tick)

Source: android.googlesource.com `kernel/arm64` branch
`android-tv-deadpool-4.9-android11` — files fetched this tick and cached at
`~/.hermes/cache/scratch/vendor49/`: `drivers/amlogic/vrtc/aml_vrtc.c`,
`drivers/amlogic/pm/gx_pm.c`, `drivers/amlogic/pm/vad_power.c`,
`drivers/amlogic/irqchip/irq-meson-gpio.c`, `include/linux/amlogic/pm.h`.

This closes the last open questions of `alarm-wake-flakiness-analysis.md`
that were answerable without a board.

## Finding 1 — the vendor programs the HW countdown AT ARM TIME

`aml_vrtc.c::aml_vrtc_set_alarm()` (the vendor RTC `set_alarm` op):

```c
if (alarm->enabled) {
        rtc_tm_to_time(&alarm->time, &alarm_secs);
        aml_vrtc_read_time(dev, &cur_rtc_time);
        rtc_tm_to_time(&cur_rtc_time, &cur_secs);
        if (alarm_secs >= cur_secs) {
                alarm_secs = alarm_secs - cur_secs;
                ret = set_wakeup_time(alarm_secs);   /* writel to 0xc81000a8 NOW */
        }
}
```

The mainline driver defers this write to its suspend callback (relative
remaining time) — that deferral is the elapsed-window bug (H1). The vendor
flow proves on real fleet silicon + BL30:

- a countdown written **before the freeze** is still honored by BL30 at
  suspend entry (Android RTC alarms work this way — this is the shipped,
  field-proven flow);
- therefore **H2 (BL30 clobbers the register during suspend entry) is
  strongly disfavored**: the vendor write lands minutes-to-seconds before
  entry and survives; BL30 reads the register at the final SMC, after all
  kernel writes. EXP-F loses most of its discriminating purpose — it now
  mainly confirms the same on the mainline stack.
- the vendor driver requests NO alarm IRQ either (wake is 100 % BL30's job)
  and on resume synthesizes KEY_POWER when `get_resume_method()` is
  RTC_WAKEUP/AUTO_WAKEUP (`send_power_btn_wakeup()`) + `scpi_clr_wakeup_reason()`
  — the exact resume-synthesis pattern our `gxl-ao-wake` driver copies.

Vendor `aml_vrtc_suspend()` does NOT write the alarm in production (only an
optional debugfs `wakeup_time` knob + `scpi_set_vrtc(now)` to hand the wall
clock to BL30); `aml_vrtc_resume()` zeroes the alarm register. Note the vendor
never clears the HW register on alarm DISABLE — a stale countdown can outlive
`wakealarm=0` there; our 0002 fixes that properly.

### Verification addendum (19:4x tick — assignment audit of the two hooks)

A re-read of the full source confirms both suspend/resume "extra" behaviors are
**debugfs-gated test hooks, not production flow**: the globals `wakeup` and
`wakeup_time` are declared `static int = 0` and are assigned ONLY through
`debugfs_create_u32("wakeup"|"wakeup_time", ...)` — no production code path
writes them (`aml_vrtc_set_alarm` calls `set_wakeup_time()` directly without
storing the global). Consequences:

- the `if (wakeup_time > 0) set_wakeup_time(wakeup_time)` refresh inside
  `aml_vrtc_suspend()` never fires in stock Android → the set-time write is
  the ONLY production arming → H2 (BL30 clobber at entry) is disfavored even
  harder: a future reader must NOT mistake the gated re-write for vendor
  distrust of the set-time write;
- the `send_power_btn_wakeup()` call in `aml_vrtc_resume()` is likewise gated
  by the debugfs `wakeup` flag → the vrtc driver does NOT auto-synthesize
  KEY_POWER on RTC wake in production. The production button synthesis lives
  in `gpio_keypad` RESUME (see phase1-ao-wake-re.md) — which is exactly the
  pattern our `gxl-ao-wake` copies (synthesize for button(6) only; we
  deliberately do NOT synthesize on alarm wakes — nothing on a headless fleet
  box consumes them);
- `set_wakeup_time(0)` at resume = mainline parity CONFIRMED: the fleet-tree
  `meson_vrtc_resume()` already zeroes the register + `alarm_time` (verified
  against the 6.18 worktree source) → no stale-countdown phantom-wake gap,
  nothing to add to 0002.

### Suspend-entry SMC independence (gx_pm.c, same tick)

`meson_gx_suspend()` = `arm_cpuidle_suspend(max_idle_lvl)` — the suspend entry
itself carries NO wake-reason argument; arming is exclusively the standalone
SMC `0x82000042(reason)` issued from `suspend_reason_store()` (a sysfs store,
i.e. vendor expects it BEFORE/independent of the suspend). This validates the
`gxl-ao-wake` design choice: issue the arm SMC at `PM_SUSPEND_PREPARE`
(after userspace suspend request, before device suspend / freeze) — same
"before entry" position the vendor sysfs store occupies.

**Production consequence → `patches/0002-rtc-meson-vrtc-program-alarm-at-arm-time.patch`**:
port the vendor arm-time write into the mainline driver (plus HW clear on
disable). With 0001 (refuse suspend on elapsed alarm) + 0002, the
suspend-time refresh keeps absolute-deadline accuracy, the arm-time write
removes any dependence on entry latency for the backstop to exist at all,
and the silent-brick mode is gone. EXP-F's ko `debug` pre-write becomes
redundant: `rtcwake -m no -s 60` alone pre-arms the hardware.

## Finding 2 — complete resume-method nibble map (EXP-D forensics)

`include/linux/amlogic/pm.h` — `exit_reg (0xc810023c) >> 28` values:

| val | name        | val | name            |
|-----|-------------|-----|-----------------|
| 0   | UNDEFINED   | 6   | POWER_KEY       |
| 1   | CHARGING    | 7   | AUTO (time_out) |
| 2   | REMOTE (IR) | 8   | CEC             |
| 3   | RTC         | 9   | REMOTE_CUS      |
| 4   | BT          | 10  | ETH_PHY         |
| 5   | WIFI        |     |                 |

`AUTO_WAKEUP=7` is the resume cause when the `time_out`/alarm register fires
— i.e. after a successful RTC-alarm wake the vendor may report **7, not 3**
(3 appears when the SoC also saw a "real" RTC event path). EXP-D verdict
must accept {3, 7} as alarm-wake, and 6 as button-wake. Our `gxl-ao-wake`
driver compares only ==6 for key synthesis: correct for the button goal,
but the ko's resume log should not treat 7 as "unknown".

## Finding 3 — gx_pm.c confirms the interfaces we built on

- `suspend_reason_store` → `SMC 0x82000042(reason)` — exactly EXP-B's arm call.
- `time_out_store` → `writel(val, debug_reg)` — debug_reg is the same alarm
  register (already established); the ko's `debug` attr mirrors it.
- `get_resume_method()` = `readl(exit_reg) >> 28 & 0xf` — matches ko.
- Actual suspend entry = `arm_cpuidle_suspend(max_idle_lvl)` (PSCI/cpuidle
  path into BL30); `vad_power.c` power-down runs ONLY in FREEZE mode
  (`is_pm_freeze_mode()` gate) — irrelevant to deep suspend, no hidden
  alarm interaction.

## Finding 4 — vendor irqchip is CBUS-only (Phase-1 re-confirmed)

`drivers/amlogic/irqchip/irq-meson-gpio.c` carries
`IRQCHIP_SKIP_SET_WAKE` (line 413) and no AO variant exists in the vendor
tree — the "no AO-intc irqchip anywhere; wake is a BL30 feature" conclusion
stands, now verified against the driver source too (previously only DTs).

## What still needs a board

- H3 (per-board VRTC tick gating) — only EXP-F/E runs across boards settle it.
- EXP-A/B/C button arming chain — unchanged queue.
- Whether the fleet BL30 (q96x-rouge boot0, not the deadpool Android BL30)
  behaves identically — the arm-time write test on a live board covers this.
