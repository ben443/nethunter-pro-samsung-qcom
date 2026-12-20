import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import tempfile
import tomllib
import unittest


ROOT = Path(__file__).resolve().parents[1]
BLOB_DIR = ROOT / "devices/qcom/blob/gts8wifi"
INSTALL_SCRIPT = ROOT / "devices/qcom/install-kernel-gts8wifi.sh"


class Gts8WifiBlobTests(unittest.TestCase):
    def test_gts8wifi_config_uses_blob_dtb(self):
        config = tomllib.loads(
            (ROOT / "devices/qcom/configs/gts8wifi.toml").read_text()
        )
        self.assertEqual(config["chipset"], "sm8450")
        self.assertEqual(config["bootimg"]["version"], 4)
        self.assertEqual(
            config["device"][0]["dtb"], "qcom/sm8450-samsung-gts8wifi.dtb"
        )
        self.assertTrue((BLOB_DIR / "sm8450-samsung-gts8wifi.dtb").is_file())

        script = (ROOT / "devices/qcom/bootloader.sh").read_text()
        function = script.split("bootimg_offsets() {", 1)[1].split("\n}\n", 1)[0]
        result = subprocess.run(
            [
                "sh",
                "-c",
                "bootimg_offsets() {"
                + function
                + '\n}\nbootimg_offsets "$1"',
                "test",
                json.dumps(config["bootimg"]),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        args = shlex.split(result.stdout)
        self.assertIn("--header_version", args)
        self.assertEqual(args[args.index("--header_version") + 1], "4")
        self.assertEqual(args[args.index("--os_version") + 1], "12.0.0")
        self.assertEqual(args[args.index("--os_patch_level") + 1], "2025-04")
        # Header v4 omits legacy v0-v2 load-address and boot-partition DTB flags
        for legacy in ("--base", "--kernel_offset", "--ramdisk_offset", "--second_offset", "--tags_offset", "--dtb_offset"):
            self.assertNotIn(legacy, args)
        self.assertEqual(config["bootimg"]["bootsize"], 0x6000000)
        self.assertTrue(config["device"][0]["use_uniloader"])
        self.assertFalse(config["device"][0]["append_dtb_to_kernel"])

        append = config["device"][0]["append"]
        self.assertIn("arm-smmu.disable_bypass=0", append)
        self.assertIn("console=tty0", append)
        self.assertIn("root=/dev/sda38", append)
        self.assertIn("rootwait", append)
        self.assertIn("plymouth.enable=0", append)
        self.assertIn("usbcore.autosuspend=-1", append)
        self.assertIn("modprobe.blacklist=", append)
        for mod in ("qcrypto", "qcom_rng", "qcom_stats", "fastrpc", "snd_soc_lpass_wsa_macro"):
            self.assertIn(mod, append)

    def test_gts8wifi_defconfig_optimized_for_sm8450(self):
        defconfig = (ROOT / "devices/qcom/kernel/gts8wifi_defconfig").read_text()
        for required in (
            "CONFIG_ARCH_QCOM=y",
            "CONFIG_PINCTRL_SM8450=y",
            "CONFIG_INTERCONNECT_QCOM_SM8450=y",
            "CONFIG_DRM_PANEL_NOVATEK_NT36523=y",
            "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS=y",
            "CONFIG_SCSI_UFS_QCOM=y",
            "CONFIG_USB_CONFIGFS_F_HID=y",
            "CONFIG_ATH11K_PCI=m",
            "# CONFIG_CRYPTO_DEV_QCE is not set",
            "# CONFIG_HW_RANDOM_QCOM is not set",
            "# CONFIG_ARM_SMMU_DISABLE_BYPASS_BY_DEFAULT is not set",
        ):
            self.assertIn(required, defconfig)

    def test_gts8wifi_overlays_blacklist_and_touchscreen(self):
        overlay = ROOT / "devices/qcom/overlays/gts8wifi"
        blacklist = (overlay / "etc/modprobe.d/gts8wifi-blacklist.conf").read_text()
        for mod in ("qcrypto", "qcom_rng", "qcom_stats", "fastrpc", "snd_soc_lpass_wsa_macro"):
            self.assertIn(f"blacklist {mod}", blacklist)
            self.assertIn(f"install {mod} /bin/false", blacklist)
        modules_load = (overlay / "etc/modules-load.d/gts8wifi.conf").read_text()
        self.assertIn("novatek_nvt_ts", modules_load)
        initramfs_conf = (overlay / "etc/initramfs-tools/conf.d/gts8wifi.conf").read_text()
        self.assertIn("COMPRESS=gzip", initramfs_conf)
        for svc in ("emergency.service.d", "rescue.service.d"):
            conf = (overlay / f"etc/systemd/system/{svc}/force-sulogin.conf").read_text()
            self.assertIn("SYSTEMD_SULOGIN_FORCE=1", conf)

        phosh_renderer = (
            overlay / "etc/systemd/system/phosh.service.d/20-gts8wifi-renderer.conf"
        ).read_text()
        for expected in (
            "WLR_RENDERER=pixman",
            "WLR_NO_HARDWARE_CURSORS=1",
            "LIBGL_ALWAYS_SOFTWARE=1",
            "GSK_RENDERER=cairo",
        ):
            self.assertIn(expected, phosh_renderer)

        user_env = (overlay / "etc/environment.d/60-gts8wifi-renderer.conf").read_text()
        self.assertIn("LIBGL_ALWAYS_SOFTWARE=1", user_env)
        self.assertIn("GSK_RENDERER=cairo", user_env)

    def test_install_kernel_gts8wifi_extracts_and_injects(self):
        expected_version = (BLOB_DIR / "kernel.release").read_text().strip()
        self.assertTrue(expected_version)

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            target_root = tmp / "rootfs"
            fake_bin = tmp / "bin"
            fake_bin.mkdir()

            # Simulate Debian/Kali usrmerge rootfs layout (/lib -> usr/lib)
            (target_root / "usr/lib/modules").mkdir(parents=True)
            (target_root / "boot").mkdir(parents=True)
            (target_root / "etc/initramfs-tools/conf.d").mkdir(parents=True)
            (target_root / "lib").symlink_to("usr/lib")

            # Existing resume config to verify backup & restore
            resume_conf = target_root / "etc/initramfs-tools/conf.d/resume"
            resume_conf.write_text("RESUME=UUID=orig\n")

            # Stage blobs into target_root/srv/gts8wifi-blob just like debos overlay
            staged_blob = target_root / "srv/gts8wifi-blob"
            shutil.copytree(BLOB_DIR, staged_blob)

            # Stub update-initramfs and depmod so we can run unprivileged in tests
            log_file = tmp / "invocations.log"
            stub_initramfs = fake_bin / "update-initramfs"
            stub_initramfs.write_text(
                "#!/bin/sh\n"
                "set -eu\n"
                f'echo "update-initramfs $*" >> "{log_file}"\n'
                f'grep -qx "RESUME=none" "{resume_conf}"\n'
                'ver=""\n'
                'while [ $# -gt 0 ]; do\n'
                '  if [ "$1" = "-k" ]; then ver="$2"; shift 2; else shift; fi\n'
                "done\n"
                f'printf "fake-initrd-%s\\n" "$ver" > "{target_root}/boot/initrd.img-$ver"\n'
            )
            stub_initramfs.chmod(stub_initramfs.stat().st_mode | stat.S_IXUSR)

            stub_depmod = fake_bin / "depmod"
            stub_depmod.write_text(
                "#!/bin/sh\n"
                "set -eu\n"
                f'echo "depmod $*" >> "{log_file}"\n'
            )
            stub_depmod.chmod(stub_depmod.stat().st_mode | stat.S_IXUSR)

            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["GTS8WIFI_TARGET_ROOT"] = str(target_root)

            subprocess.run(
                ["sh", str(INSTALL_SCRIPT)],
                check=True,
                env=env,
            )

            # 1. Extracted ARM64 kernel Image installed in both standard locations
            raw_image = (
                target_root / f"usr/lib/linux-image-{expected_version}/Image"
            )
            boot_vmlinuz = target_root / f"boot/vmlinuz-{expected_version}"
            self.assertTrue(raw_image.is_file())
            self.assertTrue(boot_vmlinuz.is_file())
            self.assertGreater(raw_image.stat().st_size, 10_000_000)
            self.assertEqual(
                raw_image.stat().st_size, boot_vmlinuz.stat().st_size
            )
            # ARM64 Linux kernel Image magic ("ARM\x64") at offset 0x38
            with raw_image.open("rb") as fh:
                fh.seek(0x38)
                self.assertEqual(fh.read(4), b"ARM\x64")
            self.assertEqual(
                os.readlink(target_root / "vmlinuz"),
                f"boot/vmlinuz-{expected_version}",
            )

            # 2. DTB installed in versioned and fallback qcom paths
            expected_dtb = (BLOB_DIR / "sm8450-samsung-gts8wifi.dtb").read_bytes()
            versioned_dtb = (
                target_root
                / f"usr/lib/linux-image-{expected_version}/qcom/sm8450-samsung-gts8wifi.dtb"
            )
            fallback_dtb = (
                target_root
                / "usr/lib/linux-image-qcom/qcom/sm8450-samsung-gts8wifi.dtb"
            )
            self.assertEqual(versioned_dtb.read_bytes(), expected_dtb)
            self.assertEqual(fallback_dtb.read_bytes(), expected_dtb)

            # 3. Modules injected into rootfs while preserving /lib -> usr/lib symlink
            self.assertTrue((target_root / "lib").is_symlink())
            self.assertEqual(os.readlink(target_root / "lib"), "usr/lib")
            mod_dir = target_root / f"usr/lib/modules/{expected_version}"
            self.assertTrue((mod_dir / "modules.dep").is_file())
            self.assertTrue((mod_dir / "modules.builtin").is_file())
            self.assertTrue(
                (mod_dir / "kernel/drivers/block/zram/zram.ko").is_file()
            )
            self.assertTrue(
                (mod_dir / "kernel/drivers/input/touchscreen/novatek-nvt-ts.ko").is_file()
            )
            self.assertTrue(
                (target_root / f"lib/modules/{expected_version}/modules.dep").is_file()
            )

            # 4. depmod and update-initramfs invoked, resume config restored
            invocations = log_file.read_text().splitlines()
            self.assertIn(f"depmod -b {target_root} -a {expected_version}", invocations)
            self.assertIn(f"update-initramfs -c -k {expected_version}", invocations)
            self.assertEqual(resume_conf.read_text(), "RESUME=UUID=orig\n")
            self.assertTrue(
                (target_root / f"boot/initrd.img-{expected_version}").is_file()
            )
            self.assertEqual(
                os.readlink(target_root / "initrd.img"),
                f"boot/initrd.img-{expected_version}",
            )

            # 5. Staging blob directory removed after installation
            self.assertFalse(staged_blob.exists())

    def test_rootfs_and_boot_compatibility_fixes(self):
        build_sh = (ROOT / "build.sh").read_text()
        self.assertIn("\nminiramfs=\n", build_sh)
        self.assertNotIn("\nminiramfs=0\n", build_sh)

        phosh_yaml = (ROOT / "include/packages-phosh.yaml").read_text()
        self.assertIn("systemctl disable getty@tty1.service", phosh_yaml)
        self.assertNotIn("systemctl disable getty@.service", phosh_yaml)

        setup_system = (ROOT / "scripts/setup-system.sh").read_text()
        self.assertIn("command -v phosh-session", setup_system)
        self.assertIn("systemctl enable phosh.service", setup_system)
        self.assertIn("DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus", setup_system)
        self.assertIn("systemctl mask greetd.service", setup_system)
        self.assertIn("systemctl enable greetd.service", setup_system)
        self.assertIn("systemctl mask phosh.service", setup_system)
        self.assertIn("After=plymouth-quit-wait.service systemd-user-sessions.service", setup_system)
        self.assertIn("Conflicts=getty@tty1.service", setup_system)

        qcom_pkgs = (ROOT / "devices/qcom/packages-base.yaml").read_text()
        self.assertIn("Configure qcom services for Wi-Fi-only gts8wifi", qcom_pkgs)
        for svc in ("qcom-modem-setup.service", "rmtfs.service", "pd-mapper.service", "tqftpserv.service"):
            self.assertIn(svc, qcom_pkgs)

        bootloader_sh = (ROOT / "devices/qcom/bootloader.sh").read_text()
        self.assertIn('*" plymouth.enable=0 "*)', bootloader_sh)
        self.assertIn('ROOT_ARGS="${ROOT_ARGS} root=${ROOTPART}"', bootloader_sh)

        uniloader_sh = (ROOT / "devices/qcom/install-uniloader-sm8450.sh").read_text()
        self.assertIn("root=/dev/sda38", uniloader_sh)
        self.assertIn("plymouth.enable=0", uniloader_sh)
        self.assertIn("rootwait", uniloader_sh)
        self.assertIn('*" root="*)', uniloader_sh)
        self.assertIn('ROOT_PREFIX="mobile.root=UUID=${ROOT_UUID} "', uniloader_sh)


if __name__ == "__main__":
    unittest.main()
