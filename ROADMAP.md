# gxl-button-wake — ROADMAP

Goal: physical button (GPIOAO_7, the old IR line) wakes an Amlogic GXLX2 box from deep suspend.
User order 2026-12-12: ALL fleet effort on this matter. No IR wake wanted (button only).

## Board roles (updated 2026-12-12 — I cannot power-cycle board-C today)
- **board-B (board-B) = PRIMARY TEST BENCH** — **OFF since 2026-12-12 13:2x** (clean power-off
  triggered by injected KEY_POWER via logind — needs manual power cycle; no serial tap).
  Button DTB v2 (irq-button form) ACTIVE and proven binding. Free to reboot/experiment. NO production duty.
- **board-D (board-D-wifi) = SECOND BENCH — SUSPEND-EXPERIMENTS UNSAFE + DARK (2026-12-12)** —
  wdt-survives-suspend check ran: board suspended cleanly (kernel 7.2.15-edge-meson64, NOT 6.18
  as earlier noted), wdt armed (state=active, timeout=60, systemd RuntimeWatchdog=1min),
  240s RTC backstop alarm armed — board STILL DARK at +450s. Verdict: RuntimeWatchdog does NOT
  survive deep suspend (meson_gxbb_wdt_suspend() calls wdt stop in its PM suspend op — code +
  empirical proof). NO board-side safety net for lost wakes exists on any fleet box.
  board-D awaits manual power cycle; after it returns it may be used for NON-suspend work only
  (evtest/press-capture class) unless a proven short (≤8s) alarm backstop is acceptable.
- board-C (board-C) = final target — **SHELVED until I can power-cycle** (asleep since failed
  25s alarm; button DTB + AllowSuspend fix already deployed; UART on ttyUSB0). Ping-check
  opportunistically only.
- board-A (board-A) = **BENCH #3 (released by me 2026-12-12 — "just a testing board", ha-panel
  verified fully committed: 592c71d == private mirror)**. NOTE 15:45 entry: ha-panel was actually
  still enabled+active (ROADMAP claim was stale). Button DTB DEPLOYED + boot-verified
  2026-12-12 16:0x: gpio-keys input0/event0 KEY_POWER, irq 32 meson-gpio-irqchip 7 Edge
  armed, HandlePowerKey=ignore drop-in in place, live DTB backed up /root/live-dtb.*.bak.
  Test ko gxl-wake-test live (md5 1421cff3, rmmod-OK). **DARK since 15:06 EXP-D suspend —
  8s alarm failed to fire (see CURRENT BLOCKER) — needs manual power cycle.**

## Established facts (do not re-derive)
- Deep suspend + RTC alarm wake WORKS. RATE MODEL FINAL (§23, 2026-12-13): alarm reg
  unit = SECONDS, freeze(V) = V x 1 s (TIMERA 1 ms timebase x reload 10 = 10 ms per
  decrement, datasheet + vendor comment pinned). Historical "8s fired / 15s+ dead"
  was NOT duration: fired spans ~1 s = logind latency left V~1 at entry; the ≥15 s
  "failures" were board-C resume-crash (board-C) / deaf WiFi resume (board-D-wifi). Both
  never-fire rungs that implied a duration ceiling (V=1024, V=32768) were ko
  PRE-WRITES — the only unexplained class; driver-path 120 s rung arbitrates
  (see CURRENT BLOCKER). Backstops: driver path only, WAIT<=60 proven zone.
  NEW LEAD 2026-12-12 15:3x (vendor gx_pm.c re-read): debug_reg 0xc81000a8 is a WRITABLE
  `time_out` knob in the vendor tree (`time_out_store: writel(val, debug_reg)`) — likely the
  BL30 suspend timeout. Hypothesis: alarms beyond time_out never fire because BL30 aborts or
  clamps the suspend. EXP-E now tests this (probe debug_reg before/after; settimeout rung).
  **CORRECTED 2026-12-12 16:4x: debug_reg 0xc81000a8 is NOT a separate BL30 timeout — it IS
  the VRTC alarm register the mainline rtc-meson-vrtc driver writes during device suspend
  (address identity proven 3 ways, see docs/alarm-wake-flakiness-analysis.md). The real
  mechanism is the write-at-suspend elapsed-window (H1) + possible BL30 clobber (H2).**
  UPDATE 17:1x entry (source-verified in fleet worktree): the write is plain-suspend
  (SIMPLE_DEV_PM_OPS), NOT noirq; CONFIG_RTC_DRV_MESON_VRTC=m (module must be loaded
  or every suspend bricks — all exp scripts now pre-check rtc0); wakealarm=0 proven to
  zero vrtc->alarm_time so EXP-F's pre-write survives; -EBUSY patch git-apply-checks
  clean against the 7.2 fleet worktree itself.
- **RuntimeWatchdog does NOT survive deep suspend** (2026-12-12, board-D proven + code:
  meson_gxbb_wdt_suspend stops the wdt via SET_SYSTEM_SLEEP_PM_OPS). A board stuck in suspend
  with no working wake source stays dark until PHYSICAL power cycle — on every fleet box.
- PHY stalls after resume (end0 no re-link) — fix deployed on board-C: /usr/lib/systemd/system-sleep/10-phy-relink (UNVERIFIED e2e)
- systemctl suspend blocked by /etc/systemd/sleep.conf.d/00-disable.conf AllowSuspend=no — FIXED both boards
- Button DTB (board tree): gpio-keys GPIOAO_7 active-low KEY_POWER wakeup-source + bias-pull-up
  (function gpio_aobus, group GPIOAO_7), &ir disabled, cpu_boost disabled, DVFS surgery folded in.
  Build: cd board worktree && make ARCH=arm64 CROSS_COMPILE= dtbs
  Deploy: /usr/lib/linux-image-*/amlogic/ AND /boot/dtb*/amlogic/ (board-B boots via linux-image path
  after extlinux fix; board-C via linux-image path)
- CONFIG_MESON_IRQ_GPIO=y everywhere; CBUS gpio_intc (c1109880) IS bound (device symlink in driver dir)
- /proc/device-tree restricted on these boxes; use /sys/firmware/devicetree/base
- uart.py cmd mangles >15 chars → use paced_cmd.py; captures need python3 -u

## CURRENT BLOCKER (revised 2026-12-13 15:2x): **board-B DARK (6th cycle owed), board-D-wifi UP
   armed (WiFi-only = deaf-resume, verdicts from it worthless), board-C UP (old ko live,
   suspends REFUSE = safe), board-A BACK (user cycled ~14:05, cold boot picked up the
   fixed initramfs ko; no-serial gate stands). V=1000 rung RETIRED UNRUN — §23 killed
   its targets: W8/W10 field-truncation is statically DEAD (fleet bl301 detect_key =
   full u32 math, `muls r4,r3,#100` + `adds` decrement, zero masks; + bits>=20
   readback-proven writable) and the TIMERA entry is DATASHEET-PINNED: timebase
   bits[1:0]=3 -> 1 ms x reload 10 = 10 ms/decrement => **freeze(V) = V x 1 s**
   (reg unit = plain seconds, vendor comment "10ms generate an interrupt").
   Re-fit under V x 1 s: EVERY driver-write rung fits (EXP-D ~1 s spans = logind ate
   7 of 8 s budget -> V~1 at entry, H1 with correct units; stage-1 board-C ~57 s fired
   serial-proven; EXP-F/board-D-wifi DARKs = resume-crash/deaf-resume, not no-fire);
   V=32768 rung becomes UNINFORMATIVE (predicts 9.1 h, observed 95 min); the ONLY
   surviving ceiling point is V=1024 — and BOTH never-fire rungs were ko PRE-WRITES
   while every fired rung was a driver write. Discriminator replaced: on board-B return
   run **FORCE=1 scripts/exp-f-prod.sh board-B 120** (driver path, production
   mechanism): fires ~117 s => pre-write path defect + long backstops trustworthy;
   DARK => real ceiling in (60 s, 120 s). KIT: exp-ab.sh + press-battery.sh backstop
   MOVED to driver path (rtcwake -m no -s WAIT; pre-write V=8*WAIT retired — wrong
   rate AND suspect path), post-resume wakealarm clear added (press-wake leaves the
   alarm pending -> core re-arms -> poisons next round), 15-bit REFUSE gate removed.
   Full write-up docs/bl30-re-findings.md §23 (incl. cbz-at-zero slot-hygiene note:
   EXP-A dark >=5 min proves wake slots are clean at detect_key entry). Was:
## CURRENT BLOCKER (revised 2026-12-13 15:0x): **board-B DARK again (6th power cycle
   owed — V=1024 rung suspended ~14:33:4x and never fired: STILL-DARK at +30 min,
   watcher verdict 15:03:50). board-D-wifi UP + FULLY ARMED (cold boot picked up fixed ko
   96027d8d — VRTC_LIVE=patched functional probe; button irq armed; WiFi-only =
   deaf-resume risk), board-C UP (fixed ko STAGED initramfs-verified, takes next cold
   boot; live still old 985e62b9 → its suspends REFUSE = safe), board-A dark.**
   **V=1024 RUNG RESULT: rate model DEAD — all three §22 predictions (11 s/103 s/
   1024 s) expired without a wake.** Fleet bl301 detect_key now FULLY DISASSEMBLED
   (fleet blob, this entry): `time_out_ms = readl(0xc81000a8) × 100` (plain `muls`,
   NO mask/cap), per-TIMERA-IRQ decrement via wake-slot d380[0]==1, zero →
   wakeup_timer_clear + AUTO(7) — bit-exact vs p281 vendor source; vendor AND
   mainline drivers write the raw value unmasked ⇒ **the ceiling is HARDWARE-side
   (narrow AO decode of the alarm reg) or a time-window**. Clean data: V=8 FIRES
   (~1.0 s), V=60 FIRES (board-C stage-1 serial), V=1024 NEVER, V=32768 NEVER ⇒
   boundary in (60, 1024]. Surviving theories: **W8** (8-bit field: 0x400&0xFF=0 ✓,
   0x8000&0xFF=0 ✓), **W10** (10-bit: 0x400→0 ✓), **WINDOW** (countdown aborted
   after ~8–128 s — fits everything too; cf vendor suspend_timeout=6 lead).
   NEXT DISCRIMINATOR (queued, wake-safe under W8/W10): **V=1000 rung on board-B** —
   W8 → fires ~29 s (1000&0xFF=232); W10 → fires ~125 s; WINDOW → DARK. The span
   arbitrates W8 vs W10; only WINDOW costs a cycle. PRESS-ROUND IMPACT: backstop
   V=8×WAIT (WAIT=60 → V=480): W8 → fires ~28 s (early but board-safe), W10 →
   ~60 s as designed, WINDOW → NO backstop (press rounds must run user-present).
   Kit: exp-g.sh stage-2 body RTC-var bug fixed (undefined $RTC → silent no-clear).
   Was:
## CURRENT BLOCKER (revised 2026-12-13 14:0x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **§22 DELIVERED — BL301 DECRYPTED (the
   fleet FIP's second M3 blob, never scanned before): bl301 == compiled GXL
   scp_task (Stane1983 source, bit-exact match incl. exit_reason print +
   wakeup_timer_setup). TWO §-level CORRECTIONS: (1) the d600/d604 handshake
   writer is bl301 secure_task's response write after detect_key returns —
   §13's "AO sequencer HW/ROM" was a scan miss, config.h proves
   SECURE_TASK_RESPONSE_MEM_BASE=0x1000d600; (2) the VRTC countdown is NOT a HW
   comparator (§16 DEAD) — bl301 detect_key SOFTWARE-counts readl(AO_DEBUG_REG2)
   ×100 entries of CBUS TIMERA (reload 10) → AUTO_WAKEUP(7): explains static-awake
   reg, pre-write latch, nibble-7 3/3, and why GXL has no IRQ_VRTC branch at all
   (same bug Armbian patched on C4/G12A). Rate model rebuilt: freeze=V×100×entry;
   V=1024 rung predictions 11 s/103 s/1024 s (entry 107µs/1ms/10ms) — all safe,
   all discriminating. PRESS-ROUND: arm0 DARK now SOURCE-PROVEN (fleet detect_key
   has NO irq[IRQ_GPIO1==9] branch — button slot never consumed); round's jobs
   shrink to PIN_SEL peek + TIMERB witness + V=8 journal re-read. NEW PATCH
   DESIGN (recommended over seqemu): bl301 detect_key gains the missing
   irq[2]==9→REMOTE branch (cave in bl301 tail zero-pad) + existing bl30 full
   cave (PIN_SEL re-arm + NVIC9 EN) = wake flows the SAME native path as the
   proven timer wake; gxl-ao-wake nibble-2 synthesis already staged. bl301
   plaintext blob ~/re-blobs/gxl-bl30/bl301-fleet.bin (md5 1541101d, out of git);
   NEW tracked tools scripts/bl301-scan.py + bl301-xref.py. No board state
   changed. Was:
## CURRENT BLOCKER (revised 2026-12-13 13:4x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **§21 DELIVERED — VENDOR GXL M3 SUSPEND
   FIRMWARE SOURCE FOUND (Stane1983/uboot-amlogic gxl scp_task + per-board
   pwr_ctrl.c), cross-validated against the fleet blob (wake-slot base
   0x1000d380 bit-exact): the §20 "last unknown" (gpio_intc→AO-NVIC wiring) is
   CLOSED WITHOUT the press round — source confirms NVIC IRQ8..11 = CBUS
   gpio_intc ch0..3 and the fleet blob's IRQ9 handler = gpio ch1 = OUR BUTTON
   CHANNEL (mainline allocated ch1). §7 slot labels were a slot-index==enum
   coincidence: REMOTE wake = AO IR-decoder NVIC42 (needs a decoded NEC frame —
   raw button short UNUSABLE via IR block), real power key = AO_GPIO0 NVIC46 on
   GPIOAO_2 (so arm6 actually tests the CEC line NVIC45 — demoted to negative
   control). +10 PIN_SEL mystery SOLVED (vendor EE enum +10 = GXBB PIN_SEL input
   table exactly; AO-bank pins never traverse PIN_SEL — they use the
   AP-invisible 0xc8100084 path). IRQ_IN2 (0x2618/9/a) is TXLX-only in vendor
   code — GX wake-chain dead end formally closed, no 0xc1109860-68 poke needed.
   Press-round meaning sharpened: arm0 DARK still predicted (PIN_SEL entry-clear
   §17); the round now arbitrates the live 0x73a→0x0 peek + (patched boot)
   slot-2-consumer vs seqemu stamp — seqemu stays the robust patch form (no
   consumer dependency; fleet blob slot-2 literal absent, consumer unresolved).
   No board state changed. Was:
## CURRENT BLOCKER (revised 2026-12-13 13:1x): boards unchanged (board-B/board-C DARK —
   no power cycle, UART re-probed silent; board-A/board-D-wifi UP refuse-safe) —
   critical path unchanged: board-B return → V=1024 rung → press rounds.
   **§20 DELIVERED — the last physical-veto against the seqemu patch is DEAD
   (docs/bl30-re §20): the deep block's "clk mask 0xc1104484" was a MISLABEL —
   it is RESET1_LEVEL (datasheet changelog; printed 33-bit typo) and its bits
   [28:16] = global resets 48..60 = the A53 cluster block ONLY (mainline
   gxbb-reset header). Suspend teardown = CPU clock→isolate→cluster reset
   hold→RAM power-down; NO CBUS peripheral is gated or reset (corroborated:
   DDR self-refresh needs CBUS alive). ⇒ gpio_intc provably survives suspend,
   the seqemu-armed channel CAN latch a press edge, and the sole remaining
   unknown is the gpio_intc→AO-NVIC-IRQ9 wiring — press round is a clean
   arbiter with no more firmware-side doubts. Bonus: TIMERB setup fn 0x407c is
   boot-time via the {fn,deadline} callback table @0x4bf0 (dispatcher 0x4134,
   §16 "no consumer" corrected), live-proven counting on board-A (0x9948 moved
   between peeks) — and 0x9948 sits inside exp-ab.sh's existing peek window =
   upgraded CBUS-liveness witness for the press round. Registration-fn NVIC
   map completed (bit0x80→IRQ1, 4→IRQ42, 0x100→IRQ45). No board state changed.
   Was:
## CURRENT BLOCKER (revised 2026-12-13 13:0x): boards unchanged (board-B/board-C DARK —
   no power cycle, board-C UART re-probed echo-dead; board-A/board-D-wifi UP refuse-safe) —
   critical path unchanged: board-B return → V=1024 rung → press rounds.
   **VERMAGIC POISON FOUND BY LOAD TEST + BUILD PIPELINE FIXED (this entry): the
   12:5x gxl-ao-wake ko (ed522e98) carried vermagic '7.2.15' WITHOUT the
   -edge-meson64 suffix — insmod on board-A refused (ENOEXEC). Root cause: this
   kernel's Makefile composes the release via scripts/setlocalversion which
   appends ${LOCALVERSION} only when kernel.release/utsrelease.h are
   REGENERATED — syncconfig does NOT touch them; the 12:30 WiFi-loop poison run
   rewrote them to bare '7.2.15+' and every M= build since bakes that. The
   earlier good builds (gxl-wake-test 2aaadbb9, vrtc 96027d8d) rode the original
   Armbian-generated utsrelease.h — the whole class was latent until the reseed.
   FIX in build-ko.sh: explicit `make include/config/kernel.release
   include/generated/utsrelease.h` WITH LOCALVERSION=-edge-meson64 after
   syncconfig + utsrelease.h suffix grep + final VERMAGIC GUARD on the ko
   (modinfo must read 7.2.15-edge-meson64). Worktree .config was ALSO re-poisoned
   again (BTF not set) — reseeded from board-A /boot/config per standing rule.
   ko REBUILT md5 fbcd1ad4 (supersedes ed522e98; runbook ledger updated),
   LOAD-TESTED on board-A: insmod OK (inert, no DT node), rmmod OK. v3 DTB 989374ba
   unaffected (no vermagic). Staged /root on board-A+board-D-wifi. HAZARD NOTE for the WiFi
   loop: gxl-wifi/scripts/build-ko.sh has the same syncconfig-only pattern —
   its next ko build would bake the poisoned vermagic until it gains the same
   regeneration+guard (worktree files are correct NOW, but any olddefconfig-with
   -out-LOCALVERSION run re-poisons them). Was:
## CURRENT BLOCKER (revised 2026-12-13 12:5x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **KO RESUME RE-ARM DELIVERED + LATENT
   PROBE-EBUSY BUG FIXED (this entry, docs/bl30-re §19): gxl-ao-wake now carries
   the mandatory gpio_intc re-arm (snapshot 4 words at PM_SUSPEND_PREPARE,
   restore changed ones at PM_POST_SUSPEND before dpm_resume_noirq; optional
   reg entry 1 = 0xc1109880 window — generic restore of whatever mainline
   programmed, not a hardcoded ch1 write). ko md5 ed522e98 (supersedes
   6bd47964), v3 DTB rebuilt 989374ba (supersedes 50c893e6; v2 bit-exact
   unchanged 6a3f1ca4), build-dtb.sh gained the re-arm-reg gate. AUDIT FINDING:
   the old ko used devm_ioremap_resource on the AO window which aobus pinctrl
   PARTIALLY CLAIMS (/proc/iomem board-A: mux/gpio/pull @c8100014/24/2c) — probe
   would have EBUSY'd on the first live bind (ko was never bound live); fixed
   to plain devm_ioremap (the poke/peek live-proven pattern). CONFIG_OF_OVERLAY
   NOT set on fleet kernel ⇒ no overlay test path; live validation of the
   re-arm defers to the v3 deploy (post press-round). Evidence note: with the
   re-arm ko live, its "firmware clobber restored" dmesg line IS the §17
   clobber proof (raw POST peek would show the restored value); default press
   round stays v2 + gxl-wake-test (peek 0x73a→0x0 prediction applies).
   Worktree .config re-poisoned 12:30 (WiFi-loop olddefconfig hazard recurred)
   — reseeded from board-A /boot/config, BTF guard caught it pre-build; bc added
   to build-ko.sh. No board state changed.** Was:
## CURRENT BLOCKER (revised 2026-12-13 12:2x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **§17 PIN_SEL-CLOBBER CONSEQUENCE LIVE-PROVEN
   + UPSTREAM FIX DRAFTED (this entry, docs §18): mainline irq-meson-gpio has NO resume
   hook and programs PIN_SEL only at irq-map time ⇒ after ANY suspend/resume the
   button channel is hardware-disconnected (press → irq +0, proven on board-A by
   simulating BL30's exact PIN_SEL0=0 write via ko poke; restore → irq +1; bonus
   fact: mux-0 routes ch1 to noisy input 0 = ~66 spurious edges/s). Consequence for
   the project: a resume re-arm is MANDATORY for a usable button in BOTH press
   outcomes. NEW patches/0003-irq-meson-gpio-restore-channel-setup-on-resume.patch
   (channel_types[] + noirq resume re-apply + probe drvdata; apply-check clean vs
   fleet worktree, checkpatch --strict 0/0/0, COMPILES vs 7.2 tree). Fleet-local
   alternative noted (gxl-ao-wake re-arm at PM_POST_SUSPEND). Writer of the clobber
   still emulator-proven-only — press-round peek of 0xc1109884 settles it live.
   No board state changed (board-A regs restored, verified 0x73a).** Was:
## CURRENT BLOCKER (revised 2026-12-13 12:0x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **BL30 PATCH BLOBS NOW FUNCTIONALLY PROVEN
   (this entry, docs §17): NEW scripts/bl30-emu.py (Unicorn M3 emulation of the fleet
   blob, MMIO traps) replaced disasm-only verification and immediately caught TWO
   real bugs: (1) seqemu guard tested d600==0 but the suspend fn stamps d600=-1
   (0x10003e1e, literal-resolved) before spin2 — the old blob's handler could NEVER
   ack a press; (2) full-mode cave wrote gpio regs before REG_FN, which itself
   clears PIN_SEL0=0 at suspend entry (NEW PRESS-ROUND FACT: BL30 destroys the
   mainline ch1←GPIOAO_7 mux every suspend — concrete mechanism behind arm0 DARK;
   exp-ab PRE/POST peek of 0xc1109884 will confirm live: expect 0x73a→0x0).
   Both fixed in bl30-patch.py; end-to-end emulated press at spin2 now walks the
   firmware's own resume path and stamps exit_reg nibble 2 (REMOTE) — full
   button-wake chain proven in emulation. Blobs rebuilt (full 79199f66, seqemu
   929ee92a; nvic9 unchanged), repack pipeline now tracked as scripts/bl30-repack.sh
   (5 gates, all pass), boot0 artifacts: nvic9 18f4d65f / full 548edb86 / seqemu
   650a6b33; STALE pre-fix blobs+boot0 DELETED (old boot0-button-seqemu 6ddf56c3 is
   DEAD — never flash). Factory FIP entries preserved ~/re-blobs/gxl-bl30/
   factory-entries. Still NEW SCOPE awaiting user; no board write.** Was:
## CURRENT BLOCKER (revised 2026-12-13 11:2x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **FLEET-BLOB VRTC RE-ANCHOR + TIMERB
   DATASHEET PROOF + AWAKE-RATE PROBE KILLED (this entry, docs/bl30-re §16):
   §04:0x "BL30 never touches alarm reg" re-verified on the FLEET blob (was
   p212-only) — the two computed +0xa8 hits are RAM HHI-state-block refs
   (0x10006f70), not AO MMIO; countdown consumer = HW comparator. TIMERB
   suspend entry now DATASHEET-confirmed 1.0 s (ISA_TIMER_MUX bit table:
   B-mux=1ms, periodic, reload 1000); IRQ1 handler = wake-slot store
   d380[0]=1; NVIC priority table + irq→method map re-confirmed on fleet
   blob. NEW NEGATIVE (live board-A): AO VRTC block 0x80..0x9c is AP-INVISIBLE
   (peek → synchronous external abort, board survived, [DIE] taint) ⇒ awake
   entry-rate measurement IMPOSSIBLE — V=1024 rung stays the ONLY rate
   discriminator. PRESS-ROUND DESIGN FLAG: if that rung shows ~1 s (M2),
   the 15-bit field caps any backstop at ~1 s → press rounds must run
   WITHOUT RTC backstop (runbook §1 updated); only M4 keeps V=8*WAIT usable.
   New tracked tool scripts/bl30-alarm-scan.py. No board state changed;
   board-A healthy post-abort (60C, ssh fine).** Was:
