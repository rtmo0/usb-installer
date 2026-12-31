# USB Installer

A native macOS app (Swift, no third-party dependencies) that builds one USB drive with several operating systems: any number of bootable ISO files through [Ventoy](https://www.ventoy.net) plus one or more macOS installers, each on its own partition. It can download current and earlier full macOS installers from Apple and updates itself from GitHub Releases.

**Writing erases every partition on the selected drive.** Back up your files first.

## Download

Get `USBInstaller-<version>.dmg` from [Releases](https://github.com/rtmo0/usb-installer/releases/latest). The app is free and not notarized by Apple, so macOS warns the first time. Open the disk image and run its installer script in Terminal; it copies the app to Applications and removes the quarantine flag:

```sh
bash "/Volumes/USB Installer <version>/Install USB Installer.command"
```

By hand instead: drag **USB Installer** to Applications, then run `xattr -dr com.apple.quarantine "/Applications/USB Installer.app"`, or open it once and allow it in **System Settings → Privacy & Security → Open Anyway**. Later versions install themselves through the built-in updater.

To build a release locally: `VERSION=1.0.0 scripts/build.sh && scripts/make-dmg.sh` puts the disk image, `USBInstaller.zip` and their `.sha256` files into `releases/1.0.0/` (not committed).

## Swift app

Requires macOS 14+. Build with Xcode command line tools:

```sh
scripts/build.sh                 # build/USB Installer.app (universal, ad-hoc signed)
open "build/USB Installer.app"
swift test                       # unit tests
```

1. Drop ISO files or `Install macOS *.app` into the window, or click **+**. ISO files in Downloads and installers in Applications are suggested automatically.
2. Click the cloud button to download a full macOS installer. The list shows every version Apple offers for this Mac (`softwareupdate --list-full-installers`), grouped by release.
3. Choose the USB drive, check the layout bar, click **Create Bootable USB** and confirm. macOS asks for an administrator password; the bundled `usb-installer write` job then lays out the drive.

How the drive is built, without QEMU: the app downloads the official Ventoy release (SHA-256 pinned), writes Ventoy's MBR boot code, GRUB core and VTOYEFI partition exactly as `VentoyWorker.sh` does in GPT mode, adds HFS+ partitions after VTOYEFI, formats with `newfs_exfat`/`newfs_hfs`, copies and SHA-256-verifies each ISO, and runs Apple's `createinstallmedia` for each macOS installer.

Command line (inside the bundle at `Contents/MacOS/usb-installer`):

```sh
usb-installer --list                       # eligible USB drives
usb-installer --check disk5 a.iso b.app    # plan only, no writes
usb-installer simulate 8 /tmp/disk.img a.iso   # full ISO flow on a disk image, no root needed
```

Updates: the app checks `github.com/rtmo0/usb-installer/releases/latest` on launch and every 6 hours (toggle in Settings), downloads `USBInstaller.zip`, verifies `USBInstaller.zip.sha256` and the signature, replaces itself and relaunches. Push a `v*` tag to publish a release via `.github/workflows/release.yml`.

The icon is drawn by `scripts/make-icon.swift`.

## Legacy Python version

The original terminal version below still works and is kept until the Swift app has been verified on real hardware.


An interactive macOS terminal app for building a multiboot USB drive. Ventoy handles ISO files. Each macOS installer gets a separate bootable volume.

**Writing erases every partition on the selected drive.** Back up your files first. The layout has been tested in QEMU. Physical USB writes and booting on real computers have not been verified.

## Requirements

Use macOS with Python 3.9+ at `/usr/bin/python3` from Command Line Tools. Building the disk also requires `qemu-system-x86_64` in a standard Homebrew location. No pip packages are needed. Check your environment before preparing a drive.

```sh
/usr/bin/python3 --version
command -v qemu-system-x86_64
```

If Python is missing, install the Apple Command Line Tools with `xcode-select --install`. If you already use Homebrew, `brew install qemu` provides the emulator. Only the build and simulation need QEMU.

## Quick start

If you already cloned the project, open its directory and run `git pull --ff-only` to update it. Otherwise run the following commands.

```sh
git clone https://github.com/rtmo0/usb-installer.git
cd usb-installer
```

Put local files in the folders next to `usb-installer.sh` before launching the app. Git ignores their contents.

| Folder | What to put there |
| --- | --- |
| [iso/](iso/) | Windows, Ubuntu, Fedora and other bootable ISO files |
| [macos/](macos/) | Full Apple installer apps such as `Install macOS Tahoe.app` |

Connect the destination USB drive. Start with a read-only check of the destination.

```sh
sh usb-installer.sh --list
sh usb-installer.sh --check
```

1. **Choose images.** Downloads and Applications are also scanned. Project files appear with their folder prefix. Use ↑/↓ to move, Space to toggle an image and Enter to continue. Alternatively, type the numbers you want, separated by spaces, then press Enter. Check the rows marked `[x]`. Press Enter again to continue.
2. **Choose a USB drive.** Check its model, capacity and volume names. Use ↑/↓ and Enter or type the number on the left. Only writable, removable, physical USB drives with 512-byte sectors up to 2 TiB are eligible. Keep all source files on your internal drive.
3. **Review the plan.** Check the partition sizes and remaining space. The `--check` command stops here. It can download files you request to your Mac.

To write, run `sh usb-installer.sh` without `--check` and select the images and drive again. Wait for Ventoy preparation. Check the drive name and capacity. Type `yes` to erase and write, or `no` or `q` to cancel. Empty Enter repeats the question without losing the prepared layout. Run as your normal user. The app asks for administrator privileges after confirmation. Terminal needs access to removable volumes. Wait for ejection before unplugging the drive.

## Example: Windows, Linux and macOS

Your numbers depend on the files found. In this example, type `1 2 3 4` and press Enter. The picker shows which files were added.

```text
Step 1 of 3  /  Choose images
  #    Selected    Size     Image
  1      [x]     2.72 GiB   iso/Fedora.iso
  2      [x]     8.43 GiB   iso/Windows11.iso
  3      [x]     2.73 GiB   iso/Ubuntu-Server.iso
  4      [x]        macOS   macos/Install macOS 27 Golden Gate.app

  4 selected. Type numbers separated by spaces to add images.
  Press Enter to choose a USB drive.
```

Use the arrow keys to reach the download and local file actions below the images. Apple limits downloads by Mac model. For releases marked **Local installer required**, use P to add a full installer app or put it in `macos/` before starting.

Select Golden Gate, Tahoe or Sequoia directly in the image list. When a full local installer is missing, confirming a Download row fetches the latest release Apple offers for this Mac. Use `T` for a specific Tahoe release. Otherwise press Enter on the empty prompt. At the drive screen, enter the **row number** next to your USB drive. An example with a single drive looks like this.

```text
Step 2 of 3  /  Choose a USB drive
   1  disk5  SanDisk 3.2Gen1  61.50 GB  [NO NAME]
```

Choose `1` for that example. The review shows each ISO size, the reserved space for each Mac installer and estimated free space. If the check succeeds, run the following command for the actual write.

```sh
sh usb-installer.sh
```

The check does not save selections. Select the same files again or pass explicit file paths to both commands. The following example skips the image menu but still asks for the target drive and confirmation before writing.

```sh
sh usb-installer.sh --check iso/Fedora.iso iso/Windows11.iso iso/Ubuntu-Server.iso
sh usb-installer.sh iso/Fedora.iso iso/Windows11.iso iso/Ubuntu-Server.iso
```

## Image selection

| Key | Action |
| --- | --- |
| ↑ / ↓ | Move the highlight in terminal menus |
| Space | Toggle the highlighted image |
| T | List Tahoe (26.x) downloads offered by Apple for this Mac |
| Numbers | Add one or more images. Repeated numbers keep the same selection. |
| Enter on an empty line | Continue with the checked images |
| P | Add a local ISO or macOS .app by full path |
| U | Download an ISO using a direct HTTPS link ending in .iso and the publisher’s SHA-256 |
| M | Browse Golden Gate, Tahoe, Sequoia, Sonoma and Ventura, or open the full Apple catalog |
| R | Remove selected images by number |
| Q | Quit |

## Command line

```sh
./usb-installer.sh --list
./usb-installer.sh --check ~/Downloads/*.iso
./usb-installer.sh --simulate 64 ~/Downloads/Fedora*.iso
./usb-installer.sh --check --disk disk5 --mac-gib 22 '/Applications/Install macOS Tahoe.app'
```

Use a drive ID from `--list`. File arguments skip the image picker. Simulation creates and validates a temporary Ventoy layout in GiB. It skips USB access, ISO copying and createinstallmedia.

## Verification and storage

- The app checks ISO/UDF signatures and compares the SHA-256 of copies against the originals. Verify local images against publisher checksums before use. HTTPS downloads require a matching SHA-256.
- Apple installers use softwareupdate and an Apple-signed createinstallmedia. Before preparing the drive, the app checks for a nonempty SharedSupport.dmg or InstallESD.dmg in Contents/SharedSupport. A successful softwareupdate message alone does not guarantee a complete installer. Each macOS volume reserves at least 21 GiB by default, allowing roughly 3 GiB above the app size. Use `--mac-gib` to increase the allocation if needed.
- The app looks for [Ventoy LiveCD 1.1.19](https://github.com/ventoy/Ventoy/releases/tag/v1.1.19) in Downloads or fetches it from GitHub and verifies its SHA-256. Downloaded ISO files are cached under `~/Library/Caches/usb-installer`.
- QEMU runs offline on a sparse temporary image. Use a filesystem that supports sparse files, such as APFS. The app validates both GPT copies before prompting for confirmation. It writes the allocated image extents, checks partition sizes, copies and verifies ISOs and runs createinstallmedia.
- Select a macOS volume in Mac startup options. Use Ventoy for Windows and Linux on compatible hardware. An x86-64 ISO does not become compatible with Apple Silicon by copying it from a Mac.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| The picker comes back after entering numbers | Check the selected rows, then press Enter on a blank line. |
| A file is missing | Place it directly in the appropriate directory and restart, or press P and paste its full path. The app does not search nested folders. |
| No compatible USB drives | Run `diskutil list external physical` and compare with `sh usb-installer.sh --list`. External SSDs that report themselves as fixed disks are excluded. |
| Not enough space | Restart with fewer images or use a larger drive. A nominal 64 GB drive is smaller than 64 GiB. |
| SHA-256 mismatch | Stop and verify the link and checksum with the publisher. Replace the damaged local file if one is identified. |
| Operation not permitted | Check Terminal’s removable-volume permission in macOS Privacy & Security, restart Terminal and recheck the drive. |
| The write stopped after confirmation | Assume the USB is incomplete. Check the drive identity and the reported error before starting over. A new write will erase it again. |

## Tests

```sh
python3 -B -m unittest -v
USB_QEMU_TEST=1 python3 -B -m unittest -v
```

The second command includes the real Ventoy LiveCD test on a temporary disk image. Neither command writes to a physical USB drive.
