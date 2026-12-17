# vrtc live ko-swap: IMPOSSIBLE on the fleet kernel (2026-12-13, proven on board-A)

Goal was to make the FIXED vrtc ko (96027d8d) live on board-A/board-D-wifi without a warm
reboot (warm cycles are the dark-board class on board boards). Outcome: live
swap cannot work on this kernel family, and attempting it degrades the board.

## Evidence chain (all on live board-A + 7.2 worktree source)
1. **Bound platform drivers hold NO module ref in this kernel.** `lima`,
   `meson_vdec`, `meson_gxbb_wdt`, `meson_saradc`, `nvmem_meson_efuse` all show
   refcnt 0 while bound; `grep try_module_get drivers/base/` → only
   firmware_loader/devcoredump/map. (The old "bound = refcnt 1" assumption
   behind the 21:1x rmmod failure was wrong.)
2. **`rtc_meson_vrtc` carries refcnt 1 from boot with NO visible holder**: no
   fuser on /dev/rtc0, no /proc/*/fd rtc entries, no module holders. The only
   `try_module_get(rtc->owner)` in the rtc core is `rtc_class_open()`
   (interface.c:772) — zero in-tree callers on arm64. nvmem core's
   `try_module_get(nvmem->owner)` (core.c:1105) is the CELL-CONSUMER path; the
   RTC nvmem offset cell has no consumer. Exact holder UNIDENTIFIED — but it is
   permanent and it also pins the rtc_device kobject.
3. **unbind does not release anything**: after `echo c81000a8.rtc > .../unbind`
   the refcnt stays 1 (waited 9 s), rmmod still fails, and the rtc_device is
   never released — the IDA slot 0 stays allocated, so a rebind registers as
   **rtc1** (no rtc DT alias exists on this board to force the id).
4. **Collateral damage of the attempt**: (a) board-A now runs with /dev/rtc1 until
   its next boot — every kit script that hardcoded rtc0 broke (fixed, see
   below); (b) the rebind re-ran probe → the old ko's internal `alarm_time`
   reset to 0 → **board-A suspends are NO LONGER REFUSED** — the board reverted
   from refuse-safe to old-ko H1 class (silent-brick if an elapsed alarm is
   armed). The register-level trust gate in the exp scripts still catches the
   old-ko live state before any scripted suspend.

## Rule going forward
**Fixed-ko activation = STAGED (disk + INITRAMFS-VERIFIED) + COLD BOOT only.**
The pipeline is already proven end-to-end (board-B/board-C cold boots came up
patched-live; functional clear probe green). Never unbind/rmmod
rtc_meson_vrtc on a fleet box.

## Kit changes this entry
- `deploy-vrtc-patch.sh`: live-swap path REMOVED (was a trap); now always
  STAGED + new `verify_live` register probe (arm 300 → reg!=0, clear → reg==0
  discriminates fixed/old/stock live, name-resolved RTC device).
- ALL exp/battery scripts now resolve the RTC device BY NAME
  (`grep -l meson-vrtc /sys/class/rtc/rtc*/name`) instead of hardcoding rtc0:
  exp-ab.sh, accept-vrtc.sh, first-boot.sh, exp-g.sh, exp-e.sh, exp-f-prod.sh.
  Live-validated on board-A: RTC=rtc1 resolved, probe ran, correctly printed
  STILL-OLD (arm=0x12d clear=0x12d = old-ko dead-clear signature).