## CURRENT BLOCKER (revised 2026-12-13 11:0x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-A/board-D-wifi UP refuse-safe) — critical path unchanged: .136
   return → V=1024 rung → press rounds. **KIT ALIGNED TO FALSIFIED SMC-ARM
   (this entry): gxl-ao-wake rewritten to the resume-half ONLY (SMC arm + EXP-C
   contingency removed per BL31 RE §6 / BL30 RE §10); ko md5 6bd47964
   (supersedes 52dcef9c), v3 DTB rebuilt 50c893e6 (v2 bit-exact unchanged),
   press-battery default order now arm0|arm2|arm6, runbooks rewritten
   (EXP-B CLOSED NEGATIVE). No board touched.** Was:
## CURRENT BLOCKER (revised 2026-12-13 10:2x): boards unchanged (board-B/board-C DARK —
   no power cycle; board-D-wifi UP refuse-safe) — **STATE CHANGE on board-A: live vrtc-swap
   attempt proved IMPOSSIBLE (boot-time refcnt-1 holder, unbind leaks the device
   → rebind = rtc1) and left board-A with rtc1 naming + old ko re-probed ⇒ its
   suspend-refuse is GONE (alarm_time reset to 0 by rebind) — treat board-A as
   old-ko H1-class, scripted runs still gated by the register trust probe which
   correctly reads STILL-OLD there.** Kit hardened: deploy-vrtc-patch.sh live-swap
   path REMOVED (STAGED + cold boot is the ONLY activation, docs/
   vrtc-live-swap-findings.md); ALL 6 exp scripts now resolve the RTC device by
   name (rtc0-hardcoding eliminated, live-validated on board-A/rtc1). Critical path
   unchanged: board-B return → V=1024 rung → press rounds. **PRESS-ROUND
   ARBITER #2 KILLED + PATCH BLOB BUG FIXED (this entry, docs §15): 0xc1109940 is
   TIMER_MUX of the CBUS timer block (timer_abcde@9940 per meson8 dtsi; BL30's own
   writes prove the layout: TIMERB 1MS periodic reload 1000 @0x9948 = its 1 s
   suspend entry, TIMERE 1US; live baseline 0x000f310c decodes bit-exact) — the §7/§11
   "wake-handshake bit10 ack" was a misread of timer setup code. arm0 prediction now
   stands with NO escape hatch: DARK unless AO HW listens to gpio_intc independently
   of NVIC — only the physical press settles it. CORRECTION cascade: NVIC map fixed
   (0x648=Enable/ISER, 0x684=Disable/ICER, 0x6c0=ClearPending/ICPR — §12 had Enable
   mislabeled at 0x6c0) ⇒ bl30-patch.py NVIC_EN was calling ClearPending: ALL
   previously-built patch blobs NEVER enabled IRQ9 (seqemu candidate was self-neutralizing).
   Tool fixed (cave = REG_FN+CLR(9)+EN(9), dual sanity gates; --verify bug fixed too —
   it read the input file, could never pass), all 3 blobs rebuilt + verify PASS +
   repack pipeline re-proven byte-exact (new MD5SUMS: seqemu b68a6ee3, boot0-button-seqemu
   6ddf56c3). NEW RE LEAD logged: descriptor bit-0x80 branch = TIMERB-entry IRQ1 enable
   (wake slot 0) — vendor time_out plumbing, unexplored, moot while descriptor all-zero.
   Still NEW SCOPE awaiting user; press round arm0 stays first gate.**
## CURRENT BLOCKER (revised 2026-12-13 09:3x): boards unchanged (board-B/board-C DARK —
   board-C UART echo-dead re-probed, no power cycle; board-A/board-D-wifi UP old-vrtc-ko-live
   suspend-refused) — critical path unchanged: board-B return → V=1024 rung → press
   rounds. **§13 PATCH TARGET KILLED + REPLACED (this entry, docs §14): 0xc81000f8 =
   AO_RTI_PWR_SYS_CPU_MEM_PD1 (S905X datasheet §III.17.5: cpu0_mem_pd[3:0]+
   cssys_mem_pd[4]) — BL30 deep block's |=0x1f is A53 RAM POWER-DOWN, not
   wake-enable; the IF-DARK "gpio bit in 0xf8" sweep is MOOT (also fixed §1 f4/f8
   "aoclock" + §13 "f4 bits[18:23] clear" mislabels). spin2 proven pure busy loop;
   IRQ epilogue unwind gated on working+4==0 (cleared only AFTER spin2) ⇒ NVIC9-
   alone-insufficient CONFIRMED statically. NEW corrected IF-DARK form implemented:
   bl30-patch.py --mode seqemu (full entry cave + vector[9] redirect to a cave that
   writes d604=2/d600=1 under a d600==0 guard — breaks spin2 via the firmware's own
   resume path); capstone self-test caught+fixed a BNE encoding bug; blob md5
   5487f75d, gxlimg round-trip byte-exact, boot0-button-seqemu.bin ready (dbc2aba7).
   Still NEW SCOPE awaiting user; press round arm0 stays first gate.**
## CURRENT BLOCKER (revised 2026-12-13 09:0x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **SUSPEND-FN FULL DECODE + HANDSHAKE
   WRITER CLOSED (this entry, docs §13): the [0x1000d600]=1/d604=method writer is
   the AO wake sequencer (HW/ROM) — proven by elimination with a NEW validated
   tool (scripts/bl31-const-scan.py: mov/movk constant tracking; the old adrp-only
   BL31 scan was blind — BL31 builds addresses via movk pairs; sanity-passes on
   the known 0xd9013f00 writes) + BL30 range scan w/ computed-adds context + live
   re-peek board-A (d380/d400/d600 = BL31 DRAM garbage: M3-private, AP-unobservable).
   Full suspend-fn narrative decoded (spin1=d600==0 AP handoff, deep block incl
   AO wake-enable 0xc81000f8|=0x1f, spin2=d600==1 wake ack, exit_reg stamp =
   d604<<28 — EXP-D mechanism complete). CORRECTION to §12: NVIC9-enable patch
   modes are INSUFFICIENT if no hard-wired line — wake slots have no consumer
   (RTC-via-slot would stamp 3, observed 7=AUTO 3/3); only the AO sequencer
   restores DDR + writes the handshake. IF-DARK patch target moves to arming the
   gpio bit in 0xc81000f8 (bench-only sweep, known-good boot0 fallback). Both
   patched blobs statically verified (3-B redirect + cave exact, disasm clean) —
   kept as tooling proof, NOT final form. bl30-callers.py de-hardcoded (now
   takes blob path). Press round arm0 unchanged as first gate; its 0xc1109940
   PRE/POST diff is now the hard-wired-line arbiter with sharper meaning.**
## CURRENT BLOCKER (revised 2026-12-13 08:2x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **FLEET-BLOB RE-ANCHOR + BL30 PATCH
   TOOLING DELIVERED (this entry, docs §12): the whole §5-§10 RE had been done on
   the WRONG blob — fleet boots encrypted bl30.enc (gxl_v1.1.3103, 29696B,
   `gxlimg -t bl3x -d`), not the plaintext p212 bl30.bin (gxl_v1.1.3221). ALL
   structural conclusions re-verified on the fleet blob (address map in §12);
   NEW POSITIVE: fleet vector table has real IRQ8..11 handlers — IRQ9 stub writes
   (irq=9, method=2 REMOTE) into wake-slot 0x1000d380+8, and IRQ10→(0xa,3=RTC)
   field-confirms the §7 method map; IRQ prologue captures suspend context by
   design ⇒ wake path exists, only NVIC9-enable missing. NEW
   `scripts/bl30-patch.py` (nvic9|full cave modes, capstone-verified encoders,
   anchor sanity gates) + repack pipeline PROVEN end-to-end host-side (encrypt→FIP
   →re-extract md5 round-trip; bl2/bl301/bl31/bl33 byte-identical; boot0-button.bin
   ready with @AML verified). Artifacts ~/re-blobs/gxl-bl30 (blobs NOT in git).
   BL30 patch stays NEW SCOPE awaiting user — press round arm0 still the first gate.**
## CURRENT BLOCKER (revised 2026-12-13 07:4x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **PRESS-ROUND FORENSICS GAP CLOSED
   (this entry): exp-ab.sh never peeked 0xc1109940 — the ONE register carrying the
   hard-wired-wake-line crack the arm0 prediction hinges on. Windows widened to
   0xc1109880 x32 + 0xc1109900 x24 PRE+POST (parse live-tested on board-A dmesg).
   LIVE BASELINE: 0xc1109940 = 0x000f310c (bit10=0) static awake; mainline DT
   claims gpio_intc as only 0x10 bytes ⇒ +0xc0 is a CBUS wake-HANDSHAKE reg in
   the adjacent timer block (drifting words = free-running counters, reload
   consts 30000/1000), NOT an intc status reg — docs §11. FREE BONUS: those
   counters now ride the PRE/POST diff = CBUS domain-power probe for free.
   Injection reliability re-proven on board-A (gpioset→irq+1; earlier no-count was
   read latency + ambient-IR caveat stands). BL30-patch IF-DARK path already
   sketched in docs §10 (NVIC9+arm(9,7,3) via nop@0x5452 + literal pool) —
   still NEW SCOPE awaiting user, not started.**
## CURRENT BLOCKER (revised 2026-12-13 07:1x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **BL30 MAILBOX-ENTRY TRACE CLOSED
   (docs §10): the suspend descriptor is NEVER written by anyone — BL30 exhaustive
   literal scan (new scripts/bl30-lit-scan.py) shows only the suspend fn touches
   0x1000d600; BL31's 0xc1 RAM-WRITE and 0xc3 wake-source wrappers have ZERO callers;
   SYSTEM_SUSPEND handler = STATUS_REG1 RMW + cmd8 + per-CPU SCPI flag + WFI; AO NVIC
   IRQ9 never enabled at init. ⇒ BL30 arms NOTHING per-suspend; RTC-only wake fully
   explained. PRESS ROUND PREDICTION: arm0 DARK unless a hard-wired gpio_intc→AO wake
   line exists (0xc1109940-bit10 ack hints one does) — press round is still the arbiter.
   IF DARK: only remaining button path = BL30 binary patch (plaintext in FIP, gxlimg
   repack pipeline exists; inject NVIC9-enable/arm-fn call at suspend entry) — NEW
   SCOPE, my decision. New tool tracked: scripts/bl30-lit-scan.py.**
## CURRENT BLOCKER (revised 2026-12-13 07:0x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **BL31 SUSPEND PATH + OPS TABLE
   FULLY DECODED (docs §6): NO AP wake-arm interface exists.** sip ops table
   = static 0x10113d08 (writer sip_svc_plat_init@0x10100bd8 — §2 "no writer"
   was wrong); SMC 0x42 = STATUS_REG3(AO 0xc810001c) bit-8 sticky flag set/clear
   (==1 test kills the reason-enum story; registry-query was SMC 0x67);
   0x30-0x35 = secure-storage FIFO API; affinst_suspend writes NO descriptor
   (only 0xd9013f08 flag); BL2 unsigned = plaintext ARC, writes no descriptor;
   BL30 suspend-entry handler (0x10005288) REBUILDS the descriptor every suspend
   (memset→AP-flag spin→register) — entry source = SCPI mailbox arg blocks
   (next RE target). CONSEQUENCE: press rounds are pure EXP-A semantics
   (arm2/arm6 SMC = inert); ir_arm PIN_SEL mux still real. gxl-ao-wake SMC-arm
   design INVALID (exit_reg-read + key-synthesis half survives).
## CURRENT BLOCKER (revised 2026-12-13 06:3x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. **BL31 DECRYPTED (docs/bl31-re-findings.md):
   fleet EL3 = vendor BL31 (bl31.enc in the factory boot0 repack; gxlimg -d breaks
   it — AES key/IV plaintext in header). EXP-B SMC is SAFE (no u-boot hang risk)
   BUT 0x82000042's handler (ops+0x98; table attribution UNVERIFIED) decodes as
   a client-registry QUERY, not a wake-arm — and the vendor
   call site is dead code (kstrtouint returns 0, switch expects 1). TRUE wake-arm
   interface UNIDENTIFIED: next = BL31 PSCI SYSTEM_SUSPEND path (auto-arm?) +
   registration-SMC decode (0x30-0x46 family) + bl2.sign unsign hunt.**
## CURRENT BLOCKER (revised 2026-12-13 06:1x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. BL30 static RE now EXHAUSTED (§9):
   REMOTE wake is 100% BL31-descriptor-driven (no fixed branch in 0x508c), the
   PIN_SEL +10 offset resolves to a 3-branch trichotomy that ONLY the press-round
   peek diff can settle (docs/bl30-re-findings.md §9 verdict key). Vendor stock
   DTs carry ZERO gpio_intc users — PIN_SEL is BL30-write-only on stock Android.
## CURRENT BLOCKER (revised 2026-12-13 06:0x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. PRESS ROUND NOW INSTRUMENTED for
   the BL30 PIN_SEL-clobber question (§8): exp-ab.sh peeks gpio_intc regs
   PRE-SUSPEND/POST-RESUME; the diff settles what BL30's arm fn actually
   writes. ko md5 2aaadbb9 (generic `poke` attr) live on both UP benches.
## CURRENT BLOCKER (revised 2026-12-13 05:2x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — critical path unchanged:
   board-B return → V=1024 rung → press rounds. PRESS SESSION NOW TURNKEY:
   `scripts/press-battery.sh <ip> 60` runs the arm2|arm6|arm0 battery with
   per-round FROZEN prompt, verdict nibble parse, and abort gates — live-validated
   against board-D-wifi (trust gate correctly caught old-patched-live, aborted pre-freeze).
   board-D-wifi now also carries the ir_arm ko (ffc8fc9d) staged+load-verified.
## CURRENT BLOCKER (revised 2026-12-13 05:1x): boards unchanged (board-B/board-C DARK,
   board-A/board-D-wifi UP old-vrtc-ko-live suspend-refused) — but the button-wake design
   got a NEW PRIMARY PATH from BL30 RE §7: REMOTE(2)↔AO IRQ9↔CBUS gpio_intc
   channel 1, and GPIOAO_7 IS the vendor IR line. EXP-B press round now runs
   arm2 FIRST (ko `ir_arm` muxes ch1←input7 — mainline gave the button ch0 and
   BL30 never writes PIN_SEL), arm6 second (dedicated power-key pad). Last
   unverified link = BL31's SMC→descriptor mapping (bl31.img encrypted) —
   only the press round can settle it. Critical path unchanged: board-B return →
   V=1024 rung → press rounds (now arm2|arm6|arm0 battery, one suspend each).
## CURRENT BLOCKER (revised 2026-12-13 04:4x): unchanged boards (board-B/board-C DARK,
   board-A/board-D-wifi UP old-ko-live) — critical path unchanged: board-B return → V=1024 rung.
   Queued BL30 wake-block probe CLOSED NEGATIVE (see ENTRY 04:2x): AO IRAM is NOT
   AP-visible at 0x10000000 (secmon carve-out is BL31 DRAM) ⇒ SMC route is the ONLY
   wake-arming interface ⇒ EXP-B is now the sole button-arm path, raised priority.
## CURRENT BLOCKER (revised 2026-12-13 04:0x): unchanged boards (board-B/board-C DARK,
   board-A/board-D-wifi UP old-ko-live) — but button-wake DESIGN INPUT landed: BL30 RE complete
   (docs/bl30-re-findings.md): wake arming is AP-descriptor-driven, power-key = AO
   IRQ45 (dedicated input, NOT GPIOAO_7), and the VRTC countdown is pure HW (BL30
   never touches 0xa8). Critical path unchanged: board-B return → V=1024 rung. New cheap
   board-side probe queued (non-suspend, safe on board-A/board-D-wifi): ao_peek the BL30 wake
   control block 0x100094a0 (+c mask, +10 count) after a resume to see what the AP
   actually arms (expect ZERO via the PSCI path — confirms descriptor route needed).
## CURRENT BLOCKER (revised 2026-12-13 03:3x): board-B + board-C DARK awaiting user power
   cycles (UART board-C re-probed echo-dead). board-A/board-D-wifi UP but old-ko-live (suspends
   REFUSE = safe). Critical path unchanged: board-B return → V=1024 rung (now ALSO the
   rate discriminator across M4+T1 vs M2+T1 vs T2 — see docs §03:3x) → press rounds
   with the REDESIGNED pre-write backstop (the old ≤8s wakealarm backstop woke the
   board in ~1s — kit bug fixed this entry). Was:
## CURRENT BLOCKER (revised 2026-12-13 03:2x): board-B DARK — M4 self-wake FAILED
   (V=32768 never fired, >12 min past latest predicted window) ⇒ M4 falsified,
   15-bit-field theory T1 leads (see docs §03:2x). board-B power cycle owed (5th);
   on its return run the V=1024 rung FIRST (T1: fires ~128 s = rate pinned;
   T2: dark again). board-C DARK (4th cycle owed). board-A/board-D-wifi UP but run
   the OLD ko live (stale alarm_time ⇒ suspends REFUSE = safe). Was:
## CURRENT BLOCKER (revised 2026-12-13 02:1x): board-B DARK (EXP-G stage-2 V=32768 —
   M4 predicts SELF-WAKE ~02:55 CET: value/8 s = 68 min; CHECK BEFORE power cycle,
   it is a free M4 confirmation) + board-C DARK (4th cycle owed). board-A/board-D-wifi UP but run
   the OLD ko live (stale alarm_time ⇒ suspends REFUSE = safe).
   02:1x entry: freeze-duration contradiction RE-VERIFIED & CLOSED — raw 23:2x ms
   evidence unrecoverable (volatile journal, kern.log truncated), surviving spans
   (1.046/1.2/1.4 s) all FIT M4; ms figures formally discounted
   (docs/alarm-wake-flakiness-analysis.md §02:1x). On board-B return: re-read its
   persistent journal for the V=8 span, then V=1024 rung. Was:
## CURRENT BLOCKER (revised 2026-12-13 01:3x): board-C DARK again (EXP-G stage-1 resume
   crash — 4th power cycle owed); board-B UP + fully armed with the FIXED vrtc ko
   (clear-on-disable now proven live); board-A/board-D-wifi UP but run the OLD ko live —
   their stale elapsed alarm_time makes any suspend REFUSE (0001) until a reboot
   picks up the staged fixed initramfs. Was:
## CURRENT BLOCKER (2026-12-12 23:5x): board-B + board-C dark awaiting power cycle;
## CURRENT BLOCKER: board-C dark (EXP-F 60s brick, expected class — needs manual power cycle;
   on-disk fully armed, cold boot returns it patched-live). Other 3 boards UP + PATCHED-live
   (board-B button-armed primary bench; board-A/board-D-wifi ready). Was: ALL FOUR boards dark awaiting
   user power-cycle (2026-12-12 ~16:1x)
**STATUS REVISED 2026-12-12 21:1x:** board-D-wifi also now dark (warm-cycled after full bench-#2
prep — DTB v2 + gates + INITRAMFS-VERIFIED patched vrtc all staged on disk; cold power
cycle should return it fully armed, see 21:1x entry). All four boards await power cycle.
**STATUS REVISED 2026-12-12 20:5x:** user power-cycled ALL boards at 20:00 (all four were
UP+ssh-alive). Since then: board-C + board-B bricked by vrtc acceptance attempts (root-caused,
see ENTRY 20:1x→20:5x below — initramfs stock ko), board-A dark on warm reboot after the
FIXED deploy (likely PHY stall — known board-A warm-reboot behavior, board probably alive).
board-D-wifi still UP (untouched, suspend-unsafe). ALL of board-A/board-B/board-C need one more power cycle;
after that the chain is: deploy-vrtc-patch.sh (FIXED — regenerates initramfs) → reboot →
first-boot battery must show VRTC_LIVE=matches-disk → accept-vrtc.sh (FIXED recipe) on
board-C (serial) → EXP-F → EXP-E.
board-A (board-A) DARK since EXP-D attempt 15:06: ran the "proven-safe" recipe
(rtcwake -m no -s 8 && systemctl suspend) → 8s RTC alarm NEVER FIRED (~12 min dark, ARP
incomplete). ⇒ DOCTRINE REVISED: the ≤8s alarm backstop is NOT a guarantee — intermittent
alarm-wake failure hits 8s alarms too (matches board-C's 15s-fail/8s-pass flakiness: it is
INTERMITTENT, not duration-only). No board in the fleet is safe for unattended suspend
until the alarm flakiness is root-caused (EXP-E time_out lead still open).
**ROOT-CAUSE BREAKTHROUGH 2026-12-12 16:4x (board-independent entry):** mainline
rtc-meson-vrtc.c RE done (docs/alarm-wake-flakiness-analysis.md) — the driver
programs the HW alarm ONLY during device suspend as a RELATIVE countdown; if suspend
entry eats the window (alarm_secs<=0) it prints an error and SUSPENDS WITH NO
WAKE SOURCE (driver has no IRQ → no abort) = silent brick, exactly board-A's
signature (busy 1GB box, H1). Also proven: debug_reg 0xc81000a8 IS the VRTC
alarm register (vendor pm DT + Armbian vrtc rtc@a8 + mainline G12 rtc@a8) —
the "time_out" knob and the kernel alarm share ONE register. board-D's 240s fail
does NOT fit H1 → H2 (BL30 clobbers reg at suspend entry) / H3 (dead entry)
remain. NEW: EXP-F discriminates all three (pre-write countdown via ko `debug`
attr BEFORE freeze → no elapsed-window); safety patch drafted
patches/0001-rtc-meson-vrtc-abort-suspend-on-elapsed-alarm.patch (applies
clean to 7.4-rc5, converts silent brick into refused suspend; posting awaits
user). NEXT when a board returns: EXP-F 60s run on board-C (serial) FIRST,
then EXP-E ladder with `echo 'file rtc-meson-vrtc.c +p'` dynamic-debug on.
Button DTB + ko were LIVE at suspend time, so on next boot: dmesg will show whether the
ko's PM notifier ran; exit_reg readout still owed (EXP-D incomplete).
ALL boards need a physical power cycle from the user: board-A (stuck-in-suspend),
board-B (KEY_POWER off), board-D-wifi (asleep), board-C (asleep).
board-B (board-B) dark since KEY_POWER poweroff; board-D (board-D-wifi) dark since wdt check (see Board roles);
board-C (board-C) dark since failed 25s alarm — UART CONFIRMED SILENT 2026-12-12 ~15:00 entry
(Enter + `id` produce zero echo → truly asleep/off, not a PHY stall; power cycle is the only path).
board-A (board-A) = production, read-only.
=> Board-dependent gates (evtest capture, Phase 1 wake test) are BLOCKED on manual power cycles.
=> Board-INDEPENDENT work DONE 2026-12-12 14:3x: Phase 1 AO wake RE COMPLETE
   (docs/phase1-ao-wake-re.md) — wake is a BL30 firmware feature, NOT an AO-intc irqchip DT
   node. Experiment queue EXP-A..E ready for first live board.
=> RE-CHECK 2026-12-12 15:1x entry: all three still dark (board-C UART re-probed silent —
   no power cycle happened yet). Board-independent work this entry:
   (a) docs/exp-runbook.md written — first-live-board one-shot procedure (press-window
       coordination ≤8s, DTB-bind precheck, EXP-A→B→C→D flow);
   (b) board-A READ-ONLY recon de-risked EXP-C: /proc/iomem shows AO block claims end at
       ir@580 (c81005bf) — 0xc81009880 UNCLAIMED by any driver, so ao_peek collision is
       impossible (only residual risk = secure-trap SError, costs just the 8s alarm return);
       SCPI mailbox live on fleet kernel (mailbox@c883c404 claimed, scpi_sensors hwmon bound)
       → WAKEUP_REASON_GET/CLR 0x30/0x31 available to the final driver via scpi_protocol API.
