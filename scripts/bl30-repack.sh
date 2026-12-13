#!/usr/bin/env bash
# bl30-repack.sh — patched BL30 bin -> encrypted -> FIP -> boot0 image, with
# full round-trip verification. HOST-SIDE ONLY; output must NEVER be written to
# a board without explicit user approval (NEW SCOPE boot-chain surgery).
#
# Usage: bl30-repack.sh <patched-bl30.bin> <out-boot0.bin>
# Requires: gxlimg build, factory entry dir, factory boot0 (paths below).
# Verification gates (all must pass, script exits nonzero otherwise):
#   1. enc size == 30208 (original bl30.enc size)
#   2. fip size == 237568 (original fip size)
#   3. re-extracted bl2/bl301/bl31/bl33 byte-IDENTICAL to factory
#   4. re-extracted bl30.enc decrypts back to md5 == input patched bin
#   5. boot0 @AML magic present at 0x210 (gxlimg pure-FIP -> dd bs=512 seek=1)
set -euo pipefail
IN="$1"; OUT="$2"
GXLIMG=/home/qvy/build/cache/sources/gxlimg/gxlimg
FAC=/home/qvy/re-blobs/gxl-bl30/factory-entries   # factory FIP entries (persistent copy)
BOOT0=/home/qvy/build/cache/sources/amlogic-fip-blobs/q96x-rouge/backup_boot0.bin
W=$(mktemp -d /tmp/bl30repack.XXXXXX); trap 'rm -rf "$W"' EXIT
md5() { md5sum "$1" | cut -d' ' -f1; }

"$GXLIMG" -t bl3x -c "$IN" "$W/bl30-p.enc"
[ "$(stat -c%s "$W/bl30-p.enc")" -eq 30208 ] || { echo "FAIL: enc size"; exit 1; }
"$GXLIMG" -t fip --bl2 "$FAC/bl2.sign" --bl30 "$W/bl30-p.enc" \
    --bl301 "$FAC/bl301.enc" --bl31 "$FAC/bl31.enc" --bl33 "$FAC/bl33.enc" \
    "$W/fip.bin"
[ "$(stat -c%s "$W/fip.bin")" -eq 237568 ] || { echo "FAIL: fip size"; exit 1; }

# boot0 = factory boot0 with FIP overwritten at block 1 (pure-FIP offset)
cp "$BOOT0" "$OUT"
dd if="$W/fip.bin" of="$OUT" bs=512 seek=1 conv=notrunc status=none
magic=$(hexdump -C -s 0x210 -n 4 "$OUT" | head -1)
case "$magic" in *"40 41 4d 4c"*) ;; *) echo "FAIL: @AML not at 0x210"; exit 1;; esac

# gates 3+4: re-extract the FIP and compare everything; boot0 payload is
# byte-verified against the same fip.bin (gxlimg -e wants FIP at offset 0,
# so extract fip.bin directly and dd-verify the boot0 copy separately)
mkdir -p "$W/x"
"$GXLIMG" -t bl3x -e "$W/fip.bin" "$W/x" >/dev/null
dd if="$OUT" bs=512 skip=1 count=464 of="$W/boot0-fip.bin" status=none
cmp -s "$W/fip.bin" "$W/boot0-fip.bin" || { echo "FAIL: boot0 FIP payload != fip.bin"; exit 1; }
for e in bl2.sign bl301.enc bl31.enc bl33.enc; do
    cmp -s "$FAC/$e" "$W/x/$e" || { echo "FAIL: re-extracted $e differs from factory"; exit 1; }
done
"$GXLIMG" -t bl3x -d "$W/x/bl30.enc" "$W/rt.bin"
[ "$(md5 "$W/rt.bin")" = "$(md5 "$IN")" ] || { echo "FAIL: bl30 decrypt round-trip md5 mismatch"; exit 1; }

echo "OK: $OUT  fip-md5 $(md5 "$W/fip.bin")  boot0-md5 $(md5 "$OUT")"
