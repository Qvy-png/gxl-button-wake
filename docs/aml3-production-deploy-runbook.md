# board-C production deploy runbook (final acceptance gate)

Preconditions (all must be green BEFORE this runs):
- EXP-A/B/C verdict picked the wake-arming path (naked BL30 AO watch / SMC ko / AO-intc contingency).
- EXP-F + accept-vrtc passed: patched rtc-meson-vrtc (0001+0002, md5 985e62b9) proven on serial.
- User present for the hardware step and at least one supervised suspend.

board-C = board-C (board-C). UART on ttyUSB0 (console=ttyAML0). Headless mode: labwc
currently disabled — restore only if the user wants the desktop back
(`systemctl enable --now labwc`). Idle 42 °C verified.

## 1. Hardware (user)
Per docs/button-test-guide.md: desolder the TSOP module from the front panel,
solder a momentary button between the OUT pad (= GPIOAO_7, pin 1) and GND
(pin 2). NEVER VCC (pin 3) — 5 V backfeed kills the pin domain.
Internal pull-up comes from the DTB (`bias-pull-up` on GPIOAO_7), no external resistor.

## 2. Software stack on board-C (order matters)
1. `scripts/first-boot.sh board-C` — battery check after power-on
   (gpio-keys bind, irq 32 armed, rtc0 live, DTB md5, phy-relink hook, AllowSuspend).
2. vrtc safety ko ON-DISK (persist across reboots):
   `scripts/deploy-vrtc-patch.sh board-C` (stages to
   /usr/lib/modules/$(uname -r)/kernel/drivers/rtc/ over the stock module,
   md5-verified, .orig backup; reboot; verify `modinfo rtc_meson_vrtc | grep 985e62b9`
   is NOT how you verify — check `dmesg | grep 'alarm armed at set time'` after an
   `rtcwake -m no -s 60`).
3. Wake driver (ONLY after EXP verdict):
   - Press round wakes (nibble 2 or 6): the wake edge is still eaten by BL30
     while the GIC is dead ⇒ install the RESUME key-synthesis half: fold
     `dt/ao-wake-snippet.dtsi` into the board DTS (board tree archive dt/ +
     repo dt/ — BOTH, they are synced as of 2026-12-12 19:4x),
     rebuild DTB (`scripts/build-dtb.sh`), deploy to /usr/lib/linux-image-*/amlogic/ AND
     /boot/dtb*/amlogic/, install artifacts/gxl-ao-wake.ko (md5 fbcd1ad4)
     into /usr/lib/modules/$(uname -r)/extra/ + depmod. Set
     `amlogic,wake-nibbles` to BIT of the observed nibble. The ko ALSO
     carries the mandatory resume re-arm (reg entry 1 = gpio_intc block):
     BL30 clears PIN_SEL at every suspend entry, so without it the button
     is hardware-deaf after any resume (docs/bl30-re §17/§18).
   - Press round DARK: no DTB/ko combo can arm the wake (no AP-callable SMC
     exists, BL30 descriptor never written) — remaining path = BL30 seqemu
     blob patch (docs/bl30-re-findings.md §14c/§15), NEW SCOPE my decision.
     The gxl-ao-wake resume half (key synthesis + gpio_intc re-arm) is
     needed in BOTH outcomes.
4. `apt-mark hold linux-image-edge-meson64 linux-dtb-edge-meson64` — ALREADY SET
   on board-C (2026-12-10 clobber recovery); re-verify, an apt upgrade re-ships
   stock DTBs and re-enables the 1632 boost → hard hang.
5. Verify DTB on disk still has `/cpu-boost status = disabled`
   (`fdtget /usr/lib/linux-image-*/amlogic/meson-gxlx2-s905w-q96x-board.dtb /cpu-boost status`).

## 3. Acceptance test (user presses the real button)
```
login as user over ssh → rtcwake -m no -s 300   # long alarm = backstop only if 0002 ko live
systemctl suspend
```
- Press button within a few minutes → box must come back: ping, `journalctl -b`
  shows resume, phy-relink hook re-linked end0 (`board-C` reachable), dmesg shows
  the ao-wake resume line (method 6) or gpio-keys event.
- If 0002 ko live and alarm backstop needed: ≤8 s alarms are the ONLY proven
  duration without 0002; with 0002 the arm-time write makes long alarms real
  (EXP-F production run confirms).
- Repeat 3× for confidence (alarm flakiness was INTERMITTENT — single pass proves little).

## 4. Rollback points
- Every file overwritten has .orig/.bak alongside (deploy scripts enforce).
- u-boot manual boot always available via UART (console=ttyAML0 recipe in
  amlogic-tvbox-bringup skill) — board-C has the serial tap, it can never be
  permanently bricked by this stack.
- Worst case software regression: boot the SD reference image, re-run
  scripts/provision-board.sh path from the fleet tree.

## 5. Post-acceptance cleanup
- Remove test kos (gxl-wake-test) and any /etc/modprobe.d blacklists staged during EXPs.
- Re-enable labwc only if user asks.
- Commit final DTS + ko config to repo, tag `v1.0-button-wake`.