=> TOOLING READY 2026-12-12 15:1x (no-board entry): EXP-B/C/D test ko written + built —
   `src/gxl-wake-test/gxl-wake-test.c` (inert at load; sysfs /sys/kernel/gxl_wake/:
   `arm` = SMC 0x82000042 issued immediately AND re-issued at PM_SUSPEND_PREPARE (one-shot,
   covers both BL30 latch interpretations), `disarm`, `exit`/`debug` = exit_reg/VRTC readback,
   `ao_peek`/`ao_poke`/`ao_arm` = EXP-C primitives for the inferred 0xc81009880 block
   (WARNING: first peek may SError-hang if region is secure-trapped — bench only);
   pm notifier auto-prints resume method on every PM_POST_SUSPEND = EXP-D for free).
   Built vs board 7.2 worktree: vermagic 7.2.15-edge-meson64 ✓, all 17 undefined syms
   exported (compiled -fno-stack-protector to dodge the stale-symvers __stack_chk_guard trap).
   `scripts/build-ko.sh` (rebuild), `scripts/deploy-test-ko.sh <ip>` (scp+insmod+rmmod verify),
   `scripts/exp-ab.sh arm0|arm6 [wait<=8]` (full EXP-A/B run incl. HandlePowerKey=ignore,
   ≤8s RTC backstop guard, post-resume forensics to /root/exp-ab.log).
   - Artifact: ~/scratch/gxl-wake-test.ko md5 950eb6966bde4780a9c728bd6ba70719.
     **REBUILT 2026-12-12 16:0x → md5 1421cff3f97e274bc5879a73c6dbdd83**: previous ko loaded
     [permanent] (rmmod EBUSY @ refcnt 0) — root cause: board worktree .config had silently
     lost DEBUG_INFO_BTF(+_MODULES)+STACKPROTECTOR_PER_TASK (olddefconfig-without-CROSS_COMPILE
     hazard); the 4 BTF fields in struct module shift .exit +24B, so __this_module.exit landed
     wrong and the kernel saw init&&!exit → permanent. FIX: worktree .config RESEEDED from the
     board's own /boot/config-7.2.15-edge-meson64 + olddefconfig INSIDE the container (pahole
     required — BTF depends on PAHOLE_VERSION>=122; a pahole-less run poisons .config with
     explicit "not set" — re-seed after any such failure). build-ko.sh hardened: runs
     syncconfig before the M= build (M= builds NEVER regenerate autoconf.h) + BTF guard.
     This also un-breaks WiFi-loop module builds against the same worktree.
=> ENTRY 2026-12-12 15:3x (all 3 benches still dark; board-C UART silent again): vendor
   gx_pm.c re-read → debug_reg is a WRITABLE time_out knob (see Established facts) —
   ko rebuilt with writable `debug` attr (new md5 d41dab30c905cba6a28193829a5e1bab),
   scripts/exp-e.sh ladder tool written. EXP-E hypothesis now testable on first live board.

## Phase 0 SOLVED (2026-12-12 13:2x)
Root cause of the gpio-keys EINVAL was NOT the GIC/SPI-64 collision theory:
- gpio-keys GPIO-button form hardcodes `IRQF_TRIGGER_RISING|FALLING` (gpio_keys.c:599)
- `gxl_params` = INIT_MESON8_COMMON_DATA → `support_edge_both=false` →
  `meson8_gpio_irq_set_type` returns -EINVAL for BOTH **before** the GIC parent is called
- Collision theory disproven without reboot: vdec/esparser requests its IRQ only on device
  OPEN (not probe) — SPI 64 was free at idle all along (/proc/interrupts showed no holder)

FIX (DT-only, upstream-supported "purely interrupt-driven" form): button node declares
`interrupts-extended = <&gpio_intc 7 IRQ_TYPE_EDGE_FALLING>` and NO `gpios` property →
gpio-keys uses gpio_keys_irq_isr with irqflags=0 → trigger taken from DT → single
EDGE_FALLING accepted by meson8 set_type. Deployed on board-B: gpio-keys BOUND
(input0/event0, `32: meson-gpio-irqchip 7 Edge power` armed, zero EINVAL).

Event chain proven END-TO-END indirectly: `gpioset -c gpiochip0 7=0` (software falling
edge) → KEY_POWER reached systemd-logind → board performed a CLEAN POWER-OFF. Not a hang.
Consequence: board-B (board-B) is OFF, needs physical power cycle (no serial tap on board-B).
NEXT-BOOT CHECKLIST for board-B:
1. BEFORE any press injection: `HandlePowerKey=ignore` in /etc/systemd/logind.conf (drop-in)
2. Direct evtest capture: `evtest --capture /dev/input/event0` + gpioset pulse → down+up pair
3. Physical jumper press on GPIOAO_7 (user) → same events

### Phase 0 experiment queue — CLOSED
1. ~~clean collision test~~ SUPERSEDED (theory disproven by code reading + /proc/interrupts)
2. ~~different pin test~~ MOOT (channel allocation was never the problem)
3. DONE (read irq-meson-gpio.c: child rejects BEFORE parent; GIC rejection path never reached)
4. MOOT (channel-interrupts 64-71 overlap with vdec is real but harmless — vdec irq is lazy-requested)
5. Phase 1 GO: CBUS intc still cannot wake deep suspend — meson_gpio_irq_chip has
   IRQCHIP_SKIP_SET_WAKE (irq_set_irq_wake does not propagate) AND the CBUS block dies
   in suspend. Binding success ≠ wake capability. Phase 1 (AO intc RE) is the remaining work.

## Phase 1: AO-side wake arming — RE COMPLETE 2026-12-12 (docs/phase1-ao-wake-re.md)
**Architecture answer: wake is a BL30 (AO ARC MCU) firmware feature, NOT a Linux irqchip.**
- No vendor tree (3.14 LE, 4.9 deadpool GX DTs incl. p281/p212 refs) carries an AO gpio-intc
  DT node; vendor power key = `gpio_keypad` POLLING mode; mainline AO-intc pattern exists
  only for the new A4 SoC. The old "AO intc DT + irq-meson-gpio params" deliverable sketch
  is REPLACED by: wake-arming driver (SMC + resume key-synthesis).
- Wake arming = SMC `0x82000042` with reason value (pm.h: POWER_KEY_WAKEUP=6, RTC=3,
  REMOTE=2, CEC=8, ETH_PHY=10) — vendor gx_pm.c `suspend_reason_store`; BL30 log line
  "process command 00000006" matches value 6 exactly (Libre Computer field log, GXL).
  **FALSIFIED 2026-12-13 (docs/bl31-re-findings.md §3/§6): vendor call site is dead
  code AND the real 0x42 handler = STATUS_REG3 bit-8 sticky flag, not a reason arm.
  NO AP wake-arm SMC exists; "process command 6" = suspend CMD code (bl30 doc §7).**
- Resume forensics: `exit_reg = 0xc810023c` upper nibble = resume method (vendor pm node);
  `debug_reg = 0xc81000a8` = VRTC (BL30 suspend timer).
- The real edge during suspend is eaten by BL30 (GIC dead) — vendor synthesizes the keypress
  in gpio_keypad RESUME when get_resume_method()==POWER_KEY_WAKEUP. Our design must do the same.
- Armbian fleet suspend patch sends NO wake SMC, yet RTC alarm wakes → BL30 watches RTC
  unconditionally; whether it also watches AO GPIO unconditionally = EXP-A (free test).
- CBUS intc map cross-checked vs official S905X GPIO User Guide: STATUS/CLEAR=cbus 0x2620,
  PIN_SEL=0x2621/2 (gpioAO inputs 13..0 → GPIOAO_7=input 7 ✓), FILTER gives [3n]*125ns
  HW debounce — button bounce handled in HW.
- AO intc block @0xc81009880 remains ARCHITECTURAL INFERENCE (CBUS+0x9880 mirror) — EXP-C
  write-readback settles it.

### ENTRY 2026-12-12 17:2x (all 4 boards still dark; board-C UART re-probed silent — no power
   cycle yet): board-independent deliverable — PRODUCTION wake-arming driver written + built:
   `src/gxl-ao-wake/gxl-ao-wake.c` (DT-gated platform driver: pm_notifier issues SMC
   0x82000042(reason=6) at PM_SUSPEND_PREPARE iff device_may_wakeup (DT `wakeup-source`),
   reads exit_reg>>28 at PM_POST_SUSPEND and synthesizes KEY_POWER down+up on its own
   input device when method==POWER_KEY — the vendor gpio_keypad RESUME pattern; optional
   2nd reg entry = EXP-C AO-intc contingency arming, off by default so the inferred
   0xc81009880 is never touched until proven). Built vs board 7.2 worktree: vermagic
   7.2.15-edge-meson64 ✓, zero warnings, all syms standard exports, md5 9acd7f1c1e992fe18f9049d7540dc116
   (scratch/gxl-ao-wake.ko). `scripts/build-ko.sh` parameterized (module name arg).
   DT node ready at `dt/ao-wake-snippet.dtsi` — fold into board DTS only after EXP-A/B/C
   verdict picks the arming path. Kit verification this entry: ko md5 1421cff3 DOES carry
   the writable `debug` attr (source 15:33 < build 15:59), and EXP-F pre-write semantics
   confirmed against rtc-meson-vrtc.c source: driver writes RELATIVE alarm_secs to
   0xc81000a8 at plain-suspend — same units as the ko write; wakealarm=0 → alarm_time=0
   → driver write skipped → pre-write survives. EXP-F/E/A/B remain board-gated.

## ENTRY 2026-12-12 17:4x (all 4 boards still dark; UART ttyUSB0 + ttyACM0 both silent —
   board-C truly asleep, no power cycle yet): board-independent — PATCHED vrtc SAFETY .ko
   BUILT + BINARY-VERIFIED: `src/rtc-meson-vrtc/` (worktree driver copy + patches/0001
   -EBUSY return), built via build-ko.sh vs board 7.2 worktree → vermagic
   7.2.15-edge-meson64 ✓, md5 e544347f5ea234584d8587499dbe7714
   (scratch/rtc-meson-vrtc-patched.ko); objdump proves `mov w0,#-16` right after the
   _dev_err call in meson_vrtc_suspend. 15 undefined syms = same set as stock (patch adds
   no symbols). `scripts/deploy-vrtc-patch.sh <ip>` written: md5-verified scp, .orig
   backup, live rmmod+insmod swap with auto-restore-on-failure, else on-disk stage +
   reboot; acceptance test documented in header (elapsed-alarm suspend must be REFUSED —
   run on serial board first). THIS KO IS THE UNBLOCKER: once live, an eaten alarm window
   refuses suspend instead of silently bricking → re-gates unattended EXP-A/B/F on
   no-serial benches (board-B/board-A) after acceptance on board-C (serial).
   NEXT when a board returns: (0) deploy+accept vrtc patch (board-C serial first),
   (1) EXP-F 60s run on board-C, (2) EXP-E ladder with `echo 'file rtc-meson-vrtc.c +p'`
   dynamic-debug on.

## ENTRY 2026-12-12 17:5x (all 4 boards still dark; board-C UART ttyUSB0 + ttyACM0 re-probed
   SILENT — no power cycle yet): board-independent — EXP SCRIPT AUDIT + HARDENING.
   Verified the patched-vrtc ↔ EXP-F interaction against driver source: the -EBUSY
   refusal sits INSIDE `if (vrtc->alarm_time)`, so EXP-F (wakealarm cleared →
   alarm_time==0) is NOT refused — compatible, but also NOT protected by the refusal
   net (EXP-F stays user-present class; documented in deploy-vrtc-patch.sh header).
   FOUND+FIXED false-RESUMED hazard: all 3 exp scripts treated `systemctl suspend`
   returning as proof of resume — with the patched ko a REFUSED suspend returns
   instantly and would log a bogus verdict; worse, an elapsed backstop alarm left
   armed silently blocks every later suspend. Scripts now branch on logind rc:
   refusal → explicit "SUSPEND REFUSED" log + `echo 0 > wakealarm` cleanup + exit 2
   (exp-f refusal flagged unexpected). Acceptance recipe gained the stale-alarm
   cleanup step. All scripts sh/bash -n clean.
   NEXT when a board returns: (0) deploy+accept vrtc patch (board-C serial first),
   (1) EXP-F 60s run on board-C, (2) EXP-E ladder with `echo 'file rtc-meson-vrtc.c +p'`
   dynamic-debug on.

