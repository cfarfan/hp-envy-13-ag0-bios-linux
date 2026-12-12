# Updating the BIOS of an HP ENVY x360 13-ag0xxx from Linux

HP ships BIOS updates for this laptop only as a Windows installer (a "SoftPaq").
fwupd/LVFS has no BIOS releases for it. This repo shows how to get the BIOS image
out of HP's official SoftPaq on Linux and flash it with HP's own UEFI tool, with no Windows needed.

**This repo contains no HP firmware.** You download the SoftPaq from HP yourself.
The script extracts it locally, and `SHA256SUMS` lets you check that your download and
extraction match a known-good result.

Tested once on a board 8496 laptop: F.47 → F.51, booted fine afterwards.

## Applies to

| Item | Value |
|---|---|
| Model | HP ENVY x360 Convertible 13-ag0xxx (AMD Ryzen 2000-series) |
| Board IDs | `8496`, `8497` (check yours: `cat /sys/class/dmi/id/board_name`) |
| SoftPaq | `sp142212.exe`, "HP Notebook System BIOS Update (AMD Processors)", BIOS **F.51** |
| SoftPaq sha256 | `cdfcc4f3e9dfad769c2f73cb52f66785bfeb764781bfa44605366d2e3d8b2c0d` |

Current version: `cat /sys/class/dmi/id/bios_version`

## ⚠️ Read first

- Flashing firmware can brick your laptop. You do this at your own risk.
- Only flash the image whose board ID matches **your** board. The script picks it for you.
- Keep the charger connected and don't interrupt the flash.
- HP BIOS updates may block downgrading to older versions.
- Only use a SoftPaq downloaded from `support.hp.com` or `ftp.hp.com`. The script warns
  you if the file's hash is unknown.
- After updating, check your BIOS settings (Esc → F10). An update can reset them.

## 1. Download the SoftPaq

On support.hp.com, search for "HP ENVY x360 13-ag0000", then open Software & Drivers → BIOS.
Download `sp142212.exe` (or the current version) and check its hash:

```bash
sha256sum sp142212.exe
```

## 2. Extract

Requirements (Arch): `sudo pacman -S 7zip python git`

```bash
./extract.sh ~/Downloads/sp142212.exe ./out
```

What it does:

1. Unpacks the SoftPaq (a CAB archive) to get the inner package `08497F51.exe`.
2. Splits that into HP's Windows flashing GUI and the **AMI UCP** firmware container.
3. Unpacks the container with [BIOSUtilities](https://github.com/platomav/BIOSUtilities)
   (AMI UCP extractor, pinned commit). Its parts are EFI-compressed. BIOSUtilities normally
   uses EDK2's `TianoCompress` for that, which most distros don't package, so the script
   uses the same decompressor from the [`uefi-firmware`](https://pypi.org/project/uefi-firmware/) Python package.
4. Reads each BIOS image's embedded `$BIDxxxxx` tag to find which board it belongs to.
5. If you run it on the laptop itself, it puts your board's files in `out/usb/`.
6. Checks the extracted files against `SHA256SUMS`.

Everything (tools, venv, output) stays inside the output folder. Nothing is installed
system-wide, and nothing is flashed.

BIOS-related contents of the F.51 SoftPaq:

| File | What it is |
|---|---|
| `BIOS_00.bin` + `.sig` | BIOS F.51 for board **08496** |
| `BIOS_01.bin` + `.sig` | BIOS F.51 for board **08497** |
| `HP/HPPackage/HP_UEFI_FILES/HPBU_*/` | HP's UEFI flashing tool `HpBiosUpdate.efi` and its signatures |

## 3. Prepare a USB stick

Any FAT32 stick works, and existing files can stay. Copy the `HP` folder from `out/usb/` to
the root of the stick:

```
HP/BIOS/New/0BBBB.bin + .sig        (BBBB = your board ID, e.g. 08496)
HP/BIOS/Current/0BBBB.bin + .sig
HP/BIOSUpdate/HpBiosUpdate.efi ...  (HP's UEFI flashing tool and its signatures)
```

```bash
cp -r out/usb/HP /run/media/$USER/<stick>/ && sync
```

## 4. Flash

**Win+B did not work on this model** (it booted straight into Linux). What worked:

1. Shut down with the stick inserted and the charger connected.
2. Press power and tap **Esc** until the Startup Menu appears.
3. Press **F9** (Boot Device Options) and choose **Boot From EFI File**.
4. Select the USB stick, then `HP` → `BIOSUpdate` → `HpBiosUpdate.efi`.
5. Let it finish. It finds `HP/BIOS/New/0BBBB.bin` by itself and may restart a few times.
6. Back in Linux: `cat /sys/class/dmi/id/bios_version`

The tool also rewrites `HP/BIOS/Current/` on the stick with the image it flashed, so the
stick works as a recovery copy afterwards.

## Hashes

`SHA256SUMS` contains the hash of the original SoftPaq and of the extracted BIOS images and signatures.
`extract.sh` checks against it automatically.

## Credits

- [platomav/BIOSUtilities](https://github.com/platomav/BIOSUtilities): AMI UCP extractor
- [uefi-firmware](https://github.com/theopolis/uefi-firmware-parser): EFI/Tiano decompression

HP, ENVY and the firmware are HP Inc.'s. This project is not affiliated with HP.

## License

The script and documentation in this repo are under the [MIT License](LICENSE).
This does not cover HP's firmware, which is not included here.
