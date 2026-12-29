# Kali NetHunter Pro (Build-Script)

[![Build NetHunter Pro](https://github.com/ben443/nethunter-pro-samsung-qcom/actions/workflows/build-nethunter-pro.yml/badge.svg)](https://github.com/ben443/nethunter-pro-samsung-qcom/actions/workflows/build-nethunter-pro.yml)

<!-- Upstream: https://salsa.debian.org/Mobian-team/mobian-recipes -->

[Kali NetHunter Pro](https://www.kali.org/get-kali/#kali-mobile) _([docs](https://www.kali.org/docs/nethunter-pro/))_ is a Mobile Penetration Testing Platform, based on GNU/Linux _(rather than [Kali NetHunter](https://www.kali.org/get-kali/#kali-mobile) which uses [Android](https://www.kali.org/docs/nethunter/))_.

![Kali NetHunter Pro Logo](./images/kali-nethunterpro-logo-dragon-orange-transparent.png)

A set of [debos](https://github.com/go-debos/debos) recipes for building a
Kali Linux based image for mobile phones<!--, initially targeting Pine64's PinePhone-->.

Pre-built images are available [here](https://www.kali.org/get-kali/#kali-mobile), otherwise you can build it yourself.

The [default user](https://www.kali.org/docs/introduction/default-credentials/) is `kali` with password `1234`.

## Build

To build the image, you need to have `debos` and `bmaptool`. On a Debian-based
system, install these dependencies by typing the following command in a terminal:

```
sudo apt install --no-install-recommends debos bmap-tools xz-utils parted fdisk dosfstools e2fsprogs
```

Note: DNS resolution may break after installing the above packages. To fix this, add a valid DNS resolver (e.g., `1.1.1.1`) to the file `/etc/systemd/resolved.conf` and then `sudo systemctl restart systemd-resolved.service`

If you want to build an image for a Qualcomm-based device (including Samsung `r8q` and `gts8wifi`), additional packages are required:

```
sudo apt install --no-install-recommends android-sdk-libsparse-utils yq mkbootimg device-tree-compiler 7zip squashfs-tools-ng cryptsetup f2fs-tools btrfs-progs
```

Extra packages can be injected into the image with `-P` (comma or space separated):

```sh
./build.sh -t r8q -P "nmap, tcpdump"
```

### Build From Within A Container

`build-in-container.sh` wraps builds inside the helper container defined by [Dockerfile](./Dockerfile) (using Podman or Docker with `/dev/kvm` and loop devices passed through).

- Rootless Podman needs `crun` (`sudo apt install crun`) to pass `/dev/kvm` group permissions into the user namespace.
- By default, `build-in-container.sh` runs `./build-upstream.sh`. Pass `--legacy` (or set `BUILD_SCRIPT=build.sh`) to run `./build.sh` instead.

```sh
# Build with build-upstream.sh (default)
./build-in-container.sh -v r8q -D phosh

# Build with legacy build.sh
./build-in-container.sh --legacy -t r8q -e phosh

# Force Docker or rebuild container image from scratch
CONTAINER=docker ./build-in-container.sh --force -v gts8wifi -D phosh
```

### Alternate upstream build script

`build-upstream.sh` is synced with the official Kali NetHunter Pro
[`build.sh`](https://gitlab.com/kalilinux/nethunter/build-scripts/kali-nethunter-pro/-/blob/main/build.sh)
and extended with this repository's Samsung QCOM targets (`r8q`, `gts8wifi`,
`sm8450`, `sm7325`, `wip`/`qcom-wip`) and default hostname `cerberus`. It provides
upstream options such as selecting a Kali branch, output directory (`-o`/`--output`),
extra packages (`-P`/`--packages`), and reusing an existing rootfs (`-r`/`--rootfs`).
Run `./build-upstream.sh --help` for its full options list.

### Qualcomm targets

- `sc7280`
- `sdm670`
- `sdm845`
- `sm6350`
- `sm8450`
- `r8q` (Samsung Galaxy S20 FE 5G / SM8250) (boots but no wifie)
- `gts8wifi` (Samsung Galaxy Tab S8 Wi-Fi / SM8450) (boots and works perfectly)

Example build command for Galaxy S20 FE 5G:

```
./build.sh -t r8q
```

### SSH access

SSH is installed and enabled in the image. To use key-only authentication, put
your **public** key in `overlays/ssh/authorized_keys` and build with `-s`:

```sh
mkdir -p overlays/ssh
cp ~/.ssh/id_ed25519.pub overlays/ssh/authorized_keys
./build.sh -t r8q -s
```

Use the corresponding `-t` target for another device. The key file is ignored by
Git, so it will not be committed. Do not put a private key in the image or
repository. With the device reachable over the network, connect as the image's
default user (normally `kali`) using `ssh kali@<device-ip>`. The `-s` option
disables SSH password authentication and installs the supplied key. The build
already enables `ssh.service`; no additional SSH service unit is needed.

The GitHub Actions build enables `-s` only when a non-empty
`overlays/ssh/authorized_keys` is present, or a non-empty
`~/.ssh/id_ed25519.pub` is available to copy there. Hosted runners normally have
neither, so the workflow builds without the key-only SSH overlay and does not
generate keys. This does **not** disable SSH: the image retains its default
authentication settings and default user password. Change the password before
exposing the device to a network. Only supply public keys belonging to users
who should have access to the published image.

### Samsung Galaxy S20 FE 5G (r8q / SM8250)

`r8q` is a Qualcomm SM8250 target and follows the repository's qcom build flow.

Build examples:

```sh
./build.sh -t r8q
./build.sh -t r8q -e phosh
./build.sh -t r8q -e lomiri
```

The `r8q` qcom config uses Samsung-style bootimg v2 offsets and generates a separate DTB component. Boot image generation tries `sm8250-samsung-r8q.dtb` first and falls back to `sm8250-samsung-r8s.dtb` for kernels that use mainline naming. The r8q fallback DTB now carries the upstream firmware-framebuffer clock and power-domain settings; it is preferred over the older DTB shipped inside the kernel package. The source DT patch (`devices/qcom/kernel/patches/0001-arm64-dts-qcom-sm8250-samsung-common-r8q-display-fix.patch`) keeps `MDSS_GDSC` powered on, links `fb_panel` (`panel-info`), and marks `dispcc` clocks 0–57 as `protected-clocks`; `devices/qcom/build-kernel-r8q.sh` applies it automatically when missing (disable with `APPLY_DT_PATCHES=0`) and checks the built DTB markers when `dtc` is installed. Since the packaged kernel builds the Qualcomm UFS host and PHY drivers as modules, the r8q initramfs explicitly includes and verifies both before booting its root image from UFS. The image build also regenerates the installed kernel initramfs, and fails rather than silently succeeding if matching r8q kernel, ramdisk, DTB, UFS modules, or boot-image artifacts are missing.

The r8q header metadata matches the supplied Android 11 stock image (`SRPTG02C004`, patch level `2022-04`). The boot-image builder passes `--base 0` explicitly because its calculated offsets already include the configured base. The Linux command line and mainline DTB remain distinct from stock Android. Before flashing, unpack the generated image and compare its load addresses with stock; an unofficial-software warning alone does not diagnose a DTB or verification failure. Header regression checks require Python 3.11+, `jq`, and `mkbootimg`: `python3 -m unittest discover -s tests -p 'test_*.py'`.

This target already builds a Kali Rolling ARM64 userspace from `rootfs.yaml`; there is no Arch tarball in this build to replace. The separate `ben443/r8q-linux` bring-up uses Mu-Silicium UEFI, an EFI-stub kernel with an embedded switch-root initramfs, and a root filesystem directly on `userdata`. Those boot components are not interchangeable with this target's Android bootimg v2 image and `rootimg` loop-mount setup. In particular, the bundled kernel config currently has `CONFIG_DRM_SIMPLEDRM` disabled, so achieving the upstream UEFI framebuffer path also requires rebuilding the kernel with the corresponding r8q bring-up config and using Mu-Silicium; this recipe does not generate or flash those components.

#### Experimental U-Boot path

The [r8q U-Boot port](https://github.com/ben443/u-boot-r8q) provides an [R8Q build workflow](https://github.com/ben443/u-boot-r8q/blob/master/.github/workflows/build-images.yml) and a [boot guide](https://github.com/ben443/u-boot-r8q/blob/master/NETHUNTER_BOOT.md). This is a separate, experimental boot path and is not currently built or integrated by this repository.

Do not treat its `u-boot-r8q-boot.img` or boot instructions as drop-in replacements for this target. The upstream guide describes a standalone ext4 root partition (for example, `/dev/sda1`), whereas this target's boot arguments point initramfs to a rootfs image stored on the `userdata` partition (`rootimg=PARTLABEL=userdata/media/0/data/rootfs.img`) and mount that image through a loop device. Boot arguments, partition discovery, and initramfs behavior must be reconciled and tested on the device before attempting to boot this image with U-Boot. The existing NetHunter `boot.img` build remains the supported path here.

Building with disk encryption support will also require the package `cryptsetup` to be installed
on your host.

Similarly, if you want to use F2FS for the root filesystem (which isn't such a
good idea, as it has been known to cause corruption in the past), you'll need to
install `f2fs-tools` as well.

The build system will cache and re-use it's output files. To create a fresh build
remove `*.tar.gz`, `*.sqfs` and `*.img` before starting the build.

If your system isn't debian-based (or if you choose to install `debos` without
using `apt`, which is a terrible idea), please make sure you also install the
following required packages:
- `debootstrap`
- `qemu-system-x86`
- `qemu-user-static`
- `binfmt-support`
- `squashfs-tools-ng` (only required for generating installer images)

Then simply browse to the `kali-nethunter-pro` folder and execute `./build.sh`.

You can use `./build.sh -d` to use the docker version of `debos`.

### Samsung Galaxy Tab S8 Wi-Fi (gts8wifi / SM8450)

`gts8wifi` is a Qualcomm SM8450 target and follows the repository's qcom build flow.

Build examples:

```sh
./build.sh -t gts8wifi
./build.sh -t gts8wifi -e phosh
./build.sh -t gts8wifi -e plasma-mobile
./build.sh -t gts8wifi -e lomiri
./build.sh -t gts8wifi -e gnome
./build.sh -t gts8wifi -e plasma-desktop
./build.sh -t gts8wifi -e xfce
./build-upstream.sh -v gts8wifi -D lomiri
```

Fedora boot prerequisites and constraints (from `ben443/samsung-gts8-notes`):
- Use TWRP recovery as a recovery/safety environment.
- Prefer MU-Qcom / Project Mu as the secondary bootloader (`boot` replacement) for this device when U-Boot is not a viable option.
- Expect manual partitioning/flashing steps; this repository does not automate repartitioning or per-device flashing.
- Fedora notes currently rely on ext4 rootfs preparation and a matching DTB (`sm8450-galaxy-tab-s8-5g.dtb`) in the Fedora boot path; one referenced source is Robotix22 Project Mu: <https://github.com/Robotix22/MU-Qcom/raw/8e7ebd3973e54ab22d830f1203fed4877176e99f/Platforms/SM8450Pkg/FdtBlob/sm8450-galaxy-tab-s8-5g.dtb>.
- The `gts8wifi` qcom config in this repo defaults to Samsung-style bootimg v4 (`os_version=12.0.0`, `os_patch_level=2025-04`, `bootsize=0x6000000`, `use_uniloader=true`) and appends `clk_ignore_unused pd_ignore_unused` for display/power-domain stability during bring-up.

Rebuilding the `gts8wifi` kernel from an SM8450 mainline Linux source tree (auto-applies the 15 postmarketOS SM-X700 compatibility patches in `devices/qcom/kernel/patches/gts8wifi/` covering bonded DSI/DPU, CSOT NT36523 panel, simpledrm interconnect hold, SM8450 interconnect link symbols, Samsung NT36523 touchscreen firmware, SPMI ADC7 raw readout, MAX77705 battery/charger + SM5440 charger, userspace regulator tolerance, AudioReach MI2S/LPASS LPI runtime PM, Wacom WEZ01 S-Pen, DWC3 suspend-enable, and Parade PS5169 USB-C mux, merges `devices/qcom/kernel/gts8wifi_defconfig`, and stages updated blobs into `devices/qcom/blob/gts8wifi/`):

```sh
KERNEL_SRC=/path/to/linux-sm8450 sh devices/qcom/build-kernel-gts8wifi.sh
```

Flashing workflow (TWRP, experimental and destructive):

1. Build artifacts in this repo:

```sh
./build.sh -t gts8wifi -e phosh
```

2. Prepare host-side files for recovery flashing:
   - TWRP-compatible `parted` binary
   - `boot.img` for `boot` partition (Project Mu / uniLoader path)
   - Fedora `p1` image (ESP, fat32)
   - Fedora `p2` image (boot/ext4)
   - Fedora rootfs ext4 image (for `fedora_p3`)
   - Script from this repo: `devices/qcom/flash-gts8wifi-twrp.sh`

3. Boot tablet to TWRP, connect ADB, and push files:

```sh
adb push devices/qcom/flash-gts8wifi-twrp.sh /external_sd/
adb push <parted-binary> /external_sd/parted
adb push <boot.img> /external_sd/boot.img
adb push <fedora-p1.img> /external_sd/fedora-p1.img
adb push <fedora-p2.img> /external_sd/fedora-p2.img
adb push <fedora-rootfs.ext4> /external_sd/fedora-rootfs.ext4
adb shell chmod +x /external_sd/parted /external_sd/flash-gts8wifi-twrp.sh
```

4. Partition step (replaces existing `userdata`):

```sh
adb shell /external_sd/flash-gts8wifi-twrp.sh --partition-only --confirm-repartition yes
```

5. Reboot back to recovery, then flash partitions:

```sh
adb reboot recovery
adb shell /external_sd/flash-gts8wifi-twrp.sh \
  --flash-only \
  --boot-img /external_sd/boot.img \
  --fedora-p1-img /external_sd/fedora-p1.img \
  --fedora-p2-img /external_sd/fedora-p2.img \
  --rootfs-img /external_sd/fedora-rootfs.ext4
```

6. Reboot system from TWRP.

Notes for the helper script:
- It auto-detects `boot` and `userdata` block devices where possible and defaults to `/dev/block/sda` layout.
- It creates `fedora_p1` (14.0-16.5 GB), `fedora_p2` (16.5-18.0 GB), `fedora_p3` (18.0-40.0 GB), and a smaller `userdata` (40.0-127.0 GB).
- You can override detection with `--disk`, `--boot-part`, or env vars (`DEVICE_DISK`, `BOOT_PART`, `FEDORA_P1_PART`, `FEDORA_P2_PART`, `FEDORA_ROOT_PART`).

Caveats:
- Device support here is build-system integration for qcom/SM8450 artifacts, not a full flashing or hardware enablement workflow.
- If your boot chain requirements differ from current qcom defaults, adjust local boot components accordingly.

Related upstream references:
- [`aaronsb/sm-x800-linux`](https://github.com/aaronsb/sm-x800-linux): useful for Samsung SM8450 boot-chain context (notably uniLoader usage), but this is focused on Tab S8+ (`gts8pwifi`) so partitioning and device-specific hardware notes are not directly interchangeable with `gts8wifi`.
- [`sm8450-mainline`](https://github.com/sm8450-mainline): useful as a broader SM8450 mainline ecosystem reference (DT/device-tree sources, U-Boot/UEFI work, and firmware packaging), and should be treated as upstream context rather than a drop-in configuration for this repository.
- [`postmarketOS wiki-doc (SM8450/SM8475)`](https://github.com/Taaloy/postmarketos-wiki-doc/blob/f651c36cdcaa8aae04f206071f2d4fc6b445b2e7/postmarketos-wiki/html/en/Qualcomm_Snapdragon_8_Gen_1_8%2B_Gen_1_(SM8450_SM8475).html#L5): useful for chipset-level background and device ecosystem context, but not a per-device flashing or boot recipe for this repository.
- [`kreatoo/pmaports` linux-postmarketos-qcom-sm8450](https://github.com/kreatoo/pmaports/tree/f3fe9b23f63d6a06717a5de0bb6932f654d37bac/device/testing/linux-postmarketos-qcom-sm8450) and [`nacht20-de/gts9wifi-fedora`](https://github.com/nacht20-de/gts9wifi-fedora.git): useful for additional SM8450 bring-up patterns, but device trees, partitioning, and firmware assumptions vary by hardware and must be adapted per device.

### Building QEMU image

You can build a QEMU x86_64 image by adding the `-t amd64` flag to `build.sh`

### Running QEMU image

#### From commandline

The resulting files are raw images. You can start qemu like so:

```
qemu-system-x86_64 -drive format=raw,file=<imagefile.img> -enable-kvm \
    -cpu host -vga virtio -m 2048 -smp cores=4 \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
```

UEFI firmware files are available in Debian thanks to the
[OVMF](https://packages.debian.org/sid/all/ovmf/filelist) package.
Comprehensive explanation about firmware files can be found at
[OVMF project's repository](https://github.com/tianocore/edk2/tree/master/OvmfPkg).


It can be useful to be able to SSH into the QEMU image, in order to collect
logs directly from the host system. This can be done lanching qemu like this:

```
qemu-system-x86_64 -drive format=raw,file=<imagefile.img> -enable-kvm \
    -cpu host -vga virtio -m 2048 -smp cores=4 \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
    -nic user,hostfwd=tcp::8888-:22
```

that forwards port 8888 on the host to port 22 on the guest system. Then, connection
from the host system to the guest is as simple as

```
$ ssh kali@localhost -p 8888
$ sftp -P 8888 kali@localhost
```

#### Using virt-manager

You may want to run the image under [virt-manager](https://packages.debian.org/stable/virt-manager)
for easier access to USB redirection and keyboard controls. 

To create a VM for mobian image on x86_64, launch virt-manager, click `New VM` -> 
`Import existing disk image` -> select the raw image and OS version then progress to the 
`Ready to begin installation` page, check `customize configuration before install` then click finish.

Under `Hypervisor Details`, change firmware to `UEFI x86_64: /usr/share/OVMF/OVMF_CODE_4M.fd` then `apply` and `begin installation`, 
the image should now boot up.


#### Convert and resize disk image

You may also want to convert the raw image to [qcow2](https://www.qemu.org/docs/master/system/images.html#disk-image-file-formats) format
and resize it like this:

```
qemu-img convert -f raw -O qcow2 <raw_image.img> <qcow_image.qcow2>
qemu-img resize -f qcow2 <qcow_image.qcow2> +20G
```

## Install

Insert a MicroSD card into your computer, and type the following command:

```
sudo bmaptool copy <image> /dev/<sdcard>
```

or:

```
sudo dd if=<image> of=/dev/<sdcard> bs=1M
```

*Note: Make sure to use your actual SD card device, such as `mmcblk0` instead of
`<sdcard>`.*

**CAUTION: This will format the SD card and erase all its contents!!!**

## Install via Windows

You can use balena etcher to install the image downloaded onto the sd card. Start etcher and select the image file, target (which would be the sd card) and then "Flash".

## Contributing

If you want to help with this project, please have a look at the
[roadmap](https://wiki.debian.org/Teams/Mobian/Roadmap) and
[open issues](https://salsa.debian.org/Mobian-team/mobian-recipes/-/issues).

In case you need more information, feel free to get in touch with the developers
on [#mobian:matrix.org](https://matrix.to/#/#mobian:matrix.org).

# License

This software is licensed under the terms of the GNU General Public License,
version 3.