## ENTRY 2026-12-12 18:0x (all 4 boards still dark; board-C UART ttyUSB0 SILENT again;
   ttyACM0 identified = Helios64's RP2040 button daemon (v5, answers `press|long|
   holdup|release|status`) — NOT usable for fleet power cycles, HEVC journal already
   proved this; Helios64 itself currently down): board-independent deliverables:
   1. vrtc safety patch polished for posting: commit-message re-wrapped (checkpatch
      75-col), stale "suspend_noirq" wording corrected to "suspend callback" in the
      patch + exp-f.sh comments (matches the 17:1x SIMPLE_DEV_PM_OPS finding).
      checkpatch vs board 7.2 meson worktree: 0 errors, only false-positive
      "Unknown commit id 6ef35398e827" (commit VERIFIED present in that tree —
      checkpatch git-lookup quirk in worktrees). `git apply --check` CLEAN.
   2. NEW `scripts/first-boot.sh <ip> [--deploy]` — one-ssh recovery battery for the
      moment a board returns: boot_id/uptime, gpio-keys bind + AO_7 irq armed,
      HandlePowerKey=ignore, rtc0+vrtc live, stale-wakealarm warning, on-disk vrtc
      md5 (patched vs stock), phy-relink hook, AllowSuspend, cpu-boost derate, ko
      staging — PASS/FAIL verdict + deploy chain gate.
   3. NEW `scripts/accept-vrtc.sh <ip>` — gated acceptance test for the patched ko:
      arms an ELAPSED alarm then attempts suspend; PASS = suspend REFUSED. Hard
      gates: on-disk md5 must equal patched build; non-serial boards need FORCE=1
      (a stock-live module turns this test into the exact brick it detects);
      uptime>20min ⇒ reboot-first warning (live-vs-disk module skew); clears the
      stale elapsed alarm after the run (otherwise every later suspend refuses).
   NEXT when a board returns: `scripts/first-boot.sh <ip> --deploy` →
   accept-vrtc.sh on board-C (serial) → EXP-F 60s → EXP-E ladder.

## ENTRY 2026-12-12 18:2x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT again, no power cycle yet): board-independent — PRE-BOARD CODE REVIEW of the
   production driver `src/gxl-ao-wake` + artifact hardening:
   - Enum assumption VERIFIED: vendor gpio_keypad.c compares `get_resume_method()`
     against the SAME pm.h enum (POWER_KEY_WAKEUP=6) we pass to the SMC → the driver's
     `resume_method == reason` comparison is vendor-grounded, not guessed.
   - EXP-C contingency encoding VERIFIED vs mainline irq-meson-gpio.c:396 — EDGE_FALLING
     = set BOTH edge-bit BIT(ch) and low-bit BIT(16+ch) (filter inverts for GIC); our
     contingency write matches (RMW preserved).
   - GAP FOUND: vendor synthesizes then calls `scpi_clr_wakeup_reason()`; we cannot —
     `scpi_send_message()` is static in the fleet tree (Module.symvers exports only
     `get_scpi_ops`, no raw-command slot). Documented as KNOWN GAP in driver; benign
     here (sticky power-key watch only re-arms what we want armed). Mitigation added:
     `pre_exit` nibble snapshot at PM_SUSPEND_PREPARE + STALE-AMBIGUOUS log line at
     resume = EXP-D forensics for whether exit_reg is rewritten per wake type.
   - Minor: `%ld`→`%lu` for res.a0; PM_POST_SUSPEND no longer logs "not power-key"
     when device isn't wakeup-armed.
   - ko REBUILT (BTF guard passed, vermagic 7.2.15-edge-meson64 ✓): md5 52dcef9c29c627e5068b005025117d9b
     (supersedes 9acd7f1c from 17:2x).
   - ARTIFACT PRUNE PROTECTION: all three verified kos now committed under `artifacts/`
     (scratch dir is 24h-pruned); deploy-test-ko.sh + deploy-vrtc-patch.sh default to
     repo artifacts with scratch fallback. Kit md5 ledger: gxl-wake-test 1421cff3,
     rtc-meson-vrtc-patched e544347f, gxl-ao-wake 52dcef9c.
   NEXT when a board returns: unchanged — `scripts/first-boot.sh <ip> --deploy` →
   accept-vrtc.sh on board-C (serial) → EXP-F 60s → EXP-E ladder.

## ENTRY 2026-12-12 18:4x (all 4 boards dark; board-C UART ttyUSB0 re-probed SILENT —
   no power cycle yet): board-independent — SCRIPT↔KO INTEGRATION AUDIT + USER GUIDE.
   - Verified every exp script's sysfs usage against gxl-wake-test.c source: kobject
     `/sys/kernel/gxl_wake` (under kernel_kobj ✓), attrs arm(WO,reason)/disarm(WO)/
     exit(RO)/debug(0600 RW)/ao_peek/ao_poke/ao_arm — all paths+semantics match
     exp-ab/e/f.sh. Cosmetic-only finding: gxl-wake-test issue_arm still prints
     res.a0 with %ld (fixed in gxl-ao-wake only) — NOT rebuilt: artifact md5 ledger
     keys on the verified 1421cff3 build; zero functional impact.
   - NEW `docs/button-test-guide.md` — user-facing physical instructions for EXP-A/B
     rounds: TSOP pinout (OUT=GPIOAO_7 pin1, GND pin2, NEVER VCC pin3), one-tap
     OUT→GND gesture, session ping protocol ("SUSPEND IN 10s" → "SUSPEND NOW"),
     final hardware = momentary button OUT-pad→GND replacing the TSOP.
   NEXT when a board returns: unchanged — `scripts/first-boot.sh <ip> --deploy` →
   accept-vrtc.sh on board-C (serial) → EXP-F 60s → EXP-E ladder; EXP-A/B press rounds
   per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 18:5x (all 4 boards dark; board-C UART ttyUSB0 re-probed SILENT —
   no power cycle): board-independent — VENDOR VRTC/PM RE + PRODUCTION FIX 0002.
   - Fetched deadpool 4.9 sources (cached ~/scratch/vendor49/):
     `drivers/amlogic/vrtc/aml_vrtc.c`, `pm/gx_pm.c`, `pm/vad_power.c`,
     `irqchip/irq-meson-gpio.c`, `include/linux/amlogic/pm.h`. Full write-up:
     docs/vendor-vrtc-alarm-re.md. HEADLINE: the vendor programs the AO alarm
     countdown AT SET_ALARM TIME (field-proven flow on this silicon+BL30) —
     mainline's defer-to-suspend is the anomaly. H2 (BL30 clobber) strongly
     DISFAVORED: vendor's pre-freeze write survives to BL30 latch by design.
     Also: complete resume-method nibble map (AUTO_WAKEUP=7 = time_out/alarm
     fire — EXP-D verdict must accept {3,7} as alarm-wake, not just 3);
     vendor irqchip is CBUS-only IRQCHIP_SKIP_SET_WAKE (Phase-1 re-confirmed);
     vad_power is FREEZE-mode-only (no hidden alarm interaction).
   - NEW `patches/0002-rtc-meson-vrtc-program-alarm-at-arm-time.patch` (stacks
     on 0001): arm-time HW write + HW clear on alarm disable (vendor never
     cleared on disable — stale-countdown bug we fix properly). Series
     0001+0002 = the production form of EXP-F: `rtcwake -m no -s 60` alone
     pre-arms the hardware, ko `debug` pre-write no longer needed.
     git-apply-check CLEAN vs board 7.2 worktree, checkpatch 0 errors
     (1 known false-positive commit-id warning).
   - rtc-meson-vrtc-patched.ko REBUILT with 0001+0002: vermagic
     7.2.15-edge-meson64 ✓, both patch markers present in binary
     (strings: "alarm armed at set time" + "alarm time already passed"),
     md5 985e62b99b6b2f35a1366766bb45ab45 (supersedes e544347f; accept-vrtc.sh
     + first-boot.sh ledgers updated). artifacts/ refreshed.
   - Kit md5 ledger NOW: gxl-wake-test b56b4cb2 (rebuilt 19:2x — full
    vendor resume-nibble map incl. AUTO(7); see entry below),
    rtc-meson-vrtc-patched
     985e62b9, gxl-ao-wake 52dcef9c.
   NEXT when a board returns: unchanged chain — `scripts/first-boot.sh <ip>
   --deploy` → accept-vrtc.sh on board-C (serial) → EXP-F 60s (now ALSO testable
   in production form: plain `rtcwake -m no -s 60` with the 0002 ko live) →
   EXP-E ladder.

## ENTRY 2026-12-12 19:2x (all 4 boards dark; board-C UART ttyUSB0 re-probed SILENT —
   no power cycle): board-independent — KIT GAP CLOSED from the 18:5x vendor RE.
   - `gxl-wake-test.c` reason_name() carried only a 5-value subset — an AUTO(7)
     alarm wake (the headline Finding-2 risk: vendor may report 7, not 3) would
     have logged as "other" and could mis-verdict EXP-D/E/F. Replaced with the
     FULL vendor pm.h nibble map 0..10 (UNDEFINED/CHARGING/REMOTE/RTC/BT/WIFI/
     POWER_KEY/AUTO(time_out)/CEC/REMOTE_CUS/ETH_PHY) + comment stating the
     verdict rule {3,7}=alarm, 6=button. Also fixed the known cosmetic %ld→%lu
     on res.a0/a1 (was deliberately left at 18:4x only to avoid a rebuild;
     rebuild was needed anyway).
   - ko REBUILT via build-ko.sh (BTF guard passed, vermagic 7.2.15-edge-meson64 ✓,
     new strings binary-verified): md5 b56b4cb25ffc24668deca3df10f0f69e
     (supersedes 1421cff3; first-boot.sh ledger + artifacts/ updated;
     deploy-test-ko.sh computes md5 dynamically — no change needed).
   - Push status verified: private mirror/master == HEAD (dual-fans to GitHub).
   NEXT when a board returns: unchanged chain — `scripts/first-boot.sh <ip>
   --deploy` → accept-vrtc.sh on board-C (serial) → EXP-F 60s (production form:
   plain `rtcwake -m no -s 60` with 0002 ko live) → EXP-E ladder; EXP-D
   verdict now self-labeling via ko dmesg line.

## ENTRY 2026-12-12 19:4x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT, no power cycle): board-independent — VENDOR SUSPEND/RESUME FLOW AUDIT
   (docs/vendor-vrtc-alarm-re.md addenda):
   - Assignment audit: vendor globals `wakeup`/`wakeup_time` are written ONLY via
     debugfs → the aml_vrtc_suspend alarm re-write and the vrtc-resume
     KEY_POWER synthesis are DEBUG HOOKS, not production flow. Production
     arming = set-time write ONLY (H2 disfavored even harder); production
     button synthesis = gpio_keypad RESUME (what gxl-ao-wake copies). Caught
     a mid-entry misread of mine before it reached the ROADMAP — the suspend-time
     re-write looks like vendor dual-write but is gated off.
   - Mainline parity CONFIRMED: fleet-tree meson_vrtc_resume() already zeroes
     alarm reg + alarm_time (diffed vs 6.18 worktree source) → no stale-
     countdown phantom-wake gap; 0002 needs no resume-side change.
   - gx_pm.c: suspend entry (meson_gx_suspend = arm_cpuidle_suspend) carries NO
     wake-reason arg — arming is exclusively the standalone SMC 0x82000042
     issued pre-entry via sysfs store → validates gxl-ao-wake's
     PM_SUSPEND_PREPARE arm timing (same position as vendor expectation).
   Kit md5 ledger unchanged (gxl-wake-test b56b4cb2, rtc-meson-vrtc-patched
   985e62b9, gxl-ao-wake 52dcef9c). Board-gated chain unchanged.
   NEXT when a board returns: `scripts/first-boot.sh <ip> --deploy` →
   accept-vrtc.sh on board-C (serial) → EXP-F 60s (production form: plain
   `rtcwake -m no -s 60` with 0002 ko live) → EXP-E ladder; EXP-A/B press
   rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 19:4x→20:0x (all 4 boards dark — ping sweep + board-C UART ttyUSB0
   re-probed SILENT, no power cycle): board-independent — SOURCE-DRIFT FIX + FINAL RUNBOOK.
   - HAZARD FOUND: the board Armbian tree DTS
     (patch/kernel/archive/meson64-7.2/dt/meson-gxlx2-s905w-q96x-board.dts) was 3
     generations behind the repo dt/ source of truth: NO gpio-keys button, still
     `/delete-property/ clocks` (DVFS-broken), and NO cpu-boost disable at source
     → any image rebuild from that tree would ship a 1632-boost (darkness cause),
     DVFS-broken, button-less DTB. The 13:33 button DTB had been built by copying
     repo dt/ DTS straight into the worktree, bypassing the archive — which is why
     the deployed boards were right but the tree was silently stale.
     FIX: archive DTS synced to repo dt/ (backup .pre-button-sync.bak kept);
     worktree copy verified already-matching; recompiled in worktree — compiles
     clean, DTB phandle-normalized-diff EQUIV to the deployed artifact
     (gpio-keys ✓, cpu-boost disabled ✓, zero delete-property, scpi_dvfs ✓).
     Rule now true at all four locations: repo dt/ == board archive == worktree == on-board.
   - NEW docs/aml3-production-deploy-runbook.md — the final acceptance gate as an
     executable checklist: hardware (TSOP→momentary button, OUT-pad→GND, never VCC),
     ordered software stack (first-boot battery → vrtc-patched ko on-disk →
     wake path per EXP verdict: EXP-A pass = NOTHING MORE NEEDED (DTB-only stack),
     EXP-B pass = ao-wake-snippet fold-in + gxl-ao-wake ko), apt-mark hold +
     cpu-boost re-verify guards, 3× press acceptance protocol, rollback points
     (UART manual-boot always available on board-C), post-acceptance cleanup.
   Kit md5 ledger unchanged (gxl-wake-test b56b4cb2, rtc-meson-vrtc-patched
   985e62b9, gxl-ao-wake 52dcef9c — artifacts/ re-verified against ledger this entry).
   NEXT when a board returns: `scripts/first-boot.sh <ip> --deploy` →
   accept-vrtc.sh on board-C (serial) → EXP-F 60s (production form: plain
   `rtcwake -m no -s 60` with 0002 ko live) → EXP-E ladder; EXP-A/B press
   rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 20:0x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT, no power cycle): board-independent — EXP-B PATH PRE-BUILT (no build stall
   during a live session).
   - NEW `scripts/build-dtb.sh`: codifies repo dt/ → board 7.2 worktree sync, builds
     BOTH DTBs, verifies via dtc round-trip (gpio-keys present, cpu-boost disabled in
     both, ao-wake absent in v2 / present+wakeup-source+keycode in v3), stages to
     `artifacts/dtb/`. Ran clean: v2 rebuild md5 6a3f1ca45a86e83c98fb53da9e5dbb45 =
     BIT-EXACT vs the deployed artifact dt/*.dtb (0 normalized diff lines);
     v3 (`meson-gxlx2-s905w-q96x-board-ao-wake.dtb`, md5 b5485bba64065df2f5c429b073c1d0a9)
     differs from v2 by EXACTLY the ao-wake node.
   - v3 node verified against `src/gxl-ao-wake` driver source: compatible match,
     reg entry 0 = AO ctrl window (exit_reg/alarm inside), no 2nd entry (EXP-C
     contingency stays off), wakeup-source gates device_may_wakeup → SMC arm.
   - Consequence: EXP-B pass now costs one deploy step (v3 DTB + gxl-ao-wake.ko),
     not a build+verify cycle. Re-run build-dtb.sh after ANY dt/ source change.
   NEXT when a board returns: unchanged chain — `scripts/first-boot.sh <ip>
   --deploy` → accept-vrtc.sh on board-C (serial) → EXP-F 60s (production form: plain
   `rtcwake -m no -s 60` with 0002 ko live) → EXP-E ladder; EXP-A/B press
   rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 20:1x→20:5x (FLEET RETURNED at 20:00 — user power-cycled all 4;
   ended with board-A/board-B/board-C needing one more power cycle): BOARD-GATED CHAIN OPENED,
   TWO ACCEPTANCE FAILURES FULLY ROOT-CAUSED, TOOLCHAIN FIXED.
   - board-C came back on the OLD v1 button DTB (gpio-keys `gpios` form → request_irq(32)
     EINVAL → probe failed — the Phase-0 bug; ROADMAP claim "button DTB deployed" was
     about a pre-v2 build). Deployed v2 DTB (artifacts/dtb md5 6a3f1ca4, bit-exact) to
     BOTH paths + backup .pre-button-v2.bak, staged patched vrtc ko, rebooted →
     first-boot battery ALL-GREEN (button irq32 armed, gpio-keys bound, vrtc disk=patched).
   - board-B gates fixed: HandlePowerKey=ignore drop-in deployed (was DANGEROUS — a press
     would poweroff), phy-relink hook copied from board-C.
   - ACCEPTANCE v1 on board-C FAILED: `systemctl suspend` with elapsed-epoch wakealarm
     PROCEEDED → board bricked in suspend (UART proof: "PM: suspend entry (deep)" then
     silence; console confirms boot healthy). Two independent root causes found:
     (1) TEST METHODOLOGY BUG: the RTC core consumes an already-elapsed alarm AT SET
         TIME (verified on board-B: `echo now-60 > wakealarm` → readback EMPTY; driver
         alarm_time cleared → suspend-time refusal guard `if (vrtc->alarm_time)` never
         reached). Correct recipe = `rtcwake -m no -s 2; sleep 3` (FUTURE alarm survives
         elapsed — no IRQ on vrtc to consume it = exact field H1 scenario).
     (2) INITRAMFS TRAP: Armbian uInitrd BUNDLES rtc-meson-vrtc.ko and loads ITS copy at
         boot — replacing /usr/lib/modules/.../ko alone changes NOTHING live (my earlier
         check "no rtc ko in initramfs" was a FALSE NEGATIVE: gzip -dc fails silently on
         the 64-byte u-boot header; correct extract = `dd bs=64 skip=1 | gzip -dc | cpio -t`).
         => both boards ran STOCK live despite patched disk. Patch itself still UNTESTED.
   - FIXES (all syntax-checked): `deploy-vrtc-patch.sh` now runs depmod + update-initramfs -u
     + mkimage uInitrd regen + EXTRACTS the ko back out of the final uInitrd to verify md5
     (INITRAMFS-VERIFIED gate); keeps uInitrd.orig backup; exit-code bug fixed (trailing
     `[ ] &&` made success exit 1 — would have tripped first-boot --deploy).
     `accept-vrtc.sh`: correct rtcwake recipe + LIVE-vs-DISK srcversion gate (refuses unless
     /sys/module/rtc_meson_vrtc/srcversion == modinfo disk) + sleep-5 after early-returning
     systemctl suspend (logind returns before the freeze — v1 printed a false verdict).
     `first-boot.sh`: VRTC_LIVE skew check (FAIL), SLEEP_CONF false-positive fixed
     (AllowSuspendThenHibernate=no was tripping it), uptime guard fixed (stat /proc/1 was
     garbage; now /proc/uptime).
   - FIXED deploy validated on live board-A: INITRAMFS-VERIFIED ✓ (Armbian update-initramfs
     converts to uInitrd itself; manual mkimage redundant but harmless) → rebooted board-A →
     DARK since (ARP incomplete; no serial; almost certainly the known warm-reboot PHY
     stall — board likely booted fine, uInitrd was bundle-verified; power cycle resolves
     either way; SD-root fallback: /boot/uInitrd-*.orig stock backup is on the card).
   - board-B bricked by acceptance v2 attempt BEFORE realizing the initramfs trap (same
     stock-live cause). board-D-wifi UP untouched.
   NEXT (after user power-cycles board-C/board-B/board-A): on board-C: `deploy-vrtc-patch.sh board-C`
   (fixed) → reboot → battery green incl VRTC_LIVE=matches-disk → `accept-vrtc.sh board-C`
   (first REAL test of patches 0001+0002) → EXP-F 60s → EXP-E ladder. board-B/board-A: same
   deploy+reboot to arm them, acceptance stays on board-C first per doctrine.

## ENTRY 2026-12-12 21:1x (board-D-wifi was UP = only live board; ended ALL 4 dark again):
   board-D-wifi PREPPED AS FULLY-ARMED BENCH #2 (non-suspend class per its gate), then lost to
   the warm-cycle:
   - Identity check: board-D-wifi IS board-family (`the x96Q S905L`, boots
     /usr/lib/linux-image-7.2.15-edge-meson64/amlogic/meson-gxlx2-s905w-q96x-board.dtb,
     cpu-boost already disabled on-disk) → v2 button DTB applies.
   - Mandatory pre-deploy diff (live DTB vs v2 artifact, dtc-normalized): delta is
     EXACTLY the intended changeset (gpio-keys irq-button node, DVFS clocks on cpu0-3,
     ir@580 disabled) — no board-specific on-disk surgery on board-D-wifi to lose.
   - Deployed: v2 DTB both applicable paths (backup .pre-button-v2.bak, md5 6a3f1ca4
     verified), /etc/systemd/logind.conf.d/90-ignore-powerkey.conf, phy-relink hook
     (rebuilt from scratch as tracked artifact scripts/10-phy-relink — it had only ever
     existed on-board), patched vrtc ko via FIXED deploy-vrtc-patch.sh → live rmmod
     refused (refcnt 1) → STAGED path: disk + initramfs regen, INITRAMFS-VERIFIED ✓
     (first clean run of the fixed script end-to-end).
   - Warm cycle (sysrq b) to activate → **DARK at +15 min, no serial on board-D-wifi, WiFi-only
     network, LAN MAC sweep found no lease.** Best explanation: board warm-boot eMMC
     big-read flake (PXE fallthrough, same class as board-C/board-C and the board-A dark-after-
     FIXED-deploy — which was blamed on PHY stall but shares this cause as an alternative).
     Cold boot (manual power cycle) is the recovery; the 20:00 cold boots were all clean.
   - LESSON: on board boards WITHOUT serial, prefer deferring reboots to user-present
     windows; disk-staged state survives, so deploy-then-reboot-later is strictly safer
     than deploy-and-immediately-warm-cycle. board-D-wifi's on-disk state is now fully armed:
     first power-on → `scripts/first-boot.sh board-D-wifi` should show ALL-GREEN incl.
     VRTC_LIVE=patched (initramfs carries it now) + gpio-keys bound → evtest capture
     gate can close on board-D-wifi OR board-B (whichever returns first).
   - ALL FOUR boards dark awaiting manual power cycles (board-A EXP-D brick, board-B acceptance
     brick, board-D-wifi warm-cycle dark, board-C acceptance brick). On board-C (serial) the chain
     resumes: deploy-vrtc-patch.sh (fixed) → reboot → battery → accept-vrtc.sh → EXP-F → EXP-E.

## ENTRY 2026-12-12 21:2x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT, no power cycle): board-independent — EXP-F PRODUCTION-FORM SCRIPT (the kit
   gap named by the 18:5x/20:0x entries: chain says "EXP-F 60s production form" but only
   the ko pre-write form existed).
   - NEW `scripts/exp-f-prod.sh <ip> <seconds>` — host-side orchestrator (accept-vrtc.sh
     style): gates on-disk md5 (985e62b9) + LIVE srcversion==disk (initramfs trap) +
     >8s needs FORCE=1; on-board body runs under setsid+nohup (survives the ssh drop
     across the freeze), enables `file rtc-meson-vrtc.c +p` dyndbg, ABORTS before the
     freeze if the 0002 "alarm armed at set time" marker is absent (proves the arm-time
     write actually ran), then plain `rtcwake -m no -s D && systemctl suspend`.
     Verdict from KERNEL PM stamps (dmesg suspend entry→exit delta vs D — userspace
     wall includes entry latency): ON-TIME ⇒ H1 confirmed + 0001+0002 VALIDATED (long
     backstops become trustworthy → re-gates EXP-A/B unattended-class runs); REFUSED ⇒
     entry latency > D (net works, retry bigger D); DARK ⇒ H2/H3 reopen, power cycle.
     Host polls D+240s and prints the full board log on return.
   - Wrapper + embedded body both syntax-checked (bash -n / sh -n).
   NEXT when a board returns: `scripts/first-boot.sh <ip> --deploy` →
   deploy-vrtc-patch.sh (fixed) → reboot → accept-vrtc.sh on board-C (serial) →
   **FORCE=1 exp-f-prod.sh <ip> 60 (user-present)** → EXP-E ladder; EXP-A/B press
   rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 21:4x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT via break+`id` echo test, no power cycle): board-independent — EXP SCRIPT
   AUDIT vs corrected alarm model; FOUND+FIXED A VACUOUS LIVE-GATE CLASS.
   - KEY FINDING: neither the stock nor the patched rtc-meson-vrtc ko carries a
     `srcversion` in .modinfo (objdump -s -j .modinfo on both builds: absent;
     worktree in-tree build same). The live-vs-disk gates built at 20:5x/21:2x
     were therefore BROKEN IN BOTH DIRECTIONS: accept-vrtc.sh/first-boot.sh
     compared empty==empty => always "MATCH" (would have passed stock-live —
     the exact initramfs trap they were meant to catch); exp-f-prod.sh had
     `[ -n "$SL" ]` => refused EVERY run (latent false-block, never exercised).
   - REPLACEMENT: FUNCTIONAL live-patched probe (safe, no suspend): enable dyndbg
     for rtc-meson-vrtc.c, `rtcwake -m no -s 300`, grep dmesg for the 0002
     "alarm armed at set time" marker (arm-time HW write = patched fingerprint;
     stock never prints it), clear alarm (harmless while awake — vrtc has no
     IRQ). CONFIG_DYNAMIC_DEBUG=y verified in the reseeded fleet config.
     Applied to accept-vrtc.sh (gate + NODYNDBG needs FORCE), first-boot.sh
     (VRTC_LIVE=patched|stock|unprobed; FAIL only when disk-patched+stock-live,
     so --deploy still works on stock boards), exp-f-prod.sh (host gate +
     stale comment fixes).
   - exp-ab.sh: added the same functional TRUST GATE before arming the ≤8s
     backstop — doctrine now enforced in-code: ≤8s is NOT trustworthy with
     stock live (board-A's 8s brick was stock-H1); stock-live => REFUSE unless
     FORCE=1. Header SAFETY text corrected.
   - exp-e.sh: stale header rewritten (time_out hypothesis DEAD since 16:4x —
     settimeout = alarm-reg pre-write = EXP-F ko form); prerequisites stated:
     ladder >8s requires accept-vrtc PASS + exp-f-prod PASS first.
   - exp-f.sh: marked SUPERSEDED by exp-f-prod.sh (kept as no-patched-ko
     fallback). docs/exp-runbook.md §0/§1 rewritten to corrected doctrine
     (chain: first-boot → deploy-vrtc-patch+reboot → accept-vrtc → FORCE=1
     exp-f-prod 60 → EXP-A/B press rounds → EXP-E ladder).
   - All 6 touched scripts sh/bash -n clean. Kit md5 ledger unchanged
     (gxl-wake-test b56b4cb2, rtc-meson-vrtc-patched 985e62b9, gxl-ao-wake 52dcef9c).
   NEXT when a board returns: chain per runbook — `scripts/first-boot.sh <ip>
   --deploy` → deploy-vrtc-patch.sh → reboot → accept-vrtc.sh board-C (serial,
   now with the FUNCTIONAL gate) → FORCE=1 exp-f-prod.sh <ip> 60 → EXP-E;
   EXP-A/B press rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 22:0x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT via break+`id` echo test, no power cycle): board-independent — FUNCTIONAL-GATE
   CHAIN FULLY VERIFIED (the 21:5x replacement probe validated against every layer):
   - Marker string identical at all layers: patch 0002 `dev_dbg "alarm armed at set
     time: %lds"` == artifacts/rtc-meson-vrtc-patched.ko strings == the grep pattern in
     all 4 scripts (accept-vrtc/exp-ab/exp-f-prod/first-boot); 0001 "already passed"
     marker present too.
   - Every script that greps the marker enables dyndbg FIRST (verified line-by-line) and
     clears wakealarm after — no vacuous-gate residue.
   - CRITICAL PREMISE PROVEN: CONFIG_DYNAMIC_DEBUG=y in the ACTUAL fleet kernel debs
     (extracted /boot/config-7.2.15-edge-meson64 from BOTH candidate linux-image debs
     P180f and Pf800 — host has no dpkg-deb; `ar x` + tar --wildcards works, data.tar is
     uncompressed). The 21:5x verification only covered the worktree config.
   - Marker placement verified in patch source: inside meson_vrtc_set_alarm, printed only
     when secs>0 → `rtcwake -m no -s 300` triggers it WITHOUT suspending (probe is safe
     on a live board); else-branch also HW-disarms on alarm clear (stale-countdown fix).
   => The board-return chain (first-boot --deploy → deploy-vrtc-patch → reboot →
   accept-vrtc → FORCE=1 exp-f-prod 60 → EXP-E) has no remaining unverified assumption.
   NEXT when a board returns: chain per runbook — `scripts/first-boot.sh <ip>
   --deploy` → deploy-vrtc-patch.sh → reboot → accept-vrtc.sh board-C (serial,
   now with the FUNCTIONAL gate) → FORCE=1 exp-f-prod.sh <ip> 60 → EXP-E;
   EXP-A/B press rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 22:2x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT via break+`id` echo test, no power cycle): board-independent — UPSTREAM POSTING
   KIT for the vrtc patch series (posting was "awaits user"; now also fully de-risked):
   - NEW `docs/upstream-posting-kit.md`: apply+checkpatch VERIFIED against real upstream
     master (v7.4-rc6 tip 007722b8211f, via worktree from the board bare clone):
     0001 applies clean, 0002 stacks clean, checkpatch --strict 0/0/0 both,
     `Fixes: 6ef35398e827` confirmed present upstream. Master's extra file touch
     (4dd10fbbeb9c treewide devm_kmalloc_obj) does not affect the hunks.
   - Routing settled from MAINTAINERS + file git log: To: Alexandre Belloni (RTC subsys),
     Cc: linux-rtc, linux-amlogic, Neil Armstrong (driver author), Martin Blumenstingl.
     Trap avoided: "AMLOGIC RTC DRIVER" MAINTAINERS section is the A4 driver only — wrong
     route for meson-vrtc.
   - Cover letter drafted + format-patch/send-email regeneration recipe (fixes the
     [PATCH]/[PATCH 2/2] numbering + missing diffstat in the stored files). HARD GATE
     written into the kit: the cover letter's "wakes on time" claim may only be sent
     after accept-vrtc PASS + exp-f-prod ON-TIME on a real board.
   NEXT when a board returns: chain per runbook — `scripts/first-boot.sh <ip>
   --deploy` → deploy-vrtc-patch.sh → reboot → accept-vrtc.sh board-C (serial,
   functional gate) → FORCE=1 exp-f-prod.sh <ip> 60 → EXP-E; EXP-A/B press
   rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 22:3x (all 4 boards dark — ping sweep + board-C UART ttyUSB0 re-probed
   SILENT, no power cycle): board-independent — STOCK ANDROID VENDOR DTBs EXTRACTED +
   PHASE-1 RE CORROBORATED (docs/vendor-stock-dtb-corroboration.md, artifacts in
   dt/vendor-stock/).
   - The dump-triage skill's "boot is encrypted" claim is WRONG for this dump: boot
     partition (MPT @0x4fc00000) is plaintext ANDROID!; second-stage gzip @0xaf1000 holds
     the AML_ multi-DTB table → 6 DTBs = gxlx2 p291/board-D × 1g/2g/3g — the fleet's OWN
     board types from its factory firmware.
   - CONFIRMED on real board firmware: /pm exit_reg 0xc810023c + debug_reg 0xc81000a8
     (byte-exact vs our kos); aml_vrtc alarm_reg_addr == debug_reg (4th proof of the
     16:4x correction); NO AO gpio-intc node exists (only GIC + CBUS @c1109880,
     channel-interrupts SPI 64–71) and ZERO wakeup-source properties → Phase-1
     "wake = BL30 feature, not a Linux AO irqchip" is now hardware-firmware-proven;
     wake SMC 0x82000042 sits inside the vendor secmon SMC space (in_base 0x82000020).
   - NEW LEAD for EXP-E: vendor watchdog node carries suspend_timeout=6 / firmware_timeout=6
     (s). Possible BL30 suspend window — correlates eerily with our ≤8s-only proven alarms.
     EXP-E rule strengthened: read exit_reg>>28 after EVERY rung, accept {3,7} as
     alarm-family; a ~6s AUTO(7) wake regardless of alarm duration = BL30 window confirmed.
   - IR line ground truth: rc@c8100580 (AO bus, GIC SPI 196, pinctrl function "remote") —
     GPIOAO_7 muxes into the IR controller block, not the CBUS intc; EXP-A prior unchanged
     (no evidence BL30 watches AO GPIO unconditionally — still the open question).
   NEXT when a board returns: unchanged chain per runbook — `scripts/first-boot.sh <ip>
   --deploy` → deploy-vrtc-patch.sh → reboot → accept-vrtc.sh board-C (serial, functional
   gate) → FORCE=1 exp-f-prod.sh <ip> 60 → EXP-E (now with the exit_reg-per-rung rule);
   EXP-A/B press rounds per docs/exp-runbook.md + docs/button-test-guide.md.

## ENTRY 2026-12-12 22:4x→23:0x (FLEET RETURNED ~22:31 — user power-cycled all 4; ended
   with board-C dark again from a LEGITIMATE EXP-F brick; other 3 fully armed):
   ACCEPTANCE PASSED + EXP-F RUN (DARK verdict) + 2 script bugs fixed.
   - board-C (serial): deploy-vrtc-patch.sh (fixed) → INITRAMFS-VERIFIED → warm reboot
     (clean, UART-monitored to login) → first-boot ALL-GREEN with VRTC_LIVE=patched.
   - **accept-vrtc.sh on board-C = FIRST REAL HW TEST OF PATCHES 0001+0002: PASSED.**
     Serial proof: `meson-vrtc c81000a8.rtc: alarm time already passed: -2s.` +
     `dpm_run_callback(): platform_pm_suspend returns -16` → deep suspend REFUSED,
     logind's s2idle fallback ALSO refused, board survived + PHY re-linked itself.
     The silent-brick failure mode is now a loud refusal. Unattended suspend class
     re-gated on all patched-live boards.
   - BUGS FOUND+FIXED during acceptance: (1) functional-gate variable capture was
     polluted by rtcwake's stdout banner → strict `!= MATCH` comparison failed on a
     genuinely-patched board (false STOCK reading); accept-vrtc.sh + exp-f-prod.sh
     probes now `| tail -1`. (2) accept-vrtc verdict was `systemctl suspend` rc-based
     — but logind returns rc=0 ASYNC even when the kernel later refuses (first run
     printed a false FAIL while serial proved -EBUSY). Verdict = refusal-marker
     DELTA in dmesg after sleep 6; ssh-death (rc 255) mapped to likely-brick hint.
   - **EXP-F production form (`FORCE=1 exp-f-prod.sh board-C 60`): verdict DARK.** Board
     suspended with the 60s arm-time alarm (0002 marker confirmed by the body's own
     abort-gate) and did NOT return in 300s; UART echo-dead = truly frozen in suspend
     (not a resume crash — wired end0 + phy-relink would have restored ssh).
   - KEY ANALYSIS (reframes the whole flakiness model): with 0001+0002 live, the
     driver's suspend-time write STILL lands (remaining ~57s > 0 → normal path), so
     exp-f-prod is behaviorally identical to stock for non-elapsed alarms ⇒ EXP-F
     DARK proves: a ~57-60s countdown sitting in the alarm reg at suspend entry does
     not fire, no matter when it was written. Combined with ≤8s firing 2/2: the
     discriminator is the COUNTDOWN VALUE AT ENTRY (fires ≤~8s, dead ≥~15s) — fits
     the 22:3x vendor lead (suspend_timeout=6s). H1 (elapsed-window) is real but is
     only the entry-latency edge case; the primary wall is a BL30-side window/limit
     (H2/H3 refined). EXP-E ladder (5/8/15/25s + exit_reg>>28 per rung, accept {3,7})
     on board-C maps the exact boundary — now the critical-path experiment.
   - Fleet live-vrtc census (functional probe): board-A PATCHED-live, board-D-wifi PATCHED-live
     (both cold boots picked up the fixed initramfs deploys from 20:5x/21:1x — the
     INITRAMFS-VERIFIED pipeline works end-to-end); board-B was stock-live → deployed
     (fixed script) + warm reboot clean → PATCHED-live + BUTTON_IRQ armed.
   - board-C needs one more manual power cycle (stuck in EXP-F suspend; on-disk state fully
     armed — cold boot returns it patched-live, no redeploy needed).
   - Posting gate status: accept-vrtc PASS achieved; upstream cover letter still
     blocked on exp-f-prod ON-TIME (not achieved — DARK). Patches 0001+0002 remain
     locally validated only; do NOT post the "wakes on time" claim yet.
   NEXT: on board-C return → EXP-E ladder (user-present, exit_reg per rung). EXP-A/B
   press rounds can run on board-B (patched-live now, button armed, backstop ≤8s
   trustworthy) — needs user at the bench for the physical GPIOAO_7→GND short.

