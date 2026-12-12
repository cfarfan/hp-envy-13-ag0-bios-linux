#!/usr/bin/env bash
# Extract the HP ENVY x360 13-ag0xxx BIOS image from HP's official SoftPaq on Linux,
# pick the image for this machine's board, and stage the files for a USB stick.
#
# Usage: ./extract.sh /path/to/sp142212.exe [output-dir]
#
# Needs: 7z (7zip), python3 (with venv), git, sha256sum.
# Writes only inside output-dir (default: ./out). Never flashes anything.

set -euo pipefail

# Pinned third-party tools, so results are reproducible.
BIOSUTILITIES_URL="https://github.com/platomav/BIOSUtilities.git"
BIOSUTILITIES_COMMIT="f799425af93264b62a2f3c3cc5bbabf8a2226114"
UEFI_FIRMWARE_VERSION="1.17"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die()  { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[[ $# -ge 1 ]] || die "usage: $0 /path/to/spXXXXXX.exe [output-dir]"
SOFTPAQ="$(realpath "$1")"
OUT="$(realpath -m "${2:-./out}")"
[[ -f "$SOFTPAQ" ]] || die "SoftPaq not found: $SOFTPAQ"

for cmd in 7z python3 git sha256sum; do
  command -v "$cmd" >/dev/null || die "'$cmd' is required (Arch: pacman -S 7zip python git)"
done

[[ -e "$OUT" && -n "$(ls -A "$OUT" 2>/dev/null)" ]] && die "output dir is not empty: $OUT"
mkdir -p "$OUT"/{softpaq,split,firmware,tools}

# 1. Verify the SoftPaq against the known hash of HP's original file.
SP_HASH="$(sha256sum "$SOFTPAQ" | cut -d' ' -f1)"
if grep -q "^$SP_HASH  $(basename "$SOFTPAQ")$" "$REPO_DIR/SHA256SUMS" 2>/dev/null; then
  info "SoftPaq hash matches SHA256SUMS ($(basename "$SOFTPAQ"))"
else
  echo "WARNING: $(basename "$SOFTPAQ") is not in SHA256SUMS (sha256 $SP_HASH)."
  echo "         Only continue if you downloaded it from support.hp.com or ftp.hp.com."
  read -r -p "Continue anyway? [y/N] " ans
  [[ "$ans" == [yY] ]] || exit 1
fi

# 2. SoftPaq (self-extracting CAB) -> inner package 0BBBBFVV.exe
info "Unpacking SoftPaq"
7z x -y -o"$OUT/softpaq" "$SOFTPAQ" >/dev/null
INNER="$(find "$OUT/softpaq" -maxdepth 1 -iname '0*.exe' | head -1)"
[[ -n "$INNER" ]] || die "no inner 0XXXXFXX.exe package found in SoftPaq"
info "Inner package: $(basename "$INNER")"

# 3. Inner package = HP flashing GUI + appended AMI UCP payload (@UAF). Split them.
7z x -y -t# -o"$OUT/split" "$INNER" >/dev/null
PAYLOAD=""
for f in "$OUT"/split/*; do
  [[ "$(head -c 4 "$f" | tr -d '\0')" == "@UAF" ]] && PAYLOAD="$f" && break
done
[[ -n "$PAYLOAD" ]] || die "AMI UCP (@UAF) payload not found in $(basename "$INNER")"

# 4. Tools: BIOSUtilities (pinned) + uefi-firmware for EFI/Tiano decompression.
info "Fetching BIOSUtilities @ ${BIOSUTILITIES_COMMIT:0:7}"
git -c advice.detachedHead=false clone -q "$BIOSUTILITIES_URL" "$OUT/tools/BIOSUtilities"
git -C "$OUT/tools/BIOSUtilities" checkout -q "$BIOSUTILITIES_COMMIT"

info "Creating Python venv"
python3 -m venv "$OUT/tools/venv"
"$OUT/tools/venv/bin/pip" install -q --disable-pip-version-check \
  -r "$OUT/tools/BIOSUtilities/requirements.txt" "uefi-firmware==$UEFI_FIRMWARE_VERSION"

# BIOSUtilities calls an external "TianoCompress" binary (EDK2 BaseTools, not packaged
# on most distros). This stand-in does the same decompression via uefi-firmware.
mkdir -p "$OUT/tools/bin"
cat > "$OUT/tools/tiano_decompress.py" <<'PY'
# Decompress-only stand-in for EDK2 TianoCompress: -d IN -o OUT [--uefi|--tiano]
import sys
from uefi_firmware import efi_compressor
a = sys.argv[1:]
src, dst = a[a.index('-d') + 1], a[a.index('-o') + 1]
data = open(src, 'rb').read()
fn = efi_compressor.TianoDecompress if '--tiano' in a else efi_compressor.EfiDecompress
open(dst, 'wb').write(bytes(fn(data, len(data))))
PY
cat > "$OUT/tools/bin/TianoCompress" <<SH
#!/usr/bin/env bash
exec "$OUT/tools/venv/bin/python" -I "$OUT/tools/tiano_decompress.py" "\$@"
SH
chmod +x "$OUT/tools/bin/TianoCompress"

# 5. Extract the UCP payload.
info "Extracting AMI UCP payload"
(
  cd "$OUT"
  PATH="$OUT/tools/bin:$PATH" "$OUT/tools/venv/bin/python" -I - "$OUT/tools/BIOSUtilities" "$PAYLOAD" "$OUT/firmware" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from biosutilities.ami_ucp_extract import AmiUcpExtract
u = AmiUcpExtract(input_object=sys.argv[2], extract_path=sys.argv[3], checksum=True)
if not (u.check_format() and u.parse_format()):
    sys.exit("extraction failed")
PY
) > "$OUT/extract.log" 2>&1 || die "extraction failed, see $OUT/extract.log"
grep -qiE "error|invalid|traceback" "$OUT/extract.log" && die "extractor reported errors, see $OUT/extract.log"

# 6. Map each BIOS image to its board ID via the embedded "\$BIDxxxxx" tag.
info "BIOS images found:"
declare -A BOARD_FILE
for bin in "$OUT"/firmware/BIOS_*.bin; do
  bid="$(grep -aoE '\$BID[0-9]{5}' "$bin" | head -1 | cut -c5-)"
  ver="$(grep -aoE 'F\.[0-9]{2}' "$bin" | sort | uniq -c | sort -rn | head -1 | awk '{print $2}')"
  printf '    %-14s board %s  version %s\n' "$(basename "$bin")" "${bid:-?????}" "${ver:-?}"
  [[ -n "$bid" ]] && BOARD_FILE[$bid]="$bin"
done

# 7. Stage the USB layout for this machine's board (if run on the target laptop).
MY_BOARD="$(cat /sys/class/dmi/id/board_name 2>/dev/null || true)"
if [[ "$MY_BOARD" =~ ^[0-9]{1,5}$ ]]; then
  MY_BID="$(printf '%05d' "$((10#$MY_BOARD))")"
  if [[ -n "${BOARD_FILE[$MY_BID]:-}" ]]; then
    src="${BOARD_FILE[$MY_BID]}"
    for d in New Current; do
      mkdir -p "$OUT/usb/HP/BIOS/$d"
      cp "$src" "$OUT/usb/HP/BIOS/$d/$MY_BID.bin"
      cp "${src%.bin}.sig" "$OUT/usb/HP/BIOS/$d/$MY_BID.sig"
    done
    mkdir -p "$OUT/usb/HP/BIOSUpdate"
    cp "$OUT"/firmware/HP/HPPackage/HP_UEFI_FILES/HPBU_*/* "$OUT/usb/HP/BIOSUpdate/"
    info "This machine is board $MY_BID -> $(basename "$src")"
    info "USB layout staged in $OUT/usb/ (copy its HP folder to the root of a FAT32 stick)"
  else
    echo "NOTE: this machine's board ($MY_BOARD) is not in this SoftPaq. Do not flash it here."
  fi
fi

# 8. Compare extracted files with the published hashes.
info "Checking extracted files against SHA256SUMS"
(
  cd "$OUT/firmware"
  grep -E '  BIOS_0[0-9]\.(bin|sig)$' "$REPO_DIR/SHA256SUMS" | sha256sum -c -
) || echo "WARNING: some extracted files do not match SHA256SUMS (different SoftPaq version?)"

info "Done. Read README.md before flashing."
