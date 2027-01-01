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
DEBS_DIR = ROOT / "packages/r8q"
PREMADE_DTB = ROOT / "devices/qcom/sm8250-samsung-r8q.dtb"
OVERLAY_DTB = (
    ROOT / "devices/qcom/overlays/r8q/usr/lib/linux-image-qcom/qcom/sm8250-samsung-r8q.dtb"
)
INSTALL_SCRIPT = ROOT / "devices/qcom/install-kernel-r8q.sh"


class R8qUniLoaderTests(unittest.TestCase):
    def test_r8q_config_uses_uniloader_and_premade_dtb(self):
        config = tomllib.loads((ROOT / "devices/qcom/configs/r8q.toml").read_text())
        self.assertEqual(config["chipset"], "sm8250")
        self.assertEqual(config["bootimg"]["version"], 2)
        self.assertEqual(config["bootimg"]["bootsize"], 0x4000000)
        self.assertEqual(config["bootimg"]["board"], "SRPTG02C004")
        self.assertEqual(config["device"][0]["dtb"], "qcom/sm8250-samsung-r8q.dtb")
        self.assertTrue(config["device"][0]["use_uniloader"])
        self.assertFalse(config["device"][0]["append_dtb_to_kernel"])

        self.assertTrue(PREMADE_DTB.is_file())
        self.assertEqual(PREMADE_DTB.read_bytes(), OVERLAY_DTB.read_bytes())

        append = config["device"][0]["append"]
        for expected in (
            "console=tty0",
            "root=PARTLABEL=userdata",
            "rw",
            "rootwait",
            "rootdelay=5",
            "clk_ignore_unused",
            "pd_ignore_unused",
            "plymouth.enable=0",
            "irqchip.gicv3_pseudo_nmi=1",
            "arm-smmu.disable_bypass=0",
            "msm.r8q_zap_dyn=1",
            "ufshcd.default_gear=1",
            "ufshcd.clk_scaling=0",
            "panic=30",
        ):
            self.assertIn(expected, append)

        script = (ROOT / "devices/qcom/bootloader.sh").read_text()
        function = script.split("bootimg_offsets() {", 1)[1].split("\n}\n", 1)[0]
        result = subprocess.run(
            [
                "sh",
                "-c",
                "bootimg_offsets() {" + function + '\n}\nbootimg_offsets "$1"',
                "test",
                json.dumps(config["bootimg"]),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        args = shlex.split(result.stdout)
        self.assertIn("--header_version", args)
        self.assertEqual(args[args.index("--header_version") + 1], "2")
        self.assertIn("--dtb_offset", args)
        self.assertEqual(args[args.index("--board") + 1], "SRPTG02C004")

    def test_r8q_droid_juicer_and_overlays(self):
        dj_main = ROOT / "devices/qcom/droid-juicer/samsung,r8q.toml"
        dj_cfg = ROOT / "devices/qcom/droid-juicer/configs/samsung,r8q.toml"
        self.assertEqual(dj_main.read_text(), dj_cfg.read_text())

        parsed = tomllib.loads(dj_main.read_text())
        self.assertEqual(parsed["juicer"]["dynpart"], "super")
        by_part = {}
        for entry in parsed["juicer"]["firmware"]:
            by_part.setdefault(entry["partition"], []).append(entry)

        self.assertIn("apnhlos", by_part)
        apnhlos_files = {
            (e["destination"], f["name"])
            for e in by_part["apnhlos"]
            for f in e["files"]
        }
        self.assertIn(("qcom/sm8250", "a650_zap.mdt"), apnhlos_files)
        for fw in ("adsp.mdt", "cdsp.mdt", "slpi.mdt"):
            self.assertIn(("qcom/sm8250/Samsung/r8q", fw), apnhlos_files)

        self.assertIn("modem", by_part)
        self.assertIn("vendor", by_part)

        overlay = ROOT / "devices/qcom/overlays/r8q"
        wifi_mods = [
            line.strip()
            for line in (overlay / "etc/modules-load.d/r8q-wifi.conf").read_text().splitlines()
            if line.strip() and not line.lstrip().startswith("#")
        ]
        for mod in ("phy-qcom-qmp-pcie", "pwrseq-qcom-wcn", "pci-pwrctrl-pwrseq", "qrtr-mhi", "ath11k_pci"):
            self.assertIn(mod, wifi_mods)
        self.assertLess(wifi_mods.index("qrtr-mhi"), wifi_mods.index("ath11k_pci"))

        gpu_conf = (overlay / "etc/modprobe.d/r8q-gpu.conf").read_text()
        self.assertIn("r8q_zap_dyn=1", gpu_conf)

    def test_install_kernel_r8q_extracts_and_injects_usrmerge_safely(self):
        image_debs = sorted(DEBS_DIR.glob("linux-image-*.deb"))
        if not image_debs:
            self.skipTest(f"No linux-image-*.deb found in {DEBS_DIR}")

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

            resume_conf = target_root / "etc/initramfs-tools/conf.d/resume"
            resume_conf.write_text("RESUME=UUID=orig\n")

            staged_debs = target_root / "srv/r8q-debs"
            staged_debs.mkdir(parents=True)
            shutil.copy2(image_debs[-1], staged_debs / image_debs[-1].name)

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

            stub_modinfo = fake_bin / "modinfo"
            stub_modinfo.write_text(
                "#!/bin/sh\n"
                "echo '(builtin)'\n"
            )
            stub_modinfo.chmod(stub_modinfo.stat().st_mode | stat.S_IXUSR)

            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["R8Q_TARGET_ROOT"] = str(target_root)

            subprocess.run(["sh", str(INSTALL_SCRIPT)], check=True, env=env)

            vmlinuz_files = list((target_root / "boot").glob("vmlinuz-*"))
            self.assertEqual(len(vmlinuz_files), 1)
            expected_version = vmlinuz_files[0].name.removeprefix("vmlinuz-")

            # 1. Raw ARM64 Image extracted for uniLoader
            raw_image = target_root / f"usr/lib/linux-image-{expected_version}/Image"
            self.assertTrue(raw_image.is_file())
            self.assertGreater(raw_image.stat().st_size, 30_000_000)
            with raw_image.open("rb") as fh:
                fh.seek(0x38)
                self.assertEqual(fh.read(4), b"ARM\x64")
            self.assertEqual(
                os.readlink(target_root / "vmlinuz"),
                f"boot/vmlinuz-{expected_version}",
            )

            # 2. Premade DTB installed in versioned and fallback qcom paths
            expected_dtb = PREMADE_DTB.read_bytes()
            self.assertEqual(
                (target_root / f"usr/lib/linux-image-{expected_version}/qcom/sm8250-samsung-r8q.dtb").read_bytes(),
                expected_dtb,
            )
            self.assertEqual(
                (target_root / "usr/lib/linux-image-qcom/qcom/sm8250-samsung-r8q.dtb").read_bytes(),
                expected_dtb,
            )

            # 3. Modules injected cleanly while preserving /lib -> usr/lib symlink
            self.assertTrue((target_root / "lib").is_symlink())
            self.assertEqual(os.readlink(target_root / "lib"), "usr/lib")
            mod_dir = target_root / f"usr/lib/modules/{expected_version}"
            self.assertTrue((mod_dir / "modules.dep").is_file())
            self.assertTrue(
                (target_root / f"lib/modules/{expected_version}/modules.dep").is_file()
            )

            # 4. depmod and update-initramfs invoked, resume config restored, staging cleaned
            invocations = log_file.read_text().splitlines()
            self.assertIn(f"depmod -b {target_root} -a {expected_version}", invocations)
            self.assertIn(f"update-initramfs -c -k {expected_version}", invocations)
            self.assertEqual(resume_conf.read_text(), "RESUME=UUID=orig\n")
            self.assertEqual(
                os.readlink(target_root / "initrd.img"),
                f"boot/initrd.img-{expected_version}",
            )
            self.assertFalse(staged_debs.exists())


if __name__ == "__main__":
    unittest.main()