## ENTRY 2026-12-12 23:2x→23:5x (board-B/board-D-wifi/board-A UP, board-C dark; ended with board-B DARK —
   no-alarm suspend, needs power cycle): **EXP-D CLOSED + ALARM-UNITS DISCOVERY (M2) —
   reframes the entire flakiness model. 3 suspend runs, 2 boards.**
   - EXP-D on board-A (proven-safe 8s recipe, ko gxl-wake-test b56b4cb2 live, dyndbg on):
     board resumed, `exit_reg 0x03b00000→0x73b00000` ⇒ **nibble 7 = AUTO(time_out), NOT
     RTC(3)** — first live exit_reg readout; rewritten per wake; RE {3,7}=alarm-family rule
     field-proven. Second run on board-A + one on board-B: same nibble 7.
   - **FREEZE-DURATION MEASUREMENT (the thing never measured until now):** kernel timestamps
     + uptime↔wall cross-check (lost ≈0.4-1s ⇒ arch timer SURVIVES deep suspend, kernel
     timestamps are truthful across freeze): run1 board-A froze ~2ms, run2 board-A ~15ms,
     run3 board-B ~13ms — **every "8s alarm wake" actually woke in milliseconds.**
   - Vendor source check: aml_vrtc_set_alarm writes RELATIVE SECONDS (same as mainline) —
     so the ms-fire is a HW/BL30 unit property, not a vendor-vs-mainline divergence.
     **MODEL M2: the 0xc81000a8 countdown is consumed as fast entries (~32.768 kHz), not
     seconds — value 9 ⇒ ~0.3ms ⇒ observed 13ms wake.** All historical "≤8s fires /
     ≥15s dead" data was never duration-measured: the "fires" were ms-scale wakes.
   - **EXP-A probe (no-alarm suspend on board-B, quiet line): board stayed DARK ≥5 min** ⇒
     no unconditional AO-GPIO/self-glitch wake without an armed register; the ms-wakes were
     alarm-driven. irq32 +1 during run-3 window was ambient IR in the awake tail (60s awake
     sample: line quiet). EXP-A (does a physical GPIOAO_7 edge wake from suspend?) STILL
     OPEN — needs the user press round; button wake NOT yet proven.
   - board-B consequence: dark now (no alarm = no wake source). On-disk fully armed (patched
     vrtc initramfs-verified, button DTB v2, kos staged /root). board-A/board-D-wifi UP as alternates
     for tomorrow's press rounds (board-A reachable via wlan0 — end0 has NO CARRIER, phy-relink
     failed 5 toggles both runs; cable may be unplugged at the wall panel).
   - OPEN CONTRADICTION to settle on board-C (serial) first boot: if alarms fire in ms
     regardless of value, why did board-C EXP-F (60s) + board-D-wifi (240s) stay DARK? Candidates:
     (a) those boards woke in ms and CRASHED mid-resume (board-C marginal silicon — UART
     log from the EXP-F window would show 'Enabling non-boot CPUs' vs pure silence:
     RE-READ the saved EXP-F capture if any, else rerun), (b) M2 wrong and value matters
     nonlinearly. EXP-G (new): on board-C with serial — plain `rtcwake -m no -s 60` + suspend,
     watch UART for immediate resume logs; then `debug` pre-write V=32768 ⇒ M2 predicts
     ~1.0s freeze (measurable via dmesg stamps), seconds-theory predicts 9h dark — run ONLY
     with user present + power adapter in hand.
   - Patch-series impact: 0001 (refuse elapsed) unaffected & still valid. 0002 (arm-time
     write) semantics OK but the underlying unit bug means NO alarm duration works as
     intended — a 0003 candidate (secs→entries conversion ×32768) must wait for EXP-G rate
     confirmation. Upstream posting kit: cover-letter claim must be re-worded — the
     silent-brick fix claim stands (0001 HW-proven), but "wakes on time" was never true.
   NEXT: board-B+board-C power cycles (user) → EXP-G on board-C (serial) → EXP-A/B press rounds on
   board-A or board-B with user at bench (docs/button-test-guide.md).

## ENTRY 2026-12-12 23:5x→00:0x (board-A/board-D-wifi UP, board-B/board-C dark; no power cycle yet):
   board-A LIVE PROBE — ALARM REG IS A STATIC LATCH WHILE AWAKE + EXP-G SCRIPTED.
   - M2 rate test attempted WITHOUT suspend on board-A (ko b56b4cb2 live, debug attr RW):
     wrote 1048576 to 0xc81000a8, read back 6× over 5 s — value NEVER decremented
     (0x00100000 every read), clean write-back to 0. ⇒ the countdown is consumed ONLY
     by BL30 during suspend; entry rate is NOT observable while awake ⇒ EXP-G (across
     suspend) remains the only rate proof. SIDE WIN: the pre-write SURVIVES awake time
     (latched, not self-clearing) — the prerequisite for EXP-G Stage 2's ko pre-write
     form is now proven on live silicon.
   - Gate check: a V=8 pre-write suspend on board-A was considered and REJECTED — its
     only failure mode (pre-write doesn't latch into BL30) = DARK on the one board
     the I cannot power-cycle today; stays a user-present test inside EXP-G.
   - NEW `scripts/exp-g.sh <ip> [--prewrite V]` (FORCE=1-gated, all vrtc gates reused
     from exp-f-prod: disk-md5 + functional 0002 marker + ko-live for Stage 2):
     Stage 1 = plain 60s alarm rerun on board-C WITH UART as witness (resume logs vs
     silence discriminates "woke-in-ms + resume crash" from "never fired" — settles
     the OPEN CONTRADICTION); Stage 2 = wakealarm cleared + `debug` pre-write V=32768
     + suspend: M2 predicts ~1.0 s freeze (dmesg PM stamps), seconds theory predicts
     DARK — the clean rate proof, and no RTC backstop is possible in Stage 2 (rtcwake's
     0002 arm-time write clobbers V — same register; documented in header).
     Wrapper + both embedded bodies sh/bash -n clean. UART arm recipe in header
     (python3 -u, one-process-per-port rule).
   NEXT: board-C power cycle (user) → arm UART → FORCE=1 exp-g.sh board-C (Stage 1) →
   FORCE=1 exp-g.sh board-C --prewrite 32768 (Stage 2); board-B power cycle → EXP-A/B
   press rounds with user at bench.

## ENTRY 2026-12-13 00:1x→00:2x (board-A/board-D-wifi UP, board-B/board-C dark — no power cycle yet):
   FORENSICS PIPELINE HARDENED (the gap that ate the wdt-check evidence).
   - AUDIT: the OPEN CONTRADICTION (23:2x entry: if alarms fire in ms, why did board-D-wifi-240s
     and board-C-60s stay DARK?) had a second unexamined branch: board-D-wifi is WiFi-ONLY and the
     phy-relink hook covers only end0 — a board that woke-in-ms and resumed could have
     been ALIVE BUT DEAF, not bricked. Settling it needs that boot's logs — and they
     were GONE: board-D-wifi journald was volatile (no /var/log/journal), pstore empty, rsyslog
     kern.log only covers post-21:00 boots. Same check on board-A: kern.log has no rotation
     archive → the 15:06 EXP-D-attempt-1 boot log is lost too. Historical contradiction
     evidence: UNRECOVERABLE — EXP-G on board-C (serial) remains the ONLY discriminator.
   - FIX (live on both UP benches): persistent journald enabled on board-D-wifi + .104
     (/etc/systemd/journald.conf.d/90-persistent.conf: Storage=persistent,
     SystemMaxUse=50M — sized for 1GB-RAM boxes; journalctl --flush verified, boot
     archives now accumulate). rsyslog kern.log independently carries kernel PM lines
     (verified: 2/2 EXP-D suspend entries present on board-A). Next EXP-G/press-round
     run leaves a durable on-disk trail even if the board wakes-in-ms + crashes on resume.
   - first-boot.sh --deploy now enables journald persistence automatically (wired this
     entry) → board-B/board-C get it on their return battery.
   - Cross-check while there: board-A dmesg stamps for the two EXP-D runs (mono 3092/3543 s
     = wall 23:23/23:31 ✓ match exp-d*.log mtimes): entry→exit spans 1.2 s / 1.4 s for
     "8s" alarms — consistent with the 23:2x ms-freeze measurement (the ~1.3 s is
     suspend-prepare + CPU-bring-up, freeze itself ms). M2 timing internally consistent
     on this board.
   NEXT: unchanged — board-C power cycle (user) → arm UART → FORCE=1 exp-g.sh .197
   (Stage 1, now journald-backed) → Stage 2 prewrite 32768; board-B power cycle →
   EXP-A/B press rounds with user at bench.

## ENTRY 2026-12-13 00:3x→00:5x (board-A/board-D-wifi UP, board-B/board-C dark — UART board-C re-probed
   SILENT, no power cycle): EVTEST CAPTURE GATE CLOSED + POSTING KIT HONESTY RE-SCOPE.
   - Verification gate "evtest press capture" DONE via software injection on .104
     (button DTB v2 live, irq32 armed): HandlePowerKey=ignore verified BEFORE inject
     (drop-in predates current boot + board survived the 2 pre-existing irq counts);
     injection = `timeout 2 gpioset -c gpiochip0 7=0` then `... 7=1` — libgpiod
     v2.2.1 on the fleet images: `-c` IS the correct form and gpioset HOLDS the
     line until exit, so `timeout` kills the successful holder (rc 124) and the
     `||` positional fallback prints a bogus "invalid line value" error — the
     edge already landed. Phase-0 note `gpioset -c gpiochip0 7=0` stands as-is.) →
     evtest on event0 captured KEY_POWER value 1 + SYN_REPORT + value 0 (50 ms
     debounce release pair), irq32 count 2→3, board alive after.
   - Upstream posting kit re-scoped per the 23:2x M2 reframe (the retraction was in
     the ROADMAP but not yet reflected in the kit): cover-letter "wakes on time"
     claim REMOVED (falsified by EXP-F DARK), replaced with the serial-proven
     refusal-path claim + vendor-parity wording; status header now offers three
     posting options (A: 0001 alone — fully defensible now; B: 0001+0002 re-worded;
     C: hold for EXP-G). 0002 commit message scoped to the elapsed-window brick
     (its "removes the silent-brick failure mode" was falsified as-written by
     EXP-F: long countdowns still never fire — that is the BL30 entry anomaly,
     out of 0002's scope). Patch-file edit is message-only; diff hunks untouched.
   NEXT: unchanged — board-C power cycle (user) → arm UART → FORCE=1 exp-g.sh .197
   (Stage 1 journald-backed) → Stage 2 prewrite 32768; board-B power cycle →
   EXP-A/B physical press rounds with user at bench; user pick of posting
   option A/B/C (agent does not post to external lists).

## ENTRY 2026-12-13 00:5x→01:3x (user power-cycled board-B+board-C at 00:48 → all 4 UP;
   ended board-C DARK again): EXP-G STAGE 1 RUN (verdict: board-C WAKE-THEN-RESUME-CRASH) +
   **PATCH 0002 CLEAR-WAS-DEAD-CODE — FOUND, FIXED, HW-VERIFIED.**
   - first-boot batteries board-C+board-B: ALL-GREEN both (cold boots picked up the
     initramfs-verified patched vrtc + button DTB v2 — pipeline works end-to-end).
     gxl-wake-test ko (b56b4cb2) deployed LIVE on board-C, UART capture armed (656B log,
     saved artifacts/exp-g-stage1-uart-197.log), FORCE=1 exp-g.sh board-C stage 1 (60s alarm).
   - STAGE 1 VERDICT: board suspended (mono 859.74) and the UART caught BL30
     EXITING suspend: `exit_reason:0x07` (AUTO/time_out — the countdown DID fire)
     + vddee resume voltage ramps, then ZERO kernel output ⇒ board-C woke but died in
     early resume (before console restore). Candidate (a) CONFIRMED as the class of
     board-C's EXP-F DARK: NOT "long countdown never fired" — resume crash on board-C
     marginal silicon. The historical duration-ceiling model (≤8s fires / ≥15s dead)
     loses its main witness: it was likely board-identity (board-C resume-crashes,
     board-A/board-B resume fine), not duration. CAVEAT: capture had no per-line arrival
     timestamps ⇒ cannot prove ms-vs-60s on board-C; the RATE proof is still stage 2.
   - **CRITICAL FINDING (the entry's real prize): patch 0002's clear-on-disable was
     DEAD CODE.** Live probe on board-C: after battery's `rtcwake -s 300` + wakealarm
     clear, the HW alarm reg still read 0x12d (301). Source audit vs the 7.2 worktree
     RTC core (drivers/rtc/interface.c): `echo 0 > wakealarm` → rtc_set_alarm(enabled=0)
     → rtc_timer_remove → queue empty → **rtc_alarm_disable → ops->alarm_irq_enable
     (false)** — the core NEVER calls set_alarm with enabled=0 via the sysfs path.
     Consequences: (1) 0002's else-branch HW clear never ran; (2) vrtc->alarm_time
     stays STALE after a clear → next suspend re-programs the stale countdown (ms-wake
     under M2) or, once elapsed, 0001 REFUSES the suspend outright — which silently
     invalidated the EXP-G stage-2 premise ("clear wakealarm → driver skips suspend
     write") and poisons any no-alarm suspend test on a board that armed an alarm
     since boot (incl. tomorrow's EXP-A on board-A/board-B — their battery probes armed 300s!).
   - FIX: disarm (alarm_time=0 + HW write 0) moved into meson_vrtc_alarm_irq_enable(false);
     set_alarm else-branch back to stock. 0002 regenerated (stacks clean on 0001,
     checkpatch --strict 0/0/0, commit message now names the core-disable path).
     ko REBUILT md5 96027d8d6afddf2a5136eb97649d6263 (supersedes 985e62b9; ledger
     updated in accept-vrtc/exp-f-prod/exp-g/first-boot + artifacts/).
     BUILD BLOCKER HIT+FIXED EN ROUTE: shared board worktree .config was re-poisoned
     (BTF "not set", mtime 01:20 — WiFi-loop olddefconfig-without-CROSS_COMPILE hazard
     recurred); reseeded from board-B /boot/config per standing rule.
   - DEPLOY + HW PROOF: board-B full deploy (INITRAMFS-VERIFIED) + warm cycle → ALL-GREEN,
     functional clear test: arm -s 300 → reg 0x12d, `echo 0 > wakealarm` → **reg 0x0**
     (fix proven on live silicon). board-A + board-D-wifi: fixed ko staged (INITRAMFS-VERIFIED,
     takes effect next boot — no forced cycle); until rebooted their suspends REFUSE
     (stale elapsed alarm_time + 0001) = safe failure mode, not a brick.
   - Stage 2 status: premise RESTORED by the fixed ko (clear now zeroes alarm_time →
     suspend write skipped → pre-write survives). Still user-present class (DARK risk
     if prewrite-no-latch or seconds-theory). board-B = right board for it (healthy
     resume, wired, on-disk armed, ko live).
   NEXT: board-C power cycle (4th) → stage 2 on board-B (V=32768 rate proof; optionally
   V=8 prewrite-latch probe first — safe under both theories); EXP-A/B press rounds
   on board-B with user at bench; board-A/board-D-wifi pick up fixed ko at next natural boot.

## ENTRY 2026-12-13 01:39→02:0x (board-B/board-D-wifi/board-A UP, board-C dark): **EXP-G STAGE 2 RUN
   on board-B (V=8 safe rung + V=32768 rate rung) — PREWRITE-LATCH PROVEN, M2 KILLED,
   NEW MODEL M4 (~8 Hz entry). board-B DARK, self-wake predicted ~02:55.**
   - Pre-flight: disk ko = 96027d8d (fixed; the earlier `find` scare was the
     rtc-meson-vrtc.ko.orig backup), live clear probe re-confirmed on this boot
     (arm→reg 0x12d, clear→reg 0x0), wake-test ko live, debug attr RW.
   - **V=8 prewrite: RESUMED, span 1.046 s, exit_reg nibble 7 (AUTO).** ⇒ ko
     pre-write latches into BL30 (H2 clobber theory DEAD), 1-Hz seconds theory DEAD
     at V=8. But 1.046 s is ALSO consistent with a ~1.0 s real countdown — overhead
     baseline was never pinned, so M2 (32.768 kHz) was not discriminated by this rung.
   - **V=32768 prewrite: DARK at +420 s** (poll 300 s + 120 s extra, "no route to
     host"). M2 predicted ~1.0 s countdown ⇒ ~2 s span ⇒ **M2 DEAD**. New leading
     model **M4: entry ≈ 8 Hz (32.768 kHz/4096)**: V=8 → 1.0 s (matches span!),
     V=32768 → 4096 s ≈ 68 min ⇒ **falsifiable self-wake prediction ~02:54-02:56
     CET — next entries MUST ping board-B before any power cycle; a timed return = M4
     confirmed live.** Alt theory: narrow countdown field (0x8000 overflow ⇒ 0 ⇒
     never fires) — V=1024 rung discriminates (M2: 31 ms vs M4: 128 s, both wake
     ⇒ safe), V=4096 discriminates M4 vs field-width.
   - M4 reconciles ALL historical data: "≤8 s fires" = ~1 s wakes; "≥15 s dead" =
     board identity (board-C board-C resume-crash UART-proven; board-D-wifi 240 s = 30 s wake
     on WiFi-only deaf board). The 23:2x "2-15 ms freeze" figures CONTRADICT M4 —
     re-verify from persistent journals when boards return before trusting them.
   - CONSEQUENCES: 0003 conversion patch candidate (×32768) BLOCKED — factor likely
     ×8; upstream cover letter must not mention durations until rate pinned. EXP-A's
     23:2x no-alarm-DARK conclusion POISONED (old ko stale-alarm ⇒ suspend may have
     been REFUSED, not entered) — EXP-A stays open (needs user press anyway).
   - TOOLING: exp-g.sh verdict awk FIXED (was parsing `$1`="[" — never emitted the
     froze/span line; both stage bodies now parse $2 and print 32.768k/8/1-Hz
     predictions + closest-match verdict). bash -n clean.
   - Full analysis: docs/alarm-wake-flakiness-analysis.md §"2026-12-13 01:4x".
   NEXT: ping board-B at ~02:55 (M4 self-wake check, free rate proof); board-C power cycle
   (4th); on board-B return → V=1024 rung (safe, pins rate) → then EXP-A/B press rounds
   with user at bench; board-A/board-D-wifi pick up fixed ko at next natural boot.

## ENTRY 2026-12-13 02:0x→02:1x (board-A/board-D-wifi UP, board-B/board-C dark; board-B M4 self-wake due
   ~02:55 — next entries ping first): freeze-duration re-verification CLOSED (the
   01:39 entry's open item: "23:2x ms-freeze figures CONTRADICT M4 — re-verify from
   persistent journals"). Raw evidence UNRECOVERABLE: board-A's 22:31 boot journal was
   volatile at the time and is absent from the current persistent archive
   (`journalctl -b -1` has no PM lines from 23:2x), kern.log truncated at the 00:48
   rsyslog restart with no rotation, board-side exp-d*.log = 95-byte rtcwake banners
   only. Adjudicated on surviving spans instead: 1.046 s (V=8, fixed awk) + 1.2/1.4 s
   (board-A EXP-D, read live at 00:1x) all fit M4 (value 7-8 ⇒ 0.9-1.0 s freeze +
   overhead); the ms figures were an overhead-only misparse (same awk-bug class
   proven in exp-g.sh at 01:39) and are FORMALLY DISCOUNTED — no contradiction
   against M4 remains. Full write-up: docs/alarm-wake-flakiness-analysis.md §02:1x.
   Follow-up queued for board-B return: re-read its persistent journal for an
   independent V=8 span read, then the V=1024 rate rung.
   NEXT: 02:55 ping board-B (M4 self-wake = free rate confirmation); board-C power cycle
   (4th); press rounds user-present on board-A/board-B.

## ENTRY 2026-12-13 02:2x (board-A/board-D-wifi UP, board-B/board-C dark; board-C UART re-probed SILENT,
   no power cycle): M4 SELF-WAKE WATCH ARMED + BENCH CENSUS CLEAN.
   - NEW tracked `scripts/m4-watch.sh <ip> [deadline]` — polls board-B every 15 s until
     ~03:3x; on first ping dumps boot-0 kernel journal PM entry/exit stamps (freeze
     span ⇒ rate = 32768/span — the definitive M4 proof), the 0002 markers, the V=8
     independent re-read (02:1x queued item), and live wakealarm. Running in bg.
   - Census board-A/board-D-wifi: both button-DTB live, AllowSuspend=yes, HandlePowerKey=ignore,
     vrtc loaded, wakealarm empty, disk ko = 96027d8d (fixed, staged — live still the
     00:48-boot 985e62b9 ⇒ their suspends REFUSE = safe, unchanged from 02:1x).
   - V=1024 rung invocation pre-verified against exp-g.sh arg form:
     `FORCE=1 scripts/exp-g.sh board-B --prewrite 1024` (positional MODE/V).
   - **WATCHER VERDICT (03:22): board-B NEVER SELF-WOKE — M4 FALSIFIED at V=32768.**
     Polled 02:34→03:22 (watcher + direct pings + ARP INCOMPLETE); >12 min past the
     latest entry+4096 s window, phy-relink proven-working on this board's wired
     end0 ⇒ alarm genuinely never fired. Leading theory **T1: 15-bit countdown
     field** (32768 = 0x8000 = first out-of-field value ⇒ BL30 parses 0 = no alarm;
     register readback proves the WRITE, not the PARSE). Alt T2: small-value window.
     Full analysis + data table: docs/alarm-wake-flakiness-analysis.md §03:2x.
   NEXT: user power-cycles board-B (5th) → V=1024 rung discriminates T1 (fires ~128 s,
   pins 8 Hz at a 2nd point) vs T2 (dark again); board-C power cycle (4th) → Stage-1
   serial rerun; then EXP-A/B press rounds. Unattended-backstop ceiling if T1:
   ~4095 s (68 min) at 8 Hz.

## ENTRY 2026-12-13 03:3x→03:4x (board-A/board-D-wifi UP, board-B/board-C dark — board-C UART re-probed
   echo-dead, no power cycle): board-independent — **PRESS-ROUND BACKSTOP KIT BUG
   FOUND + FIXED + stamped-UART tooling delivered.**
   - AUDIT FINDING: the exp-ab.sh RTC backstop (`wakealarm +8`) is BROKEN by the
     23:5x entry-model discovery — countdown 8 fires ~1 s after entry, waking the
     board BEFORE the user's press window; the whole "press within ~5 s of
     suspend" doctrine in docs/exp-runbook.md §1 was built on the dead seconds
     model. Tomorrow's press rounds would have been invalid-by-design.
   - FIX: exp-ab.sh backstop = ko `debug` PRE-WRITE V = 8*WAIT (wakealarm cleared
     → fixed ko skips its suspend write → pre-write survives; mechanism proven by
     the V=8 rung). Failure directions benign: true rate >= 8 Hz ⇒ fires AT OR
     BEFORE WAIT s (early = invalid test, board-safe; never late). WAIT ceiling
     4095 s (T1 15-bit field). Trust gate UPGRADED from dmesg-marker to a
     register-level probe (arm 300 → reg!=0, clear → reg==0) — one shot
     discriminates stock / old-patched 985e62b9 / fixed 96027d8d live variant
     (no dyndbg needed). Refusal branch + verdict key (nibble 6=button, 7=backstop)
     re-worded. sh/bash -n clean.
   - Runbook §0.2/§1 rewritten to the new model; recommended order now:
     first-boot → deploy+reboot → accept-vrtc → **V=1024 rung (exp-g --prewrite
     1024)** → press rounds WAIT=60. exp-f-prod 60 gate marked SUPERSEDED (a plain
     60 s alarm = ~7.5 s wake under every surviving model — validates nothing).
   - MODEL LEDGER (docs §03:3x): pure-M4 dead but M2+T1 (32.768 kHz + 15-bit
     field) SURVIVES — the 01:4x "M2 dead" verdict assumed an unbounded field.
     Rate pinned at only ONE point (V=8 → ~1.0 s, overhead unsplit). V=1024 rung
     now discriminates THREE ways: ~128 s ⇒ M4+T1 (8 Hz confirmed), ~1 s ⇒ M2+T1
     (fast clock; all durations ms), DARK ⇒ T2. Only the last costs a cycle.
   - NEW `scripts/uart-stamp.py`: per-line host-clock-stamped UART capture (ms
     resolution, unbuffered per-line flush, O_NONBLOCK deadline-safe, smoke-tested
     on ttyUSB0) — closes the board-C stage-1-rerun caveat ("capture had no arrival
     timestamps ⇒ cannot prove ms-vs-60s"). Arm with
     `python3 -u scripts/uart-stamp.py /dev/ttyUSB0 <log> 900` BEFORE the freeze.
   NEXT: manual power cycles → board-B: first-boot battery + V=8-span journal re-read
   (queued 02:1x) → V=1024 rung (user-present) → press rounds with new backstop;
   board-C: stage-1 rerun WITH uart-stamp.py (settles ms-vs-60s wake on board-C);
   board-A/board-D-wifi pick up fixed ko at next natural boot (refuse-mode safe until then).

## ENTRY 2026-12-13 03:5x→04:0x (board-A/board-D-wifi UP old-ko-live suspend-refused, board-B/.197
   dark — UART board-C re-probed echo-dead, no power cycle): board-independent —
   **BL30 FIRMWARE RE COMPLETE: docs/bl30-re-findings.md — the project's biggest
   board-independent deliverable.**
   - PLAINTEXT BLOB FOUND, NO DECRYPTION NEEDED: LibreELEC amlogic-boot-fip ships
     GXL bl30.bin/bl301.bin in plaintext (p212 dir = the fleet's own FIP source,
     md5 199ff345). **GXL BL30 is a Cortex-M3 firmware, NOT ARC** (vector table
     SP=0x10008400, Thumb handlers, "M3" strings) at 0x10000000. Disassembled with
     capstone 6.0.0a11 (pip --pre; the 5.x wheel has no ARC anyway).
   - **VRTC alarm reg 0xc81000a8 is NEVER touched by BL30** (zero literals, zero
     computed +0xa8 accesses in the whole image) ⇒ the countdown is consumed by VRTC
     HARDWARE gated by suspend state. KILLS the H2/BL30-window theory family (incl.
     the suspend_timeout=6s-as-BL30-gate reading). Rate/width = HW properties →
     V=1024 rung stays the discriminator; a future 0003 conversion must use the
     measured HW rate.
   - WAKE ARCHITECTURE DECODED: AP passes a wake DESCRIPTOR at suspend (registration
     fn 0x508c → control block 0x100094a0: +c source-bitmask, +10 count, +14 table
     stride 0x1c {+c mask-bit, +20 AO-IRQ}); IRQ1 dispatcher 0x4c18 arms AO NVIC per
     bits. Method→AO-IRQ map: RTC(3)→10, POWER_KEY(6)→45, AUTO/time_out(7)→46,
     WIFI(5)→42, CEC(8)→47, ETH(10)→23, CHARGING(1)→8, REMOTE(2)→9, BT(4)→11.
     exit_reg nibble: BL30 rewrites AO_SEC_SD_CFG15(0xc810023c)>>28 with the
     classified method post-wake ("cfg15 %x" log) — EXP-D mechanism proven.
   - BUTTON IMPLICATIONS: power-key wake = dedicated AO IRQ45 input, NOT general AO
     GPIO ⇒ EXP-A prior DROPS (GPIOAO_7 unlikely to wake unconditionally). But
     ETH_PHY wake proves the CBUS gpio_intc channel path (dispatcher acks 0xc1109940
     bit10 = gpio_intc block+0xc0) — concrete design lead: arm a gpio_intc channel
     PIN_SEL→GPIOAO_7 via the descriptor route (replaces blind EXP-C AO-block guess).
   - FLEET-KERNEL CROSS-CHECK: Armbian meson_gx_pm.c suspends via PSCI cpu_suspend
     (no vendor 0x82000042 SMC, no descriptor) — explains RTC-only wakes perfectly.
   - QUEUED non-suspend probe: read BL30 wake block 0x100094a0 after a resume via ko
     (NOTE: needs a NEW ioremap window 0x10000000 AO-IRAM — ko's ao_peek currently
     maps the 0xc8100000 reg window only; verify AO IRAM is AP-readable at all from
     Linux before trusting zeros).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press rounds (backstop kit
   already redesigned 03:3x); board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 04:2x→04:4x (board-A/board-D-wifi UP old-ko-live suspend-refused, board-B/.197
   dark — board-C not re-probed, no power cycle expected 04:2x): board-independent —
   **QUEUED BL30 WAKE-BLOCK PROBE RUN + CLOSED NEGATIVE (HW-proven, zero risk).**
   - Pre-flight host check first: live DT (read-only ssh) shows the reservation is
     `secmon@10000000` reg=<0x10000000 0x200000> — a 2 MiB DRAM carve-out (also in
     worktree meson-gx.dtsi:41), and /proc/iomem agrees (`10000000-101fffff reserved`).
     /dev/mem route tested first: EPERM (STRICT_DEVMEM blocks even reserved RAM).
   - ko extended: generic `peek <phys> <words>` sysfs attr in gxl-wake-test.c
     (ioremap→readl→dmesg→iounmap; sscanf two-arg parse — kstrtoul rejects trailing
     text, first build ate EINVAL on board-A, fixed+rebuilt). REBUILT md5
     **186f19986fb6e84612e3dc619c685e13** (supersedes b56b4cb2; first-boot.sh ledger
     + artifacts/ updated). Deployed + live on board-A (inert, rmmod-OK, exit/debug attrs
     re-verified: exit_reg 0x03b00000, debug 0x0).
   - VERDICT: read of 0x10000000 x64 + 0x100094a0 x32 succeeds (safe — DRAM), content
     high-entropy and STATIC across 2 s — NOT the bl30.bin vector table (would start
     0x10008400 0x100001b9 if AO IRAM were mirrored). ⇒ AP-side 0x10000000 = BL31
     secure DRAM, NOT the M3's IRAM. The wake control block / mailbox / wait-flag
     are AP-UNREACHABLE; no live readout of "what the AP armed" exists.
   - Design consequence: SMC command stream (0x82000042) is the ONLY AP→BL30
     wake-arming interface → EXP-B priority RAISED (sole button-arm path); exit_reg
     stays the only wake forensics channel. Full write-up: docs/bl30-re-findings.md §6.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press rounds (EXP-B first if
   V-rung passes); board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 04:5x→05:1x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — no power cycle): board-independent — **BL30 WAKE-ARMING MECHANISM FULLY
   DECODED (docs/bl30-re-findings.md §7) → new PRIMARY button-wake hypothesis H-IR.**
   - Tooling: NEW tracked `scripts/bl30-dis.py` (strings/xref/func/nvic/imm/sweep).
     Found+fixed the sweep bug that had silently truncated earlier passes: capstone's
     disasm generator STOPS at the first bad encoding → robust chunked sweep now
     covers the whole image (earlier §2/§4 conclusions survive; §6 xref-empty result
     was this bug).
   - CORRECTION: "process command 00000006" = SUSPEND CMD CODE written by BL30 itself
     (0x1000d400 block), NOT the wake reason. Mailbox handler @0x272c fully decoded
     (cmd word @0xda83c42c, arg blocks 0xd9013a00/0xd9013800; cmd 8 = system cmd:
     0→queue suspend, 1→reboot).
   - Descriptor block = 0x1000d600 {wait-flag, BITMASK, count, entries[0x1c]};
     registration fn 0x508c arms per bitmask/entry: **AO NVIC IRQ 8..11 = CBUS
     gpio_intc channels 0..3** (arm fn 0x4fb4 writes EDGE_POL bit ch | ch+8 at
     0xc1109880 — same regs mainline irq-meson-gpio owns). BL30 NEVER writes
     PIN_SEL (vendor kernel muxes at boot) and NEVER touches the inferred AO
     mirror 0xc8109880 ⇒ **EXP-C formally DEAD**.
   - **H-IR: REMOTE(2) ↔ IRQ9 ↔ channel 1, and GPIOAO_7 IS the vendor IR line.**
     SMC reason=2 may arm exactly our button's input — raised as EXP-B primary
     variant (arm6/POWER_KEY = dedicated pad, likely unwired to GPIOAO_7).
     Last unverified link = BL31 SMC→descriptor mapping (bl31.img encrypted,
     magic 0x12348765) — press round settles it empirically.
   - KIT: ko `ir_arm` attr added (muxes ch1←input7 + EDGE_POL edge/falling +
     BIT(31) unlock — closes the PIN_SEL gap mainline left on ch0); rebuilt md5
     **ffc8fc9d** (supersedes 186f1998; first-boot.sh ledger + artifacts/ updated),
     deployed + attr-verified LIVE on board-A. `exp-ab.sh` gained `arm2` mode
     (ir_arm + SMC reason=2; verdict nibble key now 2=REMOTE-wake, 6=POWER_KEY,
     7=backstop). sh/bash -n clean.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press rounds, now running
   the arm2|arm6|arm0 battery (one suspend each, backstop pre-write V=8*WAIT);
   board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 05:1x→05:2x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep + board-C UART silent, no power cycle): board-independent —
   **PRESS SESSION MADE TURNKEY + RUNBOOK REFRESHED TO H-IR MODEL.**
   - NEW `scripts/press-battery.sh <ip> [wait_s] ["arm2 arm6 arm0"]` — host-side
     orchestrator for the user-present press session: preflight (ping, kernel vermagic,
     ko md5 ffc8fc9d auto-redeploy via deploy-test-ko.sh), then per round: detached
     exp-ab.sh launch (setsid pattern survives the freeze), FREEZE DETECTION VIA LOG
     POLLING not ping (stale ARP keeps ping green minutes after freeze — the class of
     misread that flipped the board-C suspend verdict), FROZEN prompt for the press,
     return poll (wait_s+240 margin), per-round verdict = new exp-ab.log lines +
     exit-nibble parse (2=REMOTE-wake / 6=POWER_KEY-wake / 7=backstop-invalid / 0=none),
     hard aborts: pre-freeze FATAL (trust gate), SUSPEND REFUSED, no-return (power
     cycle owed). bash -n clean.
   - LIVE VALIDATION on board-D-wifi (zero-risk: old-patched 985e62b9 live ⇒ trust gate fires
     pre-freeze): battery launched the round, gate correctly read arm=301/clear=301
     (old-ko dead-clear signature), battery aborted RC=2 with the FATAL text surfaced.
     Abort chain + log-polling + verdict plumbing proven end-to-end minus the freeze.
   - board-D-wifi kit staged: ir_arm ko ffc8fc9d deployed + load-verified (exit/debug attrs OK)
     — both UP benches now carry the current ko (board-A had it since 05:1x).
   - `docs/exp-runbook.md` refreshed to the post-BL30-RE model: §3 EXP-B now PRIMARY
     arm2 (ir_arm + SMC reason=2 REMOTE→IRQ9→ch1), arm6 demoted to fallback; §2 EXP-A
     marked cheap-control-last (prior dropped); §4 EXP-C formally DEAD; TURNKEY line
     pointing at press-battery.sh.
   NEXT: unchanged — board-B power cycle → V=1024 rung → `press-battery.sh board-B 60`
   with user at bench; board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 05:4x→06:0x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start, no power cycle): board-independent —
   **BL30 ARM FN FULLY DECODED: §7 "BL30 never writes PIN_SEL" FALSIFIED +
   LIVE gpio_intc REG FACTS + PRESS ROUND INSTRUMENTED.**
   - `bl30-dis.py func 0x10004fb4` full decode (docs/bl30-re-findings.md §8):
     arm(irq,pin,mode) writes EDGE_POL per mode map (mode2 = BIT(ch)|BIT(ch+8)
     = edge+BOTH-EDGE per vendor aml 4.9 register map — ko comment mislabeled
     it "falling"), AND ORs (pin+10)<<8ch into PIN_SEL0 (0xc1109884, reached via
     computed `subs r2,#8` — invisible to the earlier literal xref) AND ORs
     7<<4ch into +0xc (unused-by-any-driver; likely HW debounce filter).
     The +10 offset vs mainline-proven 7=GPIOAO_7 encoding = potential
     suspend-time CLOBBER of the ch1 mux — statically unresolvable (bl31
     encrypted) → settled empirically: exp-ab.sh now peeks 0xc1109880 x4
     PRE-SUSPEND + POST-RESUME, diff = BL30's actual writes.
   - LIVE REG READOUT (board-A, new ko `peek`): mainline button sits on CHANNEL 1
     (PIN_SEL0=0x73a ch1←7, EDGE_POL=0x20002 = edge+falling meson8 encoding
     BIT(1)|BIT(17)) — SAME channel BL30 arms for REMOTE(2)→IRQ9. Lucky
     convergence: on board-A the H-IR path needs NO ir_arm at all; allocation is
     probe-order dependent so ir_arm stays as the cross-board equalizer.
     ch0 PIN_SEL=58 is a boot leftover (no holder — only irq32 on gpio_intc).
   - RUNTIME WRITABILITY PROBED (safe: unused ch2 + restore): PIN_SEL + EDGE_POL
     writable from ko ioremap; EDGE_POL bit9 (both-edge) + bit31 writes MASKED
     by HW (bit9 ignored while polarity-low bit17 set; bit31 = a1-era unlock,
     no-op on GX) ⇒ ir_arm's both-edge never lands, effective arm stays
     edge+FALLING = press-only wake — same mask applies to BL30's mode-2 write,
     so both paths converge on falling-edge wake. All regs restored, button
     irq intact.
   - KIT: ko gained generic `poke <phys> <val>` attr → md5 **2aaadbb9**
     (supersedes ffc8fc9d; first-boot.sh + press-battery.sh ledgers +
     artifacts/ updated; deployed LIVE on board-A AND board-D-wifi). exp-ab.sh sh/bash -n
     clean. ir_arm source comment corrected to §8 facts.
   NEXT: unchanged — board-B power cycle → V=1024 rung → `press-battery.sh board-B 60`
   with user at bench (now with BL30 write-capture); board-C power cycle → stage-1
   rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 06:0x→06:1x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
