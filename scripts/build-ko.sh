#!/bin/bash
# Build gxl-wake-test.ko against the rouge 7.2 worktree (pattern from
# gxl-wifi/scripts/build-ko.sh: LOCALVERSION must match the board kernel,
# BTF section stripped, podman debian:trixie + cross gcc).
# usage: build-ko.sh [module-name] [out-ko-path]   (module dir = src/<module-name>)
set -e
WT=/home/qvy/Downloads/aml-x96q-rouge-905l/cache/sources/linux-kernel-worktree/7.2__meson64__arm64
MOD=${1:-gxl-wake-test}
SRC="$(cd "$(dirname "$0")/../src/$MOD" && pwd)"
OUT=${2:-/tmp/$MOD.ko}

podman run --rm --security-opt label=disable \
    -v "$WT":/k:z -v "$SRC":/m:z debian:trixie bash -c '
  set -e -o pipefail
  MOD=$1
  apt-get -qq update >/dev/null
  apt-get -qq -y install build-essential gcc-aarch64-linux-gnu \
      binutils-aarch64-linux-gnu flex bison libelf-dev dwarves bc >/dev/null 2>&1
  # syncconfig is MANDATORY: M= builds never regenerate autoconf.h from .config,
  # so a stale autoconf silently produces wrong struct-module offsets (BTF fields
  # shift .exit by 24B -> module loads [permanent], rmmod EBUSY — proven 2026-12-12).
  # LOCALVERSION MUST be passed to syncconfig too: it regenerates
  # include/config/kernel.release + utsrelease.h, and a LOCALVERSION-less run
  # poisons them to bare "7.2.15" — the M= build then bakes the WRONG vermagic
  # into every later ko (proven 2026-12-13: gxl-ao-wake ed522e98 insmod EUCLEAN
  # on the board; caught only by the load test).
  make -C /k ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
      LOCALVERSION=-edge-meson64 syncconfig >/dev/null
  # syncconfig does NOT regenerate kernel.release/utsrelease.h — a foreign
  # olddefconfig run (WiFi-loop hazard) leaves them at bare "7.2.15" and the
  # M= build then bakes that vermagic. Regenerate them explicitly through
  # the filechk path (setlocalversion appends ${LOCALVERSION}).
  make -C /k ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
      LOCALVERSION=-edge-meson64 include/config/kernel.release \
      include/generated/utsrelease.h >/dev/null
  grep -q '7\.2\.15-edge-meson64' /k/include/generated/utsrelease.h \
    || { echo "FATAL: utsrelease.h lacks -edge-meson64 suffix"; exit 1; }
  grep -q "define CONFIG_DEBUG_INFO_BTF_MODULES" /k/include/generated/autoconf.h \
    || { echo "FATAL: autoconf.h lacks BTF_MODULES — does not match board kernel"; exit 1; }
  make -C /k M=/m -j16 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
      LOCALVERSION=-edge-meson64 KBUILD_MODPOST_WARN=1 modules 2>&1 | tail -12
  aarch64-linux-gnu-objcopy --remove-section=.BTF /m/$MOD.ko
  cp /m/$MOD.ko /k/.wake-built.ko
  chmod 644 /k/.wake-built.ko
  # strip root-owned build artifacts from the mounted source dir
  make -C /k M=/m clean >/dev/null 2>&1 || rm -f /m/*.o /m/*.ko /m/*.mod /m/*.mod.c /m/.*.cmd /m/Module.symvers /m/modules.order
' _ "$MOD"

cp "$WT/.wake-built.ko" "$OUT"
rm -f "$WT/.wake-built.ko"
modinfo "$OUT" | grep -E '^(vermagic|name)' || true
# VERMAGIC GUARD: the board kernel is 7.2.15-edge-meson64; a ko whose vermagic
# lacks the suffix can NEVER load there (insmod ENOEXEC/EUCLEAN). Fail loudly.
modinfo -F vermagic "$OUT" | grep -q "7\.2\.15-edge-meson64" \
  || { echo "FATAL: ko vermagic does not match fleet kernel (7.2.15-edge-meson64)"; exit 1; }
md5sum "$OUT"
echo BUILD-OK