dark — ping sweep + board-C UART echo-dead, no power cycle): board-independent —
**BL30 STATIC RE EXHAUSTED: §9 delivered (docs/bl30-re-findings.md).**
- NEW tracked tool `scripts/bl30-callers.py` (bl-call-site finder, Thumb LSB
  masked — the class of miss that hid the arm-fn callers from `xref`).
- Registration fn 0x508c + entry loop fully decoded: descriptor {+4 bitmask,
  +8 count, entries stride 0x1c: +0 source-bit, +4 pin, +8 selector, +0x14
  AO-IRQ, +0x18 mode}; fixed bitmask branches cover wifi/power-key/eth/CBUS-ack
  but **NOT REMOTE** → H-IR arming is 100% BL31-descriptor data (encrypted) —
  the last static hope for pre-settling the pin argument is DEAD; press round is
  the sole arbiter. Arm fn 0x4fb4 tail-calls NVIC_EnableIRQ (AO M3 NVIC ISER
  @0x38003840) on the valid-ch path only.
- §7 CORRECTION: vendor stock DTBs (all 6) have ZERO gpio_intc interrupt users —
  "vendor kernel muxes PIN_SEL at boot" was wrong; PIN_SEL is BL30-write-only on
  stock Android.
- +10 mystery refined to a 3-branch trichotomy (AO-secure-route / clobber /
  pre-offset-idempotent) with a verdict key mapped onto the exp-ab.sh peek diff —
  press-round forensics now fully pre-planned, no new instrumentation needed.
- Empirical anchor re-proven: board-A gpiochip0 = aobus-banks ⇒ Phase-0 injection
  WAS GPIOAO_7; field 7 = GPIOAO_7 stands (mainline writes raw hwirq, driver L246).
NEXT: unchanged — board-B power cycle → V=1024 rung → `press-battery.sh board-B 60`
(arm2|arm6|arm0, peek diff now carries §9 verdict key); board-C power cycle →
stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 06:1x→06:3x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep, no power cycle): board-independent — **BL31 DECRYPTED — the
   "encrypted BL31" wall from §7/§9 IS DOWN (docs/bl31-re-findings.md).**
   - FLEET EL3 CONFIRMED = VENDOR BL31: extracted the fleet's own factory FIP
     (backup_boot0.bin via gxlimg -e): entries bl2.sign/bl30/bl301/**bl31.enc
     (103936B)**/bl33 — the board repack swaps ONLY bl33. SMC 0x82000042 reaches
     the vendor handler, NOT a u-boot invalid-scall ⇒ the ko's immediate-issue
     `arm` attr carries NO hang risk (press-round safety question closed).
   - "Encryption" = AES-256-CBC with key+IV stored PLAINTEXT in the amlcblk
     header (+64/+96) — `gxlimg -d -t bl3x` decrypts directly. Image: ATF
     v1.0(debug):98abdeb4b built 2020-10-30, plat/gxl + services/amlogic/sip_svc.c,
     VA base 0x10100000. Blob kept OUT of git (~/re-blobs/gxl-bl31/, md5
     e571561c); NEW tracked tool scripts/bl31-dis.py (AArch64 capstone, robust
     chunked sweep — same early-stop pitfall class as bl30-dis.py).
   - SMC dispatch fully mapped: binary tree, 40 IDs 0x82000010..0xff → ops-struct
     fn ptrs (ops base = runtime global 0x101be698, filled by BL2 — no writer in
     the image). **0x82000042 → ops+0x98; IF the static table @0x10113b50 is the
     ops struct (UNVERIFIED — BL2 fills the pointer), its handler 0x101090cc =
     serialize client registry into shared block 0x10040000 — a QUERY, not a
     wake-arm.** Settling this = unsign bl2.sign and find the ops table.
   - **VENDOR BUG FOUND: gx_pm.c suspend_reason_store switches on kstrtouint rc
     (case 1) but kstrtouint returns 0 on success → the SMC call is DEAD CODE,
     writes return -EINVAL.** The "wake arming = SMC 0x82000042(reason)" premise
     (Phase-1 RE, gxl-ao-wake driver, exp-ab arm2/arm6) is FALSIFIED at its root.
     EXP-B press rounds stay valid as EXP-A-class tests (unaided edge?) but the
     arm semantics must be re-derived from BL31: candidates = registry SMCs
     0x30-0x46 + PSCI SYSTEM_SUSPEND auto-arm path (gxbb_do_plat_actions).
   - Queued next board-independent steps (docs §5): decode BL31 suspend path,
     unsign bl2.sign (gxlimg -u) to find the ops table, p212 bl31 cross-check
     (its -d gave 0 bytes — different container variant).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery (now knowing
   the SMC arm is a no-op: run arm0/EXP-A semantics first); board-C power cycle →
   stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 06:4x→07:0x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start, no power cycle): board-independent — **BL31
   SUSPEND PATH + SIP OPS TABLE FULLY DECODED: the wake-arm hunt CLOSES NEGATIVE
   (docs/bl31-re-findings.md §6). No AP-callable SMC arms any wake source.**
   - Upstream anchor located: Amlogic GX ATF support IS public (ATF v2.1
     plat/meson/gxbb, v2.2 plat/amlogic/gxl — fetched both tarballs) but the
     upstream port has NO suspend; vendor fork (v1.0 base) carries it. v1.0
     `plat_pm_ops` struct layout taken from include/bl31/services/psci.h@v1.0.
   - plat_pm_ops table @0x10113b30 (writer plat_setup_psci_ops@0x10100ab8):
     suspend=0x10100a80 writes ONLY a per-CPU flag 0xd9013f08+16·core — no
     descriptor. gxbb_do_plat_actions=0x10100878 is a pure validator (-35 path).
   - **sip ops table FOUND @0x10113d08** (sip_svc_plat_init@0x10100bd8 stores it
     into [0x101be698] — §2's "no writer in image" was a scan miss: pointer-run
     detector started past the table head). NEW tracked tool
     `scripts/bl31-smcmap.py` extracts the full SMC-id→ops-offset→handler map
     (38 IDs). Family verdicts: 0x10-0x1c secure storage, 0x21-0x26 shared-block
     accessors, 0x30-0x35 bounded FIFO queue API (NOT wake registration),
     0x67 = the client-registry query §2 misattributed to 0x42.
   - **SMC 0x82000042 TRUE handler = 0x10100b20: STATUS_REG3 (AO 0xc810001c /
     secure alias 0xda10001c) bit-8 sticky set/clear** (arg==1 → |=0x100,
     else &=~0xf00). The reason-enum arm story is dead twice over (dead vendor
     call site + boolean handler semantics). BL30 consumes only STATUS_REG3
     bits 0-3 (resume stamp 0xd + copy to SCP_STAT[15:12] @0x10001c4c from the
     resume path); bit 8 has no BL30 consumer (literal + computed-base scans
     negative).
   - BL2 unsign (`gxlimg -t bl2 -u`): plaintext ARC ("gxl g767b31d" 2021-03-19),
     writes NO wake descriptor (literal scan negative).
   - BL30 suspend-entry handler @0x10005288 decoded: descriptor block 0x1000d600
     is MEMSET + REBUILT at every suspend entry (wait-flag -1 → spin on AP flag →
     registration 0x1000508c). Entry source between memset and registration =
     next RE target (prime suspect: SCPI mailbox arg blocks 0xd9013a00/0xd9013800
     that BL31's scpi_set_css_power_state writes).
   - CONSEQUENCES for the experiment queue: press rounds = pure EXP-A semantics
     (arm2/arm6 SMC component is inert; ir_arm PIN_SEL mux remains a real write);
     gxl-ao-wake's SMC-arm half is INVALID (exit_reg read + key-synthesis half
     stands); EXP-B as "does arming help" is CLOSED — the only remaining
     firmware-side hope is that BL30's static/mailbox descriptor already arms
     the GPIOAO_7 path (press round proves it empirically).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery (arm0 first
   now that arm2/arm6 are known-inert); BL30 mailbox-entry trace queued for the
   next board-independent entry.

## ENTRY 2026-12-13 07:1x→07:3x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start + recheck at end, no power cycle): board-independent —
   **BL30 MAILBOX-ENTRY TRACE COMPLETE (docs/bl30-re-findings.md §10): the wake
   descriptor is NEVER written — hard negative, three converging scans.**
   - NEW tracked tool `scripts/bl30-lit-scan.py`: exhaustive pc-relative literal-VALUE
     scan (catches the `ldr.w` forms bl30-dis.py xref missed — the class of miss that
     made §6.5 misreport the spin target). Proof: only the suspend fn references
     0x1000d600/d604 in the whole BL30 image; spin target at 0x52ce IS the wait flag.
   - BL31 mailbox wrapper cluster 0x10100e40-0x10101390 decoded: 0xc1=BL30-RAM WRITE
     (@0x10100ff4, ZERO callers + zero pointer refs via pointer-scan), 0xc2=READ
     (8 callers, all state polls), 0xc3=wake-source transfer (@0x10101190, ZERO
     callers — vendor push path dead in fleet BL31). SYSTEM_SUSPEND handler
     @0x1010074c: STATUS_REG1(0xda10001c) RMW → cmd8/byte0 → per-CPU SCPI flag
     0xd9013f00+16·core (@0x1010066c) → WFI. Nothing else.
   - NVIC census: init enables {32,33,34,49,52} + suspend-tail IRQ2 + resume re-arms
     {42,45,23}; IRQ9 (REMOTE/ch1) ONLY via descriptor-gated arm fn 0x4fb4 → never runs.
   - CONSEQUENCE: descriptor all-zero at every registration ⇒ BL30 arms nothing per
     suspend; RTC/AUTO-only wake is now fully explained (VRTC expiry is hardware).
     §9 trichotomy collapses to branch (d): no REMOTE entry exists. Press-round
     prediction recorded: arm0 DARK unless a hard-wired gpio_intc→AO wake line exists
     (0xc1109940 bit10 ack = surviving crack, hardware question only the press round
     can settle). If DARK: remaining path = BL30 binary patch (plaintext blob, fleet
     already has gxlimg repack pipeline; inject NVIC9+arm at suspend entry) — NEW
     SCOPE flagged for my decision, NOT started.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (prediction on record: DARK w/o hard-wired line); board-C power cycle → stage-1
   rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 07:4x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start + recheck at end, no power cycle): board-
   independent — **PRESS-ROUND FORENSICS GAP FOUND + CLOSED + LIVE REG BASELINES
   (docs/bl30-re-findings.md §11).**
   - AUDIT: exp-ab.sh's BL30 write-capture peeked only `0xc1109880 x4` — it NEVER
     read 0xc1109940, the register whose bit10 the BL30 registration-fn fixed
     branch acks (§7) — i.e. the ONLY surviving crack in the recorded arm0
     prediction ("DARK unless hard-wired gpio_intc→AO wake line"). A press round
     run as-is could not have answered its own key question. FIX: both PRE and
     POST blocks now peek `0xc1109880 x32` + `0xc1109900 x24` with multi-line
     dmesg parse (grep -A4/-A3 | tail) — parse LIVE-TESTED against board-A's dmesg,
     bash/sh -n clean. press-battery.sh verified to not parse these lines (safe).
   - LIVE READOUTS (board-A, awake, ko 2aaadbb9): button config re-confirmed
     (EDGE_POL 0x00020002 ch1 edge+falling, PIN_SEL0 0x0000073a ch1←7);
     **0xc1109940 = 0x000f310c, bit10=0, static** = press-round baseline;
     words 0xc11098d8/0xc1109948 DRIFT with constant low-16 halves (30000/1000)
     ⇒ free-running timer counters. Cross-check vs meson-gx.dtsi:314: mainline
     gpio_intc reg = <0x9880 0x10> — block ends 0x88f, so 0xc1109940 is NOT an
     intc status register; §7 wording corrected to CBUS wake-HANDSHAKE register
     in the adjacent timer block (docs §11). Bonus: the drifting counters now sit
     inside the PRE/POST windows = free CBUS domain-power probe across the freeze.
   - INJECTION RELIABILITY: one probe appeared to show a dead gpioset injection
     (irq count unchanged) — re-test with proper settle: +1 per press confirmed
     (4→5, stable late-check); the miss was read-latency, plus known ambient-IR
     caveat (line is the old IR input). Runbook quietness-sample rule stands.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (forensics now complete: PIN_SEL clobber + ack-bit + domain-power all readable
   from the single PRE/POST diff); board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 08:0x→08:2x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep + board-C UART echo-dead re-probe, no power cycle): board-
   independent — **FLEET BL30 BLOB IDENTITY CORRECTED + RE-ANCHORED + PATCH TOOLING
   BUILT AND PIPELINE-PROVEN (docs/bl30-re-findings.md §12).**
   - DISCOVERY: fleet bl30.enc is AMLC-ENCRYPTED (not plaintext as §5 assumed — that
     assumption came from the p212 blob). gxlimg -t bl3x -d decrypts it: 29696 B,
     `gxl_v1.1.3103-923400455-dirty` vs p212 `gxl_v1.1.3221-2cfba69` — DIFFERENT
     GENERATION, different addresses. Every §5-§10 address was p212-only.
   - RE-ANCHOR on the fleet blob: suspend fn 0x10003d9c, registration 0x3cf4 (bit-0x80
     → 0xc1109940 ack branch present, §7 confirmed), arm fn 0x3c10 (PIN_SEL0 8b/ch
     pin+10, FILTER 7<<4ch, EDGE_POL mode2 = exactly live mainline 0x20002),
     NVIC_EnableIRQ 0x100006c0, exit_reg rewrite @0x3e60 ✓, §10 lit-scan re-ran:
     descriptor still touched ONLY by the suspend fn. All structural verdicts HOLD.
   - NEW POSITIVE (fleet blob): vector table IRQ8..11 have real handlers; IRQ9 stub →
     wake-slot store (9, method=2 REMOTE) at 0x1000d380+8; IRQ10 → (0xa, 3=RTC)
     confirms §7 map on the actual fleet firmware; IRQ prologue 0x1000084c captures
     context when the suspend-in-progress flag is set — handlers are designed to
     break the suspend loop. Missing link remains ONLY NVIC9-enable ⇒ patch surface
     is tiny.
   - TOOLING: `scripts/bl30-patch.py` — redirects suspend-fn registration call through
     a code cave (zero pad @0x5d60): nvic9 mode (14 B: reg + NVIC_EnableIRQ(9)),
     full mode (60 B: + direct EDGE_POL/PIN_SEL/FILTER re-arm writes for the
     CBUS-power-loss case). Sanity gates refuse wrong-generation blobs. Thumb
     encoders empirically verified against capstone (found+fixed 3 encoding bugs:
     BL.W J2=bit11 not bit12; LDR/STR T1 field order; LDR-lit Align4(pc+4)); encoder
     self-test reproduces original callsite bytes bit-exact. --verify mode added.
   - PIPELINE PROVEN (host only, zero board risk): patched bin → gxlimg -t bl3x -c →
     bl30-patched.enc (30208 B = original size) → gxlimg -t fip (bl2/bl301/bl31/bl33
     from factory extract) → fip-button.bin (237568 B = original) → re-extract:
     ALL untouched entries byte-IDENTICAL, bl30 decrypts back to patched blob (md5 ✓)
     → boot0-button.bin = factory boot0 + FIP at block 1, @AML at 0x210 verified.
   - ARTIFACTS: ~/re-blobs/gxl-bl30/ (bl30-fleet.bin 723c903b, nvic9 8257c859,
     full a2a267c1, bl30-patched.enc 87836b6d, fip-button.bin 1b949c5b,
     boot0-button.bin d5bf57a6, MD5SUMS) — vendor blobs kept OUT of git per bl31 policy.
   - NOT DONE (deliberate): no board write, no boot test — BL30 patch is NEW SCOPE
     awaiting my decision; press round arm0 remains the first gate (if the hard-wired
     line is real the patch is unnecessary). Residual risk documented in §12: writer of
     the wake-handshake [0x1000d600]=1 still unidentified (BL31/SCPI side).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first;
   board-C power cycle → stage-1 rerun w/ uart-stamp.py; my decision on BL30-patch
   scope if press round comes back DARK (tooling now ready either way).

## ENTRY 2026-12-13 08:3x→09:0x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start, no power cycle): board-independent —
   **§13 DELIVERED: fleet suspend-fn fully decoded + §12 residual-risk-1 CLOSED
   (handshake writer = AO wake sequencer, elimination-proof) + §12 PATCH-SURFACE
   CORRECTION.**
  - Decoded the FLEET suspend fn 0x10003d9c end-to-end (all callees): two-spin
    handshake protocol — spin1 waits d600==0 (AP handoff ack), deep block
    (A53 reset hold 0xc883c174, clk mask 0xc1104484, **AO wake-enable
    0xc81000f8 |= 0x1f**, DDR self-refresh w/ WFE @0x355a, cluster down
    0xc883c040 bit30), spin2 waits d600==1 (wake ack), then resume re-arm
    0x383c + cluster-up + A53 release + exit_reg stamp = (*d604 & 0xf)<<28
    (EXP-D mechanism now complete) + 5 s AP-ack wait ("a53 restart fail").
    Wake-slot store map fully enumerated (d380[4*method]=irq: 9→REMOTE,
    0xa→RTC, 46→AUTO, 47→CEC, 42→WIFI, 8/0xb/1→CHARGING-class); IRQ2 = SCPI
    doorbell enabled at suspend tail; prologue/epilogue context-capture unwind
    path decoded (0x1000084c/0x10000b48/0x10000a18).
  - HANDSHAKE WRITER hunt CLOSED by elimination: BL30 range scan w/ computed-adds
    context (only 5 literal sites in d000-d800, all suspend-fn/store-fn); BL31
    ZERO refs — via NEW tool scripts/bl31-const-scan.py after discovering the
    adrp-only scan class was BLIND on BL31 (it builds addresses with mov/movk
    pairs — proven on the known 0xd9013f00 per-CPU SCPI flag writes; new scanner
    sanity-passes 3/3); AP-unobservable (live re-peek board-A: d380/d400/d600 =
    BL31-DRAM garbage ⇒ M3-private RAM; mailbox 0xc1 write primitive needs a
    live AP, impossible during spin2); stamp-timing proof (µs after cluster-on).
  - CONSEQUENCE (corrects §12): the NVIC9-enable patch modes are INSUFFICIENT
    without a hard-wired line — slots have no consumer (RTC-via-slot would stamp
    3; observed 7=AUTO 3/3 ⇒ AO-native classification). IF-DARK patch target =
    arm the gpio wake bit in 0xc81000f8 (bit identities unknown → bench sweep
    with known-good boot0 fallback). Patched blobs statically verified (exact
    3-B redirect + cave disasm both modes) — tooling proof, not final form.
  - TOOL FIX: bl30-callers.py was p212-hardcoded (silent wrong-blob class, §12
    lesson) — now takes <blob|p212> as argv[1].
  NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
  (0xc1109940 PRE/POST diff = hard-wired-line arbiter); board-C power cycle →
  stage-1 rerun w/ uart-stamp.py; my decision on BL30-patch scope (now with
  the 0xc81000f8 correction) if press round DARK.

## ENTRY 2026-12-13 09:1x→09:3x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep + board-C UART echo-dead, no power cycle): board-independent —
   **§14 DELIVERED: the §13 IF-DARK patch target was a MISLABELED REGISTER — killed
   with datasheet evidence and replaced with a statically-verified seqemu patch mode.**
   - S905X (GXBB) datasheet §III.17.5 fetched (public Stanford mirror; S805/Meson8
     datasheet corroborates the offset): 0xc81000f8 = AO_RTI_PWR_SYS_CPU_MEM_PD1 =
     cpu0_mem_pd[3:0] + cssys_mem_pd[4]; 0xc81000f4 = MEM_PD0 (l2_mem_pd[17:0] etc).
     Fleet-blob lit-scan: the {e0,e4,f4,f8} quad appears in exactly two regions —
     deep block 0x3938 (SET: RAM power-down) and resume block 0x38c8 (CLEAR: power-up);
     immediates match datasheet field widths bit-exact (|=0x1f = 4+1 bits; mvn pair
     = 18 bits). BL30's |=0x1f is the A53 cluster RAM power-down, NOT wake-enable ⇒
     the "arm gpio bit in 0xc81000f8" sweep is MOOT. Two more doc corrections folded:
     §1 "AO clock GEN block" (mainline aoclkc = sysctrl_AO@0xc8100000, offsets
     0x0c..0x98 — PWR_SYS block unclaimed by any mainline driver) and §13 "f4
     bits[18:23] clear" (actually bits[17:0] SET).
   - spin2 @0x3e24 decoded: pure busy loop (ldr/cmp/bne, no WFI) — M3 services IRQs
     during suspend; but the IRQ epilogue unwind gate (working+4==0) is cleared only
     AFTER spin2 (0x3e4a) ⇒ IRQ9 during spin2 cannot break the spin — §13's
     NVIC9-insufficiency CONFIRMED statically. Full vector table mapped (IRQ n @
     0x40+4n absolute ptrs; earlier garbage reading was my BASE-relative parse bug):
     IRQ8..11 stubs at 0x37d4/0x37f0/0x380c/0x3828, all prologue→store→epilogue.
   - NEW IF-DARK design (the post-spin2 resume path does the FULL restore itself ⇒
     the patch can emulate the sequencer): `bl30-patch.py --mode seqemu` = full entry
     cave + vector[9] redirect to a 32-B cave writing d604=2/d600=1 under a d600==0
     guard (closes the early-press race). Encoders capstone-self-tested (self-test
     caught BNE base bug 0xD900→0xD100 before any blob was trusted). Blob built
     (md5 5487f75d), gxlimg encrypt→FIP→re-extract→decrypt round-trip byte-EXACT,
     untouched entries byte-identical vs factory, boot0-button-seqemu.bin ready
     (dbc2aba7, @AML verified) — ~/re-blobs/gxl-bl30, MD5SUMS refreshed. NO board
     write: BL30 patch remains NEW SCOPE awaiting user; press round arm0 first gate.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (0xc1109940 PRE/POST diff = hard-wired-line arbiter); board-C power cycle →
   stage-1 rerun w/ uart-stamp.py; my decision on BL30-patch scope — IF DARK,
   seqemu (docs §14c) is now the ready candidate, NOT the dead 0xf8 sweep.

## ENTRY 2026-12-13 09:4x→10:0x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused, board-B/.197
   dark — ping sweep at entry start, no power cycle): board-independent —
   **§15 DELIVERED: press-round arbiter register KILLED (it is TIMER_MUX) + NVIC map
   correction exposed and fixed a real bug in every patch blob built so far.**
   - AUDIT motivation: §11 had found the neighbors of 0xc1109940 are free-running
     counters with reload consts — suspicious for a "wake handshake". Cross-checked
     meson8 dtsi (`timer_abcde@9940 reg=<0x9940 0x18>`) + mainline timer-meson6.c
     register layout, then decoded ALL FOUR fleet-blob xrefs to 0xc1109940: every
     one is timer programming (TIMERB 1MS periodic + reload 1000 @0x9948 = BL30's
     1 s suspend entry; TIMERE 1US; the registration-fn "ack" branch = TIMERE clk
     field clear + NVIC_EnableIRQ(1)). The live baseline 0x000f310c decodes
     bit-exact as TIMER_MUX. §7/§11 handshake reading DEAD — docs §15.
   - CONSEQUENCE: arm0 press-round prediction loses its escape hatch (the
     "hard-wired line crack" was a phantom); press + exit nibble is now the sole
     arbiter. exp-ab.sh verdict text re-labeled (peek windows kept: TIMERB counter
     0x9948 + watchdog counter 0x98d8 continuity = solid CBUS domain-power probe).
   - NVIC FUNCTION MAP (from arm fn 0x3c10 tail: bl 0x6c0 then b.w 0x648 with the
     same r0 = ClearPending-then-Enable pattern): 0x10000648=Enable(ISER @0x38003840),
     0x10000684=Disable(ICER), 0x100006c0=ClearPending(ICPR @0x380038a0). §12's
     "NVIC_EnableIRQ 0x100006c0" was WRONG ⇒ bl30-patch.py's cave enabled nothing.
     FIX: NVIC_EN=0x648 + NVIC_CLR=0x6c0, cave = REG_FN + CLR(9) + EN(9) (matches
     arm-fn pattern, prevents stale-pending spurious fire); dual prologue sanity
     gates; ALSO fixed --verify (was reading the input file — could never pass).
   - BLOBS REBUILT + RE-VERIFIED end-to-end: all 3 modes --verify PASS, cave disasm
     checked (nvic9 20 B, full 64 B, seqemu 96 B + handler cave 32 B + vector
     redirect), gxlimg encrypt→FIP→boot0 pipeline re-run: bl2/bl301/bl31/bl33
     byte-IDENTICAL vs factory, bl30 decrypt round-trip md5 match, @AML@0x210 OK,
     boot0 differs from factory ONLY inside FIP. New MD5SUMS in ~/re-blobs/gxl-bl30
     (seqemu blob b68a6ee3, boot0-button-seqemu 6ddf56c3). NO board write — still
     NEW SCOPE awaiting user.
   - NEW RE LEAD (logged, not chased): descriptor bit-0x80 gates the TIMERB-entry
     IRQ1 enable (IRQ1 handler stores wake slot 0 = method UNDEFINED) — smells like
     the vendor "time_out"/AUTO(7) plumbing; unexplored, moot while the descriptor
     stays all-zero.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (arbiter = press + exit nibble ONLY now); board-C power cycle → stage-1 rerun
   w/ uart-stamp.py; my decision on BL30-patch scope — IF DARK, the FIXED
   seqemu blob (docs §14c + §15) is the ready candidate.

## ENTRY 2026-12-13 10:0x→10:2x (board-A/board-D-wifi UP, board-B/board-C dark — no power cycle):
   **LIVE VRTC KO-SWAP ATTEMPT: PROVEN IMPOSSIBLE + KIT HARDENED (docs/
   vrtc-live-swap-findings.md).** Goal: make the fixed ko (96027d8d) live on
   board-A/board-D-wifi without a warm cycle. Findings: (1) this kernel's bound platform
   drivers hold NO module ref (lima/vdec/wdt refcnt 0 while bound; zero
   try_module_get in drivers/base) — the old "bound=refcnt 1" theory was wrong;
   (2) rtc_meson_vrtc carries a boot-time refcnt 1 with NO findable holder
   (no fd, no fuser, no module holders; rtc_class_open has no arm64 caller) —
   permanent pin; (3) unbind does NOT release it: rmmod still fails AND the
   rtc_device leaks (IDA 0 never freed → rebind registers as **rtc1**).
   COLLATERAL: board-A now rtc1-named until reboot, and the rebind re-probed the
   old ko ⇒ its alarm_time reset to 0 ⇒ board-A suspend-refuse is GONE (now
   old-ko H1-class — trust gate still protects scripted runs). board-D-wifi untouched
   by the swap (only redeployed the gxl-wake-test ko — it had silently vanished;
   its HW alarm reg carries stale 0x12d, self-heals at first fixed-ko boot).
   FIXES: deploy-vrtc-patch.sh live-swap path REMOVED → STAGED + cold-boot is
   the ONLY activation, new verify_live register probe; ALL 6 exp/battery
   scripts now resolve the RTC device BY NAME (meson-vrtc in
   /sys/class/rtc/rtc*/name) — rtc0 hardcoding eliminated; live-validated on
   board-A: RTC=rtc1 resolved, probe ran, correctly printed STILL-OLD
   (arm=0x12d/clear=0x12d). All scripts bash/sh -n clean.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first;
   board-C power cycle → stage-1 rerun w/ uart-stamp.py; board-A/board-D-wifi pick up fixed
   ko at next cold boot (do NOT unbind/rmmod vrtc again).

## ENTRY 2026-12-13 10:4x→11:0x (board-A/board-D-wifi UP old-vrtc-ko suspend-refused,
board-B/board-C dark — ping sweep, no power cycle): board-independent — **KIT
ALIGNED TO THE FALSIFIED SMC-ARM: gxl-ao-wake REWRITTEN to resume-half only.**
- `src/gxl-ao-wake/gxl-ao-wake.c`: the SMC 0x82000042 arm half REMOVED (BL31
  RE §6: handler = STATUS_REG3 bit-8 sticky boolean, NOT a wake-arm; and BL30
  RE §10: wake descriptor never written by anyone) + the EXP-C AO-mirror
  contingency REMOVED (§7 DEAD). Surviving half = exit_reg read at
  PM_POST_SUSPEND + KEY_POWER down/up synthesis when the nibble matches
  `amlogic,wake-nibbles` (u32 mask, default 0x44 = BIT(2 REMOTE)|BIT(6
  POWER_KEY) — the press round pins which one the AO sequencer stamps);
  pre_exit STALE-AMBIGUOUS snapshot kept. Needed in BOTH press outcomes:
  the wake edge is always eaten by BL30 while the GIC is dead.
  ko REBUILT via build-ko.sh: vermagic 7.2.15-edge-meson64 ✓, binary
  string-verified SMC-free, md5 **6bd4796494ea18a50528ee5f0b3d0645**
  (supersedes 52dcef9c; artifacts/ + aml3 runbook ledger updated).
- `dt/ao-wake-snippet.dtsi` rewritten to match (wake-nibbles replaces
  wake-reason, no wakeup-source, single reg entry); `scripts/build-dtb.sh`
  v3 check updated accordingly and re-run: ALL PASS, v2 bit-exact vs
  deployed (6a3f1ca4), v3 rebuilt 50c893e6 (supersedes b5485bba).
- `scripts/press-battery.sh` default battery order → "arm0 arm2 arm6"
  (arm0 FIRST per §6/§10; arm2 kept solely for its ir_arm PIN_SEL mux
  delta, arm6 = control round). `docs/exp-runbook.md` §2/§3 rewritten:
  EXP-A is the primary round, EXP-B CLOSED NEGATIVE (with the residual
  ir_arm note). `docs/aml3-production-deploy-runbook.md` step 3 rewritten
  around the press verdict (wakes → resume-synthesis stack; DARK → BL30
  seqemu is the only remaining path, NEW SCOPE my decision).
NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first;
board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 11:0x→11:2x (board-A/board-D-wifi UP, board-B/board-C dark — ping sweep,
   no power cycle): board-independent — **FLEET-BLOB VRTC RE-ANCHOR CLOSED +
   TIMERB ENTRY DATASHEET-PROVEN + AWAKE-RATE PROBE TESTED-AND-KILLED (docs/
   bl30-re-findings.md §16).**
   - AUDIT: the §04:0x "VRTC alarm reg 0xa8 never touched by BL30" verdict — the
     load-bearing fact behind "countdown is pure HW" — had only ever been proven
     on the p212 blob; the §12 re-anchor list didn't include it. Ran the full
     scan on the FLEET blob (new tracked tool `scripts/bl30-alarm-scan.py`:
     literals + computed [reg,#0xa8] + whole 0x90..0xb0 window + vector table):
     VERDICT HOLDS — zero literals; the two computed +0xa8 hits (0x10003022 ldr,
     0x100034b6 str) are RAM struct refs via r=0x10006f70 (the M3's HHI
     save/restore block — code copies 0xc8836xxx clock regs at offsets 0x78..0xb4),
     not AO MMIO. False-positive class documented.
   - DATASHEET WIN: S905X public datasheet `ISA_TIMER_MUX` @word 0x2650 =
     byte 0xc1109940 — the exact register BL30 programs: bits[3:2] TIMERB
     timebase (11=1ms), bit13 periodic, bit17 enable, bits[10:8] TIMERE (001=1µs).
     BL30 fn 0x1000407c (TIMER_MUX |= 0x22000|0xc, LOAD=1000) ⇒ suspend entry is
     EXACTLY 1.0 s — §15 inference now datasheet-proven; live baseline
     0x000f310c decodes bit-exact. IRQ1 handler fully decoded: wake-slot store
     d380[0]=1 (UNDEFINED bucket); full stub family re-confirms irq→method map
     (9→REMOTE, 0xa→RTC, 0x2d→POWER_KEY, 0x2e→AUTO...) on the fleet blob.
     NVIC priority-init table @0x4bb4 (30 irq/prio pairs → IP regs) matches §10
     census. Mystery {fn,5000} word table @0x4bf0: no literal consumer — logged
     unexplored, button-irrelevant.
   - LIVE EXPERIMENT (safe-class, board-A): attempted awake entry-rate measurement —
     peek AO VRTC block 0xc8100080 x16 → SYNCHRONOUS EXTERNAL ABORT ×4 (block
     0x80..0x9c is AP-invisible; only 0xa8 is exposed). Board survived, healthy
     (60 °C, ssh fine, load normal); [DIE] taint until reboot, harmless. The
     write-context bash dies with the SEA (explains the ssh RC=255 mid-command
     pattern). ⇒ awake rate probe IMPOSSIBLE; V=1024 rung on board-B stays the ONLY
     rate discriminator.
   - PRESS-ROUND DESIGN FLAG (folded into exp-runbook §1): if the rung shows
     ~1 s ⇒ M2 (32.768 kHz) ⇒ 15-bit field caps any backstop at ~1.0 s ⇒ V=8*WAIT
     fires in ~15 ms and self-invalidates every round — press rounds must then
     run WITHOUT RTC backstop (user-present, adapter in hand). Only M4 (8 Hz)
     keeps the timed backstop usable. This is now stated up-front so the session
     plan branches correctly right after the rung.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (backstop form decided by the rung per runbook §1); board-C power cycle →
   stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 11:2x→12:0x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep, no power cycle): board-independent — **BL30 PATCH BLOBS FUNCTIONALLY
   PROVEN via NEW Unicorn emulator; two real patch bugs found+fixed (docs §17).**
   - `scripts/bl30-emu.py` (NEW tracked): emulates the fleet BL30 on a Unicorn
     Cortex-M3 with MMIO traps. Test A = entry cave from REG_CALLSITE (asserts
     NVIC ISER0/ICPR0 bit9 + gpio writes land); Test B = handler-cave guard across
     d600 ∈ {-1,1,0}; Test C = END-TO-END patched suspend fn (AP handoff simulated,
     deep block under traps, spin2 entered with firmware's own d600=-1 stamp,
     vector[9] dispatched = simulated press, firmware's own resume path runs,
     exit_reg captured). Emulator fidelity scaffolding documented in §17 (logger
     skip, timer auto-advance, DDR PHY state machine, ready-bit pins; Thumb-bit
     preservation on PC writes from hooks — the class of emulator bug that briefly
     faked a "clobbered r5" firmware mystery).
   - BUG 1: seqemu guard `cmp r0,#0` — spin2-armed state is d600=-1 (literal-resolved
     0x10003e1e str), old handler could never ack → fixed `adds r0,#1`.
     BUG 2: full cave wrote gpio regs before REG_FN which clears PIN_SEL0=0 itself
     → re-arm clobbered → registration moved first. SIDE FINDING: BL30 clears the
     mainline ch1←GPIOAO_7 PIN_SEL mux at EVERY suspend entry — concrete mechanism
     behind arm0 DARK; press-round peek of 0xc1109884 predicts 0x73a→0x0 live.
   - VERDICT after fixes: ALL PASS on all 3 blobs; emulated press → exit_reg
     [0x0, 0x20000000] → nibble 2 REMOTE → gxl-ao-wake resume-half (0x44 mask)
     would synthesize KEY_POWER. Chain proven in emulation.
   - PIPELINE: repack scripted as `scripts/bl30-repack.sh` (5 gates incl. boot0
     payload byte-cmp + bl30 decrypt round-trip); factory FIP entries preserved at
     ~/re-blobs/gxl-bl30/factory-entries (scratch was 24h-prunable). Rebuilt:
     full 79199f66, seqemu 929ee92a (nvic9 341f0232 unchanged); boot0-button-{nvic9,
     full,seqemu} = 18f4d65f/548edb86/650a6b33; MD5SUMS refreshed; STALE pre-fix
     artifacts deleted (6ddf56c3 boot0 = DEAD). NO board write — still NEW SCOPE
     awaiting user.
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (now with a mechanistic DARK prediction + live-checkable PIN_SEL0 peek);
   board-C power cycle → stage-1 rerun w/ uart-stamp.py.

## ENTRY 2026-12-13 12:0x→12:2x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep, no power cycle): board-independent + safe live probe — **§18 DELIVERED:
   the §17 PIN_SEL-clobber side-finding upgraded to a LIVE-PROVEN production bug +
   upstreamable fix drafted.**
   - Source audit (7.2 fleet worktree): gpio_irq_sel_pin called ONLY from
     request_channel <- domain_alloc (boot/map time); driver has zero PM ops;
     IRQCHIP_PLATFORM_DRIVER_END macro accepts extra .driver initializers via
     __VA_ARGS__ (clean hook point).
   - Live proof on board-A (non-suspend, ko poke simulation): healthy press +1,
     PIN_SEL0=0 press +0 + ~66 Hz spurious storm from floating input 0, restore
     press +1. Registers verified restored (0x73a), board healthy.
     METHODOLOGY NOTE: irq counting MUST sum all CPU columns (per-CPU read gave
     a false +0 baseline on run 1).
   - NEW patches/0003-irq-meson-gpio-restore-channel-setup-on-resume.patch:
     channel_types[] saved in meson_gpio_irq_set_type, platform_set_drvdata in
     probe, noirq-resume re-apply loop over allocated channels (sel_pin +
     set_type). Gates: git-apply-check clean vs fleet worktree (coexists with
     local SKIP_SET_WAKE change), checkpatch --strict 0/0/0, cross-compiled OK
     (container needs `bc` — not in build-ko.sh's package list).
   - Design consequence recorded: resume re-arm is mandatory in BOTH press
     outcomes; final choice = upstream patch 0003 vs gxl-ao-wake ko re-arm
     (decide after press round; ko route needs no kernel change).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
   (peek of 0xc1109884 now carries a hard prediction: 0x73a→0x0); board-C power
   cycle → stage-1 rerun w/ uart-stamp.py; BL30-patch scope still my decision.

## ENTRY 2026-12-13 12:3x→12:5x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep at entry start, no power cycle): board-independent — **§19 DELIVERED:
   the ko resume re-arm IMPLEMENTED + a latent production-ko bug killed.**
   - `src/gxl-ao-wake` gained the gpio_intc resume re-arm (docs/bl30-re-findings
     §19): optional reg entry 1 = CBUS gpio_intc block (0xc1109880, 0x10);
     PM_SUSPEND_PREPARE snapshots the 4 words (EDGE_POL/PIN_03_SEL/PIN_47_SEL/
     FILTER_SEL, mainline layout verified vs worktree irq-meson-gpio.c),
     PM_POST_SUSPEND restores any changed word with a per-word dev_info line.
     Snapshot-at-entry beats a hardcoded ch1 write: correct for every allocated
     channel + survives probe-order reallocation. Notifier placement == patch
     0003's noirq-resume point, so the ko route fully covers the design
     requirement WITHOUT a kernel rebuild — the upstream-vs-ko decision now
     costs nothing either way.
   - LATENT BUG FOUND BY AUDIT: entry 0 was mapped with devm_ioremap_resource,
     but /proc/iomem on board-A shows aobus pinctrl claims sub-ranges inside
     0xc8100000..0x400 → region request would EBUSY the probe on the FIRST
     live bind (the ko had never been bound — would have eaten a press-round
     session). Fixed: plain devm_ioremap both windows (gxl-wake-test poke
     pattern, live-proven on both). gpio_intc block itself unclaimed.
   - ARTIFACTS: ko rebuilt md5 ed522e98 (supersedes 6bd47964), v3 DTB rebuilt
     989374ba with BOTH reg entries (supersedes 50c893e6), v2 bit-exact
     unchanged (6a3f1ca4); build-dtb.sh new gate verifies the re-arm reg
     INSIDE the ao-wake node; aml3 runbook ledger updated.
   - BLOCKED PATH NOTED: CONFIG_OF_OVERLAY is not set on the fleet kernel ⇒
     no configfs-overlay to bind the ko awake on board-A; live validation of the
     restore path rides the v3 deploy after the press verdict.
   - BUILD HAZARD RECURRED: worktree .config poisoned at 12:30 (BTF "not set"
     — WiFi-loop olddefconfig-without-CROSS_COMPILE class AGAIN); reseeded
     from board-A /boot/config + in-container olddefconfig with dwarves; the
     build-ko.sh BTF guard caught it before any bad artifact shipped. bc
     added to build-ko.sh package list (§18 in-tree-build note).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first;
   board-C power cycle → stage-1 rerun w/ uart-stamp.py; BL30-patch scope my decision.

## ENTRY 2026-12-13 12:5x→13:0x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep + board-C UART echo-dead re-probe, no power cycle): board-independent —
   **LOAD TEST OF THE NEVER-LOADED ao-wake ko CAUGHT A BUILD-PIPELINE POISON (see
   CURRENT BLOCKER 13:0x for full root cause): ed522e98 vermagic lacked
   -edge-meson64 ⇒ insmod ENOEXEC on any fleet board.** Deliverables this entry:
   - build-ko.sh hardened: LOCALVERSION-aware regeneration of
     include/config/kernel.release + include/generated/utsrelease.h (the actual
     vermagic source — syncconfig alone never touches them), utsrelease suffix
     grep, and a final modinfo VERMAGIC GUARD that fails the build loudly.
   - Worktree .config found re-poisoned (BTF not set) — reseeded from .104
     /boot/config (standing rule, third recurrence of the WiFi-loop hazard).
   - gxl-ao-wake ko REBUILT md5 fbcd1ad4 (supersedes ed522e98): vermagic
     7.2.15-edge-meson64 ✓, LOAD-TESTED live on board-A (insmod OK, inert without
     DT node as expected, rmmod OK), staged /root on board-A + board-D-wifi together with
     the v3 DTB (989374ba) so the post-press PASS deploy is copy-only.
   - Kit audit: press-battery KO_MD5 2aaadbb9 == artifact ✓; exp-ab.sh insmods
     the staged ko itself (line 63) so the board-D-wifi "vanished ko" is NOT a mystery —
     deploy-test-ko.sh deliberately rmmods after its load-verify; rounds are
     self-contained. RTC-name resolution on board-A confirmed working (rtc1).
   NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first;
   board-C power cycle → stage-1 rerun w/ uart-stamp.py; BL30-patch scope my decision.

## ENTRY 2026-12-13 13:0x→13:1x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep + board-C UART re-probe silent, no power cycle): board-independent —
   **§20: DEEP-BLOCK REGISTER IDENTITIES CORRECTED — CBUS SURVIVES SUSPEND,
   seqemu patch physically viable (docs/bl30-re-findings.md §20).**
   - The §13 "clk mask 0xc1104484" is actually RESET1_LEVEL (S905X datasheet
     changelog v0.3; body prints a 33-bit typo 0xc11004484). Deep block bic
     bits [28:16] = global resets 48..60 = A53 cluster block ONLY (verified
     against mainline amlogic,meson-gxbb-reset.h + reset-meson-common.c
     id/32 mapping). Resume fn pulses them (bic→delay→orr). 0xc81000e0/e4 =
     AO_RTI_PWR_SYS_CPU_CNTL0/1 (isolate/sleep, datasheet). ⇒ suspend
     teardown touches zero CBUS peripherals; gpio_intc has no reset line at
     all; DDR self-refresh independently proves CBUS power. THE LAST PHYSICAL
     VETO against the seqemu patch is dead — a cave-armed gpio_intc channel
     can latch a press edge during suspend; only the IRQ9 wiring question
     remains, which is exactly what the press round answers.
   - TIMERB setup fn 0x407c NOT dead code: registered in the {fn,deadline}
     callback table @0x4bf0 (reached via pointer @0x5b68, dispatcher fn
     0x4134 called from init loop @0x4212) — §16 "no literal consumer"
     corrected. Live proof on board-A (safe awake ko peek): 0xc1109940 carries
     BL30's exact TIMERB bits (mainline only programs TIMERA/E fields),
     0xc1109948 non-zero and MOVING between peeks = TIMERB counting.
     0xc1109948 is inside exp-ab.sh's existing 0xc1109900 x24 window ⇒ press
     round now carries a direct CBUS-clocking witness across the freeze.
   - Registration-fn NVIC enable map completed: descriptor bit 0x80→IRQ1
     (+TIMER_MUX bic 0x400), bit 4→IRQ42 WIFI, bit 0x100→IRQ45 POWER_KEY;
     resume mirror disables the same set. All descriptor-gated ⇒ never runs.
   - No board state changed (board-A peek-only). Kit untouched.
NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
(now with a fully de-vetoed seqemu fallback + sharper PRE/POST reading); .197
power cycle → stage-1 rerun w/ uart-stamp.py; BL30-patch scope my decision.

## ENTRY 2026-12-13 13:2x→13:4x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep, no power cycle): board-independent — **§21: VENDOR GXL M3 SUSPEND
   FIRMWARE SOURCE FOUND — the §20 "last unknown" (gpio_intc→AO-NVIC wiring)
   CLOSED WITHOUT the press round (docs/bl30-re-findings.md §21).**
   - github.com/Stane1983/uboot-amlogic carries the GXL scp_task source
     (suspend.c/suspend.h/scp_remote.c + per-board pwr_ctrl.c) — same codebase
     lineage as the fleet BL30 blob; wake-slot array base computes to
     0x1000d380 = BIT-EXACT with our binary RE (cross-validation).
   - suspend.h: IRQ_GPIO0..3_NUM = NVIC 8..11 ⇒ CBUS gpio_intc ch0..3 wiring
     SOURCE-CONFIRMED; our button's channel (mainline allocated ch1 = IRQ9) has
     a real handler in the fleet blob. detect_key() = WFI loop over slots.
   - §7 slot labels were a slot-index==WAKEUP-enum coincidence: REMOTE wake =
     AO IR-decoder NVIC42 (NEC-frame decode required — raw button short is
     UNUSABLE via the IR block); real power key = AO_GPIO0 NVIC46/GPIOAO_2
     (armed via AP-invisible 0xc8100084); NVIC45 = CEC ⇒ press-battery arm6
     demoted to negative control (it tests CEC, not a power pad).
   - +10 PIN_SEL mystery SOLVED: vendor EE-bank enum + 10 = GXBB PIN_SEL input
     table exactly; AO pins never traverse PIN_SEL. Our ko writes GXL input-space
     values directly (correct). IRQ_IN2 tap = TXLX-only in vendor code ⇒ GX
     dead end closed (no 0xc1109860-68 poke needed).
   - Unresolved (moot for seqemu): does the fleet blob's detect loop CONSUME
     slot 2 (gpio ch1)? p212 source doesn't check it; fleet per-slot literals
     absent. FULL-patch variant depends on that consumer; SEQEMU bypasses it —
     seqemu confirmed the robust patch form.
   - No board state changed; kit untouched. Committed + pushed.
NEXT: unchanged — board-B power cycle → V=1024 rung → press-battery arm0-first
(arm6 now understood as CEC control); board-C stage-1 rerun w/ uart-stamp.py;
BL30-patch scope my decision (seqemu = recommended form).

## ENTRY 2026-12-13 13:5x→14:1x (board-A/board-D-wifi UP refuse-safe, board-B/board-C dark — ping
   sweep at entry start, no power cycle): board-independent — **§22 DELIVERED:
   BL301 DECRYPTED — the fleet FIP's second M3 blob was the blind spot in the
   §13 elimination proof (docs/bl30-re-findings.md §22).**
   - `gxlimg -t bl3x -d bl301.enc` → 8704 B Cortex-M3 image (md5 1541101d,
     ~/re-blobs/gxl-bl30/bl301-fleet.bin, out of git). Identity: it IS the
     compiled GXL scp_task from the §21 source tree — detect_key, the
     `time_out*100` alarm math, wakeup_timer_setup (TIMER_MUX|=0x11003,
     TIMERA=10) all bit-exact vs gxl_p281_v1 pwr_ctrl.c. The `exit_reason:0x`
     UART line = bl301 output (attribution fix).
   - HANDSHAKE WRITER FOUND: config.h SECURE_TASK_RESPONSE_MEM_BASE=0x1000d600 +
     user_task.c secure_task writes *response=1 + method after detect_key
     returns ⇒ §13's "AO sequencer HW/ROM" conclusion CORRECTED — the writer is
     bl301 software, via d400/d600 share-mem task protocol. Full M3 architecture
     now source-visible: bl30 = power sequencer + spin waits; bl301 = task app
     (detect_key WFI loop = the live suspend state).
   - VRTC MODEL REBUILD: countdown = bl301 software count of AO_DEBUG_REG2×100
     CBUS-TIMERA entries (§16 "HW comparator" DEAD). No IRQ_VRTC branch exists on
     GXL at all — RTC wake IS the AUTO(7) path (nibble 7 3/3 finally explained).
     Rate: freeze(V)=V×100×entry; entry candidates 107 µs/1 ms/10 ms → V=1024 rung
     predicts 11 s/103 s/1024 s (all wake-safe). V=8→1.046 s span best fits 1 ms
     (unit ≈100 ms — kernel "seconds" fire 10× early: candidate upstream finding
     once the rung pins it).
   - PRESS ROUND: arm0 DARK now SOURCE-PROVEN (no irq[IRQ_GPIO1]==9 consumer in
     fleet detect_key — exact C4/G12A VRTC-bug class Armbian already patches).
   - NEW PATCH DESIGN (bl301-native, recommended over seqemu): add the missing
     detect_key branch (cave in bl301 tail zero-pad) + existing bl30 full cave
     (PIN_SEL re-arm + NVIC9 CLR/EN) → wake runs the SAME native path as the
     proven timer wake; gxl-ao-wake nibble-2 KEY_POWER synthesis already staged.
     bl30-patch.py bl301 mode = next board-independent entry's work.
   - TOOLING: scripts/bl301-scan.py + scripts/bl301-xref.py tracked (literal +
     const-tracking scan; Thumb ldr-literal xref/function dump).
   NEXT: unchanged — board-B power cycle → V=1024 rung (predictions updated §22) →
   press-battery arm0-first; board-C stage-1 rerun w/ uart-stamp.py; BL30/BL301
   patch scope my decision (bl301-native branch patch now the recommended form).


## ENTRY 2026-12-13 14:2x→15:0x (FLEET RETURNED ~14:26 — user power-cycled
   board-B/board-D-wifi/board-C; board-A dark; ended board-B DARK again from the rung): **V=1024 RATE
   RUNG EXECUTED — DECISIVE NEGATIVE: the §22 rate model is DEAD; new value-ceiling
   boundary (60, 1024].**
   - board-B first-boot battery ALL-GREEN: button irq32 armed, gpio-keys bound,
     HandlePowerKey=ignore, **VRTC_LIVE=patched** (cold boot picked up the fixed
     96027d8d initramfs — end-to-end pipeline proven again), phy-relink deployed,
     AllowSuspend=yes, boost disabled. Boot forensics note: journal "boot 0"
     spanning 01:43→14:28 was fake-hwclock mis-stamping the fresh 14:26 boot
     (RTC resets to epoch on unplug; NTP corrected at 14:26:33) — NOT a resume;
     the V=32768 run truly never fired (12 h dark).
   - Census: board-D-wifi cold boot picked up the fixed ko too (disk 96027d8d + functional
     marker) + button armed + gates green = fully-armed bench (WiFi-only, deaf
     resume risk). board-C disk ko was old patched 985e62b9 → deploy-vrtc-patch.sh
     run: fixed ko STAGED + INITRAMFS-VERIFIED (activates next cold boot); its
     functional probe left a stale alarm_time (old ko dead-clear) ⇒ board-C suspends
     REFUSE until reboot = safe.
   - KIT FIX (committed 6b724f2): exp-g.sh stage-2 body used $RTC without defining
     it (only stage-1 resolved it) → `echo 0 > /sys/class/rtc//wakealarm` failed
     silently in the body. Benign this run (wakealarm empty at boot + gate cleared)
     but a real latent hazard — stage 2 now resolves RTC by name + FATALs if absent.
   - gxl-wake-test ko 2aaadbb9 deployed + left LIVE on board-B (deploy-test-ko.sh
     verifies then rmmods; exp-g needs it loaded — insmod kept).
   - **RUNG: FORCE=1 exp-g.sh board-B --prewrite 1024** — all gates passed (disk md5,
     functional 0002 marker, readback 0x00000400), board suspended ~14:33:4x.
     Script window 300 s expired DARK; extended watcher STILL-DARK at 15:03:50
     (+30 min) ⇒ past even the 1024 s (10 ms entry) prediction ⇒ V=1024 NEVER FIRES.
   - BL301 STATIC ANSWER (fleet blob, full detect_key disasm @0x1404 + literal
     pool): `movs r4,#0x64; ldr r3,[0xc81000a8]; muls r4,r3,r4` — value×100 with
     NO mask/cap; TIMERA branch polls wake-slot d380[0]==1 (IRQ_TIMERA_NUM=1),
     consumes (→0xFFFFFFFF), decrements r4, at zero: bl wakeup_timer_clear +
     exit=AUTO(7); WFI loop otherwise. Matches p281 vendor source bit-exact
     (time_out_ms=time_out*100). Vendor aml_vrtc.c set_wakeup_time + mainline
     driver both writel() the raw value unmasked ⇒ nothing in software narrows it.
     ⇒ ceiling is HW-side: AO decode of the alarm reg (W8: field ≤8 bits —
     0x400&0xFF=0 and 0x8000&0xFF=0 both explain the two DARKs; W10: 10-bit also
     fits) or a WINDOW that aborts long countdowns (V=60 fired ~7.5 s in; V=1024
     would need ~128 s at the 800/s rate pinned by V=8→1.046 s).
   - Rate ledger: only ONE clean point (V=8 → ~1.0 s ⇒ ~800 decrements/s ⇒
     TIMERA IRQ ≈ 1.25 ms — vendor comment "10 ms" NOT confirmed). V=1000 rung
     pins rate AND width in one safe shot (see blocker).
   - Historical re-audit: every "≥15 s dead" alarm failure was on .197
     (resume-crash, UART-proven) or board-D-wifi (WiFi-deaf) — no clean data point ever
     contradicted small-V firing; the duration-ceiling story fully collapses
     into board-identity + value-ceiling.
   NEXT: board-B power cycle → V=1000 rung (W8: ~29 s / W10: ~125 s / WINDOW: dark —
   span arbitrates) → press rounds (backstop form decided by the rung per blocker
   note); board-C next cold boot = fixed ko live → stage-1 rerun w/ uart-stamp.py is
   MOOT for rate (rung covers it) — keep only as resume-crash witness if useful.

## Phase 1 experiment queue (run in order on first live bench board, board-B preferred)
1. EXP-A (zero code): suspend → jumper GPIOAO_7→GND → wake? (BL30 watches AO GPIO unconditionally?)
2. EXP-B: test ko: `arm_smccc_smc(0x82000042, R, 0, 0)` pre-suspend + suspend → press → wake?
   REVISED 2026-12-13 05:1x per BL30 RE §7: run R=2 (REMOTE→gpio_intc ch1, needs ko
   `ir_arm` PIN_SEL mux first — exp-ab.sh arm2 does both) FIRST, then R=6 (POWER_KEY→
   dedicated pad, no GPIO routing). PASS path pre-staged: v3 DTB with ao-wake node
   already built (artifacts/dtb/, see 20:0x entry) — deploy v3 + gxl-ao-wake.ko.
   CORRECTED 2026-12-13 §21 (vendor source): the SMC arms are INERT (§6) and the
   method labels were slot-coincidence — REMOTE=IR-decode NVIC42, NVIC45=CEC,
   power key=NVIC46/GPIOAO_2. The press battery's real content is the PIN_SEL
   mux state per round (arm0 = v2 as-is on ch1); arm6 = CEC negative control.
3. ~~EXP-C~~ DEAD 2026-12-13 05:1x: BL30 never references the inferred AO mirror
   0xc8109880 anywhere in the image; GPIO wake rides the CBUS gpio_intc block
   (0xc1109880) that mainline already drives. No blind AO peek needed.
4. ~~EXP-D~~ DONE 2026-12-12 23:3x (see ENTRY): nibble=7 (AUTO) after alarm wake on 3/3 runs,
   exit_reg rewritten per wake; side-discovery: freeze was ms-scale ⇒ alarm-units model M2.
5. EXP-E: RTC duration ladder (5/8/15/25s) with exit_reg reads — may explain the ≤8s ceiling.
   TOOLING READY 15:3x: `scripts/exp-e.sh probe|<dur_s>|settimeout <v>` (refuses >8s without
   FORCE=1 — a lost wake costs a user power-cycle; run only in a user-present session).
   Test ko rebuilt with WRITABLE `debug` attr (time_out hypothesis): md5 d41dab30c905cba6a28193829a5e1bab.
   UPDATE 16:1x: EXP-D/E BLOCKED — board-A went dark on the ≤8s recipe itself (see CURRENT
   BLOCKER). All suspend-class experiments now require a user-present session on a board
   WITH serial (board-C) or explicit user acceptance of the power-cycle cost.
   UPDATE 16:4x: add `echo 'file rtc-meson-vrtc.c +p' > /sys/kernel/debug/dynamic_debug/control`
   before each rung — printed alarm_secs<=0 + "already passed" = H1 confirmed per attempt.
6. EXP-F (NEW 16:4x, RUN FIRST on board-C when user-present): pre-write the alarm countdown
   via ko `debug` attr BEFORE the freeze (scripts/exp-f.sh <s>) — removes the elapsed-window
   entirely. Wakes ⇒ H1 confirmed + this becomes the standard backstop for ALL suspend tests
   (incl. EXP-A button runs); dark ⇒ H2/H3 (BL30 clobber / dead entry), EXP-E dyn-debug then
   discriminates. Full reasoning: docs/alarm-wake-flakiness-analysis.md.
   UPDATE 18:5x: vendor RE (docs/vendor-vrtc-alarm-re.md) shows the arm-time write
   is the field-proven vendor flow → H2 disfavored; patched ko now carries 0001+0002
   so EXP-F can run in production form (plain rtcwake, no ko pre-write).
   UPDATE 21:2x: production form SCRIPTED — `scripts/exp-f-prod.sh <ip> <s>`
   (gated, setsid-detached, kernel-PM-stamp verdict). Run it instead of the ko
   pre-write form now that the patched vrtc ko carries 0002.

## Phase 1 (superseded notes)
- RE MATERIALS located 2026-12-12: mainline driver pattern = drivers/irqchip/irq-meson-gpio.c
  (6.18 fleet worktree ~/build/cache/sources/linux-kernel-worktree/6.18__meson64__arm64) —
  INIT_MESON_A4_AO_COMMON_DATA + a4_ao_params + "amlogic,a4-gpio-ao-intc" prove the AO variant
  pattern; GX AO compatible does NOT exist yet (must add). Vendor reference DTB: extract from
  ~/Code/tvbox-extract/emmc_full_backup.img (ampere A9 full eMMC dump — find boot/emmc
  partition, pull p291/board-D dtb, dtc -I dtb | grep ao_gpio_intc for reg + GIC SPI number).
  NEXT ENTRY: start there.
- CBUS intc dies with GIC in deep suspend — wake needs the AO block (c81009880) or SCP wake regs
- RE sources: vendor 4.9/3.10 BSP (drivers/amlogic/input, pm code); fleet eMMC may hold stock
  Android = live reference (probe /proc/interrupts, /sys pm, iomem dumps around remote wake)
- Risk: BL31 secure monitor may trap AO wake regs → SMC interface needed (precedent: pwrc/vrtc)
- Deliverable: AO intc DT node + irq-meson-gpio params (driver already has a4_ao/a9_ao variants —
  pattern exists) + gpio-keys wake → suspend → jumper GPIOAO_7→GND → WAKE
- Upstream: yes — binding already yaml'd (v6.5), AO-intc variants merged for newer SoCs

## Verification gates (final acceptance)
- [x] Phase 0: gpio-keys binds (board-B: input0/event0 + irq 32 armed, 2026-12-12);
      **SOFTWARE-INJECTED evtest capture DONE 2026-12-13 on board-A**: gpioset falling
      edge on gpiochip0 line 7 → evtest /dev/input/event0 logged KEY_POWER value 1 +
      SYN + value 0 (50 ms debounce release), irq32 count 2→3, board survived
      (HandlePowerKey=ignore re-proven empirically). PHYSICAL press capture still
      pending user at bench (EXP-A/B round).
- [x] board-D wdt-survives-suspend gate: NEGATIVE (2026-12-12) — wdt dead across suspend,
      board-D marked suspend-experiments-unsafe (see Board roles)
- [ ] Phase 1: echo mem > /sys/power/state → jumper press → box wakes (board-B first, then board-C)
- [ ] phy-relink hook fires on resume → network self-recovers (journalctl -t phy-relink)
- [ ] Duration ladder mapped (5/8/15/25s alarms, dynamic-debug alarm_secs capture)
- [ ] Deploy to board-C + user button install (desolder TSOP, solder switch signal→GND)

## Journal
Every meaningful action appends to ~/journals/button.log (forwarded to phone).
