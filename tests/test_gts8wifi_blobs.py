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
        self.assertEqual(args[args.index("--os_version") + 1], "0.0.0")
        self.assertEqual(args[args.index("--os_patch_level") + 1], "2026-12")
        # Header v4 omits legacy v0-v2 load-address and boot-partition DTB flags
        for legacy in ("--base", "--kernel_offset", "--ramdisk_offset", "--second_offset", "--tags_offset", "--dtb_offset"):
            self.assertNotIn(legacy, args)
        self.assertEqual(config["bootimg"]["bootsize"], 0x6000000)
        self.assertTrue(config["device"][0]["use_uniloader"])
        self.assertFalse(config["device"][0]["append_dtb_to_kernel"])

        append = config["device"][0]["append"]
        self.assertIn("arm-smmu.disable_bypass=0", append)
        self.assertIn("console=tty0", append)
        self.assertIn("quiet", append)
        self.assertIn("vt.global_cursor_default=0", append)
        self.assertIn("root=/dev/sda38", append)
        self.assertNotIn("UUID=", append)
        self.assertNotIn("plymouth.enable=0", append)
        self.assertIn("rootwait", append)
        self.assertIn("usbcore.autosuspend=-1", append)
        self.assertNotIn("clk_ignore_unused", append)
        self.assertNotIn("pd_ignore_unused", append)
        self.assertIn("modprobe.blacklist=", append)
        for mod in ("qcrypto", "qcom_rng", "qcom_stats", "fastrpc", "snd_soc_lpass_wsa_macro", "qcom_battmgr"):
            self.assertIn(mod, append)

    def test_gts8wifi_dtb_backup_and_tuned_properties(self):
        orig_dtb = BLOB_DIR / "sm8450-samsung-gts8wifi.orig.dtb"
        active_dtb = BLOB_DIR / "sm8450-samsung-gts8wifi.dtb"
        self.assertTrue(orig_dtb.is_file(), f"Missing original DTB backup: {orig_dtb}")
        self.assertTrue(active_dtb.is_file(), f"Missing active DTB: {active_dtb}")
        self.assertEqual(orig_dtb.read_bytes()[:4], b"\xd0\x0d\xfe\xed")
        self.assertEqual(active_dtb.read_bytes()[:4], b"\xd0\x0d\xfe\xed")
        self.assertNotEqual(orig_dtb.read_bytes(), active_dtb.read_bytes())

        if shutil.which("fdtget"):
            tuned_dtb = None
            for candidate in (active_dtb, orig_dtb):
                probe = subprocess.run(
                    ["fdtget", "-t", "u", str(candidate), "/soc@0/geniqup@ac0000/i2c@a80000", "clock-frequency"],
                    capture_output=True,
                    text=True,
                )
                if probe.returncode == 0 and probe.stdout.strip() == "400000":
                    tuned_dtb = candidate
                    break
            self.assertIsNotNone(
                tuned_dtb,
                "Expected either sm8450-samsung-gts8wifi.dtb or sm8450-samsung-gts8wifi.orig.dtb to be the tuned DTB",
            )
            for disabled_node in (
                "/soc@0/crypto@1dfa000",
                "/soc@0/rng@10c3000",
                "/soc@0/sram@c3f0000",
                "/soc@0/remoteproc@2400000",
                "/soc@0/codec@31e0000",
                "/soc@0/codec@3240000",
            ):
                status = subprocess.check_output(
                    ["fdtget", "-t", "s", str(tuned_dtb), disabled_node, "status"],
                    text=True,
                ).strip()
                self.assertEqual(status, "disabled", f"{disabled_node} should be disabled")

            mmc_status = subprocess.check_output(
                ["fdtget", "-t", "s", str(tuned_dtb), "/soc@0/mmc@8804000", "status"],
                text=True,
            ).strip()
            self.assertEqual(mmc_status, "okay")
            cd_gpios = subprocess.check_output(
                ["fdtget", "-t", "u", str(tuned_dtb), "/soc@0/mmc@8804000", "cd-gpios"],
                text=True,
            ).strip().split()
            self.assertEqual(cd_gpios[1:], ["92", "1"])

            lid_gpios = subprocess.check_output(
                ["fdtget", "-t", "u", str(tuned_dtb), "/gpio-keys/switch-lid", "gpios"],
                text=True,
            ).strip().split()
            self.assertEqual(lid_gpios[1:], ["169", "1"])

    def test_gts8wifi_droid_juicer_config_matches_dtb(self):
        juicer_path = ROOT / "devices/qcom/droid-juicer/configs/samsung,gts8wifi.toml"
        self.assertTrue(juicer_path.is_file(), f"Missing droid-juicer config: {juicer_path}")
        cfg = tomllib.loads(juicer_path.read_text())
        entries = cfg["juicer"]["firmware"]
        self.assertTrue(entries)

        apnhlos = next((e for e in entries if e["partition"] == "apnhlos"), None)
        self.assertIsNotNone(apnhlos, "Missing apnhlos firmware entry for gts8wifi")
        self.assertEqual(apnhlos["origin"], "image")
        self.assertEqual(apnhlos["destination"], "qcom/sm8450/gts8wifi")
        names = {f["name"] for f in apnhlos["files"]}
        for required in ("a730_zap.mdt", "adsp.mdt", "adspr.jsn", "adspua.jsn"):
            self.assertIn(required, names)
        self.assertNotIn("slpi.mdt", names)

        # Every GPU/audio firmware-name in the DTB must be backed by the droid-juicer config
        dtb_bytes = (BLOB_DIR / "sm8450-samsung-gts8wifi.dtb").read_bytes()
        for dtb_fw in (
            b"qcom/sm8450/gts8wifi/a730_zap.mdt",
            b"qcom/sm8450/gts8wifi/adsp.mdt",
        ):
            self.assertIn(dtb_fw, dtb_bytes)

        pkgs = (ROOT / "devices/qcom/packages-base.yaml").read_text()
        self.assertIn("Add gts8wifi droid-juicer configuration to image", pkgs)
        self.assertIn("alsa-ucm-conf", pkgs)
        self.assertIn("alsa-utils", pkgs)
        self.assertIn("chmod 0755 /etc/initramfs-tools/hooks/gts8wifi-gpu-fw /etc/initramfs-tools/scripts/init-premount/gts8wifi_dev_block", pkgs)

    def test_gts8wifi_audio_topology_ucm2_and_cs35l45_rules(self):
        import struct

        overlay = ROOT / "devices/qcom/overlays/gts8wifi"
        tplg = overlay / "usr/lib/firmware/qcom/sm8450/Samsung-Galaxy-Tab-S8-tplg.bin"
        self.assertTrue(tplg.is_file(), f"Missing AudioReach topology: {tplg}")
        data = tplg.read_bytes()
        self.assertGreater(len(data), 10_000)
        # Verify PRIMARY_MI2S_RX data line token (256) is patched to SD1 (2)
        sd_hits = []
        for off in range(0, len(data) - 8, 4):
            tok, val = struct.unpack_from("<II", data, off)
            if tok == 256 and val in (1, 2):
                near = {struct.unpack_from("<I", data, o)[0] for o in range(max(0, off - 32), off, 8)}
                if 250 in near or 251 in near:
                    sd_hits.append(val)
        self.assertEqual(sd_hits, [2], f"Expected PRIMARY_MI2S_RX SD1 (2), got {sd_hits}")

        card_ucm = (overlay / "usr/share/alsa/ucm2/conf.d/sm8450/Samsung-Galaxy-Tab-S8.conf").read_text()
        self.assertIn('File "/Qualcomm/sm8450/gts8wifi/HiFi.conf"', card_ucm)
        self.assertIn("Digital PCM Volume' 300", card_ucm)
        for amp in ("Front Left", "Front Right", "Rear Left", "Rear Right"):
            self.assertIn(amp, card_ucm)

        hifi_ucm = (overlay / "usr/share/alsa/ucm2/Qualcomm/sm8450/gts8wifi/HiFi.conf").read_text()
        self.assertIn("PRIMARY_MI2S_RX Audio Mixer MultiMedia1", hifi_ucm)
        self.assertIn("MultiMedia3 Mixer VA_CODEC_DMA_TX_0", hifi_ucm)
        self.assertIn("'VA DMIC MUX0' DMIC0", hifi_ucm)
        self.assertIn("'VA DMIC MUX1' DMIC1", hifi_ucm)
        self.assertIn('SectionDevice."Speaker"', hifi_ucm)
        self.assertIn('SectionDevice."Mic"', hifi_ucm)

        cs35_rule = (overlay / "etc/udev/rules.d/90-gts8wifi-cs35l45-no-hibernate.rules").read_text()
        self.assertIn('ACTION=="add|bind|change"', cs35_rule)
        self.assertIn('DRIVERS=="cs35l45"', cs35_rule)
        self.assertIn('ATTR{power/control}="on"', cs35_rule)

    def test_gts8wifi_defconfig_optimized_for_sm8450(self):
        defconfig = (ROOT / "devices/qcom/kernel/gts8wifi_defconfig").read_text()
        for required in (
            "CONFIG_ARCH_QCOM=y",
            "CONFIG_PINCTRL_SM8450=y",
            "CONFIG_INTERCONNECT_QCOM_SM8450=y",
            "CONFIG_DRM_MSM=y",
            "CONFIG_DRM_PANEL_NOVATEK_NT36523=y",
            "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS=m",
            "CONFIG_SCSI_UFS_QCOM=y",
            "CONFIG_F2FS_FS_COMPRESSION=y",
            "CONFIG_F2FS_FS_LZ4=y",
            "CONFIG_QCOM_PD_MAPPER=y",
            "CONFIG_USB_CONFIGFS_F_HID=y",
            "CONFIG_ATH11K_PCI=m",
            "# CONFIG_CRYPTO_DEV_QCE is not set",
            "# CONFIG_CRYPTO_DEV_QCOM_RNG is not set",
            "# CONFIG_HW_RANDOM_QCOM is not set",
            "# CONFIG_BATTERY_QCOM_BATTMGR is not set",
            "# CONFIG_ARM_SMMU_DISABLE_BYPASS_BY_DEFAULT is not set",
        ):
            self.assertIn(required, defconfig)

    def test_gts8wifi_overlays_blacklist_and_touchscreen(self):
        overlay = ROOT / "devices/qcom/overlays/gts8wifi"
        blacklist = (overlay / "etc/modprobe.d/gts8wifi-blacklist.conf").read_text()
        for mod in ("qcrypto", "qcom_rng", "qcom_stats", "fastrpc", "snd_soc_lpass_wsa_macro", "qcom_battmgr"):
            self.assertIn(f"blacklist {mod}", blacklist)
            self.assertIn(f"install {mod} /bin/false", blacklist)
        modules_load = (overlay / "etc/modules-load.d/gts8wifi.conf").read_text()
        self.assertIn("novatek_nvt_ts", modules_load)
        initramfs_conf = (overlay / "etc/initramfs-tools/conf.d/gts8wifi.conf").read_text()
        self.assertIn("COMPRESS=gzip", initramfs_conf)
        self.assertIn("MODULES=list", initramfs_conf)
        initramfs_mods = (overlay / "etc/initramfs-tools/modules").read_text()
        self.assertIn("novatek_nvt_ts", initramfs_mods)
        gpu_hook = overlay / "etc/initramfs-tools/hooks/gts8wifi-gpu-fw"
        self.assertTrue(gpu_hook.is_file())
        hook_syntax = subprocess.run(["sh", "-n", str(gpu_hook)], capture_output=True, text=True)
        self.assertEqual(hook_syntax.returncode, 0, hook_syntax.stderr)
        hook_text = gpu_hook.read_text()
        for fw in ("a730_sqe.fw*", "gmu_gen70000.bin*", "a730_zap.*", "60-gts8wifi-dev-block.rules"):
            self.assertIn(fw, hook_text)
        dev_block_rule = (overlay / "etc/udev/rules.d/60-gts8wifi-dev-block.rules").read_text()
        self.assertIn('SYMLINK+="block/%k"', dev_block_rule)
        premount = overlay / "etc/initramfs-tools/scripts/init-premount/gts8wifi_dev_block"
        self.assertTrue(premount.is_file())
        premount_syntax = subprocess.run(["sh", "-n", str(premount)], capture_output=True, text=True)
        self.assertEqual(premount_syntax.returncode, 0, premount_syntax.stderr)
        for svc in ("emergency.service.d", "rescue.service.d"):
            conf = (overlay / f"etc/systemd/system/{svc}/force-sulogin.conf").read_text()
            self.assertIn("SYSTEMD_SULOGIN_FORCE=1", conf)

        phosh_renderer = (
            overlay / "etc/systemd/system/phosh.service.d/20-gts8wifi-renderer.conf"
        ).read_text()
        self.assertIn("After=gts8wifi-gpu-setup.service", phosh_renderer)
        self.assertIn("EnvironmentFile=-/run/gts8wifi-renderer/phosh.env", phosh_renderer)
        self.assertFalse((overlay / "etc/environment.d/60-gts8wifi-renderer.conf").exists())

        gpu_svc = (overlay / "etc/systemd/system/gts8wifi-gpu-setup.service").read_text()
        self.assertIn("After=local-fs.target systemd-udevd.service droid-juicer.service", gpu_svc)
        self.assertIn("Before=pd-mapper.service", gpu_svc)
        self.assertIn("TimeoutStartSec=15", gpu_svc)
        self.assertIn("ExecStart=/usr/lib/gts8wifi/configure-renderer.sh", gpu_svc)
        dj_order = (overlay / "etc/systemd/system/droid-juicer.service.d/10-before-dm.conf").read_text()
        self.assertNotIn("After=", dj_order)
        self.assertNotIn("TimeoutStartSec=30", dj_order)
        self.assertIn(
            "Before=gts8wifi-gpu-setup.service display-manager.service phosh.service",
            dj_order,
        )

        audio_svc = (overlay / "etc/systemd/system/gts8wifi-audio-setup.service").read_text()
        self.assertIn(
            "After=local-fs.target droid-juicer.service gts8wifi-gpu-setup.service qrtr-ns.service pd-mapper.service tqftpserv.service",
            audio_svc,
        )
        self.assertNotIn("Before=display-manager.service", audio_svc)
        self.assertNotIn("Before=phosh.service", audio_svc)
        self.assertIn("TimeoutStartSec=15", audio_svc)
        self.assertIn("ExecStart=/usr/lib/gts8wifi/setup-audio.sh", audio_svc)

    def test_gts8wifi_configure_renderer_hw_and_fallback(self):
        helper = ROOT / "devices/qcom/overlays/gts8wifi/usr/lib/gts8wifi/configure-renderer.sh"
        audio_helper = ROOT / "devices/qcom/overlays/gts8wifi/usr/lib/gts8wifi/setup-audio.sh"
        for script in (helper, audio_helper):
            self.assertTrue(script.is_file(), f"Missing {script}")
            syntax = subprocess.run(["sh", "-n", str(script)], capture_output=True, text=True)
            self.assertEqual(syntax.returncode, 0, syntax.stderr)

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            run_dir = tmp / "run"
            fw_dir = tmp / "fw"
            fw_updates_dir = tmp / "fw-updates/qcom/sm8450/gts8wifi"
            fw_base_dir = fw_dir / "qcom/sm8450/gts8wifi"
            render_node = tmp / "renderD128"
            render_node.write_text("")
            cpufreq = tmp / "cpufreq/policy0"
            cpufreq.mkdir(parents=True)
            (cpufreq / "scaling_available_governors").write_text("powersave schedutil performance\n")
            (cpufreq / "scaling_governor").write_text("powersave\n")

            cs35_amp = tmp / "cs35l45/3-0030/power"
            cs35_amp.mkdir(parents=True)
            (cs35_amp / "control").write_text("auto\n")

            rproc_root = tmp / "remoteproc"
            adsp_rproc = rproc_root / "remoteproc0"
            adsp_rproc.mkdir(parents=True)
            (adsp_rproc / "firmware").write_text("qcom/sm8450/gts8wifi/adsp.mdt\n")
            (adsp_rproc / "state").write_text("offline\n")
            slpi_rproc = rproc_root / "remoteproc1"
            slpi_rproc.mkdir(parents=True)
            (slpi_rproc / "firmware").write_text("qcom/sm8450/gts8wifi/slpi.mdt\n")
            (slpi_rproc / "state").write_text("offline\n")

            sound_root = tmp / "sound"
            sound_root.mkdir(parents=True)

            env = {
                **os.environ,
                "GTS8_RUN_DIR": str(run_dir),
                "GTS8_FW_ROOTS": f"{tmp / 'fw-updates'} {fw_dir}",
                "GTS8_FW_UPDATES_DIR": str(fw_updates_dir),
                "GTS8_FW_BASE_DIR": str(fw_base_dir),
                "GTS8_RENDER_NODE": str(render_node),
                "GTS8_CPUFREQ_ROOT": str(tmp / "cpufreq"),
                "GTS8_CS35L45_SYSFS": str(tmp / "cs35l45"),
                "GTS8_RPROC_ROOT": str(rproc_root),
                "GTS8_SOUND_ROOT": str(sound_root),
                "GTS8_AUDIO_WAIT_TICKS": "1",
            }

            # 1. Missing Adreno 730 & ADSP firmware -> software fallback; setup-audio keeps CS35L45 awake and leaves ADSP offline
            res = subprocess.run([str(helper)], env=env, capture_output=True, text=True, check=True)
            self.assertIn("software rendering fallback", res.stdout)
            self.assertIn("LIBGL_ALWAYS_SOFTWARE=1", (run_dir / "environment.d/60-gts8wifi-renderer.conf").read_text())
            self.assertIn("WLR_RENDERER=pixman", (run_dir / "gts8wifi-renderer/phosh.env").read_text())
            self.assertIn("KWIN_COMPOSE=Q", (run_dir / "gts8wifi-renderer/sddm.env").read_text())
            self.assertEqual((cpufreq / "scaling_governor").read_text(), "schedutil")
            # configure-renderer.sh must not touch ADSP remoteproc or CS35L45 (handled by opt-in setup-audio.sh)
            self.assertEqual((cs35_amp / "control").read_text().strip(), "auto")
            self.assertEqual((adsp_rproc / "state").read_text().strip(), "offline")

            subprocess.run([str(audio_helper)], env=env, capture_output=True, text=True, check=True)
            self.assertEqual((cs35_amp / "control").read_text(), "on")
            self.assertEqual((adsp_rproc / "state").read_text().strip(), "offline")
            self.assertEqual((slpi_rproc / "state").read_text().strip(), "offline")

            # 2. droid-juicer squashes .mdt -> .mbn in updates/ + GPU fw + render node ->
            #    .mdt -> .mbn symlinks created in updates/ and base/, hardware GPU enabled without noubwc,
            #    and setup-audio starts offline ADSP (leaving SLPI untouched)
            fw_updates_dir.mkdir(parents=True)
            for fname in ("a730_zap.mbn", "adsp.mbn", "adspr.jsn", "adspua.jsn"):
                (fw_updates_dir / fname).write_bytes(fname.encode())
            (fw_dir / "qcom").mkdir(parents=True, exist_ok=True)
            (fw_dir / "qcom/a730_sqe.fw").write_bytes(b"sqe")
            (fw_dir / "qcom/gmu_gen70000.bin").write_bytes(b"gmu")

            res_hw = subprocess.run([str(helper)], env=env, capture_output=True, text=True, check=True)
            self.assertIn("enabling hardware GPU acceleration", res_hw.stdout)
            for stem in ("a730_zap", "adsp"):
                upd_mdt = fw_updates_dir / f"{stem}.mdt"
                base_mdt = fw_base_dir / f"{stem}.mdt"
                self.assertTrue(upd_mdt.is_symlink(), f"Expected {stem}.mdt -> {stem}.mbn symlink in updates/")
                self.assertEqual(upd_mdt.resolve(), (fw_updates_dir / f"{stem}.mbn").resolve())
                self.assertTrue(base_mdt.is_symlink(), f"Expected {stem}.mdt symlink in base/")
                self.assertEqual(base_mdt.resolve(), (fw_updates_dir / f"{stem}.mbn").resolve())
            for fname in ("a730_zap.mbn", "adsp.mbn", "adspr.jsn", "adspua.jsn"):
                mirrored = fw_base_dir / fname
                self.assertTrue(mirrored.is_symlink(), f"Expected mirrored symlink for {fname}")
                self.assertEqual(mirrored.resolve(), (fw_updates_dir / fname).resolve())
            self.assertEqual((adsp_rproc / "state").read_text().strip(), "offline")

            res_audio = subprocess.run([str(audio_helper)], env=env, capture_output=True, text=True, check=True)
            self.assertIn("starting offline ADSP remoteproc", res_audio.stdout)
            self.assertEqual((adsp_rproc / "state").read_text(), "start")
            self.assertEqual((slpi_rproc / "state").read_text().strip(), "offline")

            self.assertFalse((run_dir / "environment.d/60-gts8wifi-renderer.conf").exists())
            for dm in ("phosh", "greetd"):
                dm_env = (run_dir / f"gts8wifi-renderer/{dm}.env").read_text()
                self.assertEqual(dm_env, "WLR_NO_HARDWARE_CURSORS=1\n")
            for dm in ("lightdm", "gdm", "sddm"):
                dm_env = (run_dir / f"gts8wifi-renderer/{dm}.env").read_text()
                self.assertEqual(dm_env, "")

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

            # Seed a stale mismatched kernel & modules tree to verify cleanup
            (target_root / "boot/vmlinuz-6.1.0-stale").write_text("stale\n")
            (target_root / "boot/initrd.img-6.1.0-stale").write_text("stale\n")
            (target_root / "usr/lib/linux-image-6.1.0-stale").mkdir(parents=True)
            (target_root / "usr/lib/modules/6.1.0-stale").mkdir(parents=True)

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
            builtin_text = (mod_dir / "modules.builtin").read_text()
            self.assertIn("drivers/gpu/drm/msm/msm.ko", builtin_text)
            self.assertTrue(
                (mod_dir / "kernel/drivers/block/zram/zram.ko").is_file()
                or "drivers/block/zram/zram.ko" in builtin_text
            )
            self.assertTrue(
                (mod_dir / "kernel/drivers/input/touchscreen/novatek-nvt-ts.ko").is_file()
                or "drivers/input/touchscreen/novatek-nvt-ts.ko" in builtin_text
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

            # 5. Stale mismatched kernel/module trees purged & staging blob removed
            self.assertFalse((target_root / "boot/vmlinuz-6.1.0-stale").exists())
            self.assertFalse((target_root / "boot/initrd.img-6.1.0-stale").exists())
            self.assertFalse((target_root / "usr/lib/linux-image-6.1.0-stale").exists())
            self.assertFalse((target_root / "usr/lib/modules/6.1.0-stale").exists())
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
        self.assertIn("mask_services greetd.service", setup_system)
        self.assertIn("systemctl enable greetd.service", setup_system)
        self.assertIn("mask_services phosh.service", setup_system)
        self.assertIn("systemctl set-default graphical.target", setup_system)
        self.assertIn("After=plymouth-quit-wait.service systemd-user-sessions.service", setup_system)
        self.assertIn("Conflicts=getty@tty1.service", setup_system)

        qcom_pkgs = (ROOT / "devices/qcom/packages-base.yaml").read_text()
        self.assertIn("Configure qcom services and power defaults for Wi-Fi-only gts8wifi", qcom_pkgs)
        self.assertIn("- power-profiles-daemon", qcom_pkgs)
        self.assertIn("/usr/lib/systemd/system-sleep/50-wcn6855-wifi", qcom_pkgs)
        self.assertIn("/usr/lib/gts8wifi/setup-audio.sh", qcom_pkgs)
        self.assertIn(
            "ln -sf a730_zap.mbn /lib/firmware/updates/qcom/sm8450/gts8wifi/a730_zap.mdt",
            qcom_pkgs,
        )
        self.assertIn(
            "ln -sf adsp.mbn /lib/firmware/updates/qcom/sm8450/gts8wifi/adsp.mdt",
            qcom_pkgs,
        )
        self.assertIn(
            "systemctl enable qrtr-ns.service pd-mapper.service tqftpserv.service droid-juicer.service gts8wifi-gpu-setup.service gts8wifi-audio-setup.service\n",
            qcom_pkgs,
        )
        self.assertIn("systemctl enable power-profiles-daemon.service", qcom_pkgs)
        self.assertIn("AutoEnable=false", qcom_pkgs)
        self.assertIn(
            "for svc in qcom-modem-setup.service rmtfs.service q6voiced.service ModemManager.service eg25-manager.service ofono.service;",
            qcom_pkgs,
        )

        qcom_phosh = (ROOT / "devices/qcom/packages-phosh.yaml").read_text()
        self.assertIn('{{ if ne $device "gts8wifi" }}', qcom_phosh)
        self.assertIn("- mobian-phosh-phone", qcom_phosh)

        overlay = ROOT / "devices/qcom/overlays/gts8wifi"
        wifi_sleep = overlay / "usr/lib/systemd/system-sleep/50-wcn6855-wifi"
        self.assertTrue(wifi_sleep.is_file())
        sleep_syntax = subprocess.run(["sh", "-n", str(wifi_sleep)], capture_output=True, text=True)
        self.assertEqual(sleep_syntax.returncode, 0, sleep_syntax.stderr)
        sleep_text = wifi_sleep.read_text()
        self.assertIn("rmmod ath11k_pci", sleep_text)
        self.assertIn("modprobe ath11k_pci", sleep_text)

        nm_ps = (overlay / "etc/NetworkManager/conf.d/30-gts8wifi-powersave.conf").read_text()
        self.assertIn("wifi.powersave = 3", nm_ps)

        logind_pwr = (overlay / "etc/systemd/logind.conf.d/50-gts8wifi-power.conf").read_text()
        self.assertIn("HandleLidSwitch=ignore", logind_pwr)
        self.assertIn("HandleLidSwitchExternalPower=ignore", logind_pwr)
        self.assertIn("HandleLidSwitchDocked=ignore", logind_pwr)
        self.assertNotIn("HandleLidSwitch=suspend", logind_pwr)
        self.assertNotIn("HandlePowerKey=suspend", logind_pwr)

        kwinrc = (overlay / "etc/xdg/kwinrc").read_text()
        self.assertIn("TabletMode=auto", kwinrc)
        self.assertIn("org.kde.plasma.keyboard.desktop", kwinrc)
        self.assertIn("VirtualKeyboardEnabled=true", kwinrc)

        powerdevilrc = (overlay / "etc/xdg/powerdevilrc").read_text()
        self.assertIn("PowerProfile=power-saver", powerdevilrc)
        self.assertIn("TurnOffDisplayIdleTimeoutSec=120", powerdevilrc)
        self.assertIn("AutoSuspendIdleTimeoutSec=300", powerdevilrc)
        self.assertIn("PowerButtonAction=1", powerdevilrc)

        accel_rule = (overlay / "etc/udev/rules.d/81-libssc-samsung-gts8wifi.rules").read_text()
        self.assertIn('ENV{ACCEL_MOUNT_MATRIX}+="-1, 0, 0; 0, -1, 0; 0, 0, 1"', accel_rule)
        sensor_svc = (overlay / "etc/systemd/system/sensor-vdd.service").read_text()
        self.assertIn("ConditionPathExists=/sys/devices/platform/sensor-vdd/state", sensor_svc)

        bt_rule = (overlay / "etc/udev/rules.d/90-gts8wifi-bt-addr.rules").read_text()
        self.assertIn('ENV{SYSTEMD_WANTS}+="gts8wifi-bt-addr.service"', bt_rule)
        bt_svc = (overlay / "etc/systemd/system/gts8wifi-bt-addr.service").read_text()
        self.assertIn("TimeoutStartSec=20", bt_svc)
        self.assertIn("ExecStart=-/usr/lib/gts8wifi/bt-addr.sh", bt_svc)

        dconf_profile = (overlay / "etc/dconf/profile/user").read_text()
        self.assertIn("system-db:local", dconf_profile)
        dconf_power = (overlay / "etc/dconf/db/local.d/01-gts8wifi-power").read_text()
        self.assertIn("idle-delay=uint32 120", dconf_power)
        self.assertIn("idle-dim=true", dconf_power)
        self.assertIn("sleep-inactive-battery-type='suspend'", dconf_power)
        self.assertIn("sleep-inactive-battery-timeout=300", dconf_power)
        self.assertFalse((overlay / "etc/dconf/db/local.d/01-cerberus-cyan-tablet").exists())

        cerberus_wallpaper = (
            ROOT / "devices/qcom/overlays/gts8wifi-cerberus/etc/dconf/db/local.d/01-cerberus-cyan-tablet"
        ).read_text()
        self.assertIn("cerberus-cyan-landscape.jpg", cerberus_wallpaper)
        self.assertIn('{{- if eq $os_edition "cerberusos" }}', qcom_pkgs)
        self.assertIn("source: overlays/gts8wifi-cerberus", qcom_pkgs)

        bootloader_sh = (ROOT / "devices/qcom/bootloader.sh").read_text()
        self.assertIn('*" plymouth.enable=0 "*|*" splash "*)', bootloader_sh)
        self.assertIn('*" quiet "*|*" loglevel="*)', bootloader_sh)
        self.assertIn('ROOT_ARGS="${ROOT_ARGS} root=${ROOTPART}"', bootloader_sh)

        uniloader_sh = (ROOT / "devices/qcom/install-uniloader-sm8450.sh").read_text()
        self.assertIn('GTS8WIFI_UL_COMMIT="ebfce2a040b120ff16d232f30978816c8c9c1317"', uniloader_sh)
        self.assertIn('TARGET_DEFCONFIG="gts8wifi_defconfig"', uniloader_sh)
        self.assertIn('CONFIG_TEXT_BASE=0x81400000', uniloader_sh)
        self.assertIn('CONFIG_PAYLOAD_ENTRY=0x80b900000', uniloader_sh)
        self.assertIn('CONFIG_RAMDISK_NO_COPY=y', uniloader_sh)
        self.assertIn('CONFIG_RAMDISK_PATH="/dev/null"', uniloader_sh)
        self.assertIn('# CONFIG_LIBFDT is not set', uniloader_sh)
        self.assertIn("MAX_GTS8_UNILOADER_SIZE=44040192", uniloader_sh)
        self.assertIn("root=/dev/sda38", uniloader_sh)
        self.assertNotIn("clk_ignore_unused", uniloader_sh)
        self.assertNotIn("pd_ignore_unused", uniloader_sh)
        self.assertIn("quiet vt.global_cursor_default=0", uniloader_sh)
        self.assertIn('SPLASH_ARG=" splash"', uniloader_sh)
        self.assertIn("rootwait", uniloader_sh)
        self.assertIn('*" root="*)', uniloader_sh)
        self.assertIn('Linux version ${KERNEL_VERSION} ', uniloader_sh)
        self.assertIn('rootfs modules directory missing', uniloader_sh)
        self.assertNotIn('ROOT_PREFIX="mobile.root=UUID=${ROOT_UUID} "', uniloader_sh)

    def test_gts8wifi_bt_addr_and_wifi_setup_helpers(self):
        import struct

        overlay = ROOT / "devices/qcom/overlays/gts8wifi"
        bt_helper = overlay / "usr/lib/gts8wifi/bt-addr.sh"
        wifi_helper = overlay / "usr/local/sbin/gts8wifi-wifi-setup"
        for script in (bt_helper, wifi_helper):
            self.assertTrue(script.is_file(), f"Missing {script}")
            syntax = subprocess.run(["sh", "-n", str(script)], capture_output=True, text=True)
            self.assertEqual(syntax.returncode, 0, syntax.stderr)

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            log_file = tmp / "btmgmt.log"
            stub_btmgmt = tmp / "btmgmt"
            stub_btmgmt.write_text(
                "#!/bin/sh\n"
                f'echo "$*" >> "{log_file}"\n'
                'case "$*" in\n'
                '  *" info"*) exit 1 ;;\n'
                '  *" public-addr "*) exit 0 ;;\n'
                "esac\n"
                "exit 0\n"
            )
            stub_btmgmt.chmod(stub_btmgmt.stat().st_mode | stat.S_IXUSR)

            # 1a. bt-addr.sh reads factory MAC from efs/bluetooth/bt_addr
            efs_dir = tmp / "efs"
            (efs_dir / "bluetooth").mkdir(parents=True)
            (efs_dir / "bluetooth/bt_addr").write_text("0C:02:BD:42:8A:010C:02:BD:42:8A:02")
            machine_id = tmp / "machine-id"
            machine_id.write_text("aabbccddeeff00112233445566778899\n")

            env_bt = {
                **os.environ,
                "GTS8_EFS_DEV": str(efs_dir),
                "GTS8_MACHINE_ID": str(machine_id),
                "GTS8_BTMGMT_BIN": str(stub_btmgmt),
                "GTS8_BT_RETRIES": "2",
                "GTS8_BT_RETRY_DELAY": "0",
            }
            subprocess.run(["sh", str(bt_helper)], env=env_bt, check=True)
            self.assertIn("-i 0 public-addr 0C:02:BD:42:8A:01", log_file.read_text())

            # 1b. bt-addr.sh falls back to stable machine-id MAC when efs missing
            log_file.write_text("")
            env_bt_fb = {**env_bt, "GTS8_EFS_DEV": str(tmp / "missing-efs")}
            subprocess.run(["sh", str(bt_helper)], env=env_bt_fb, check=True)
            self.assertIn("-i 0 public-addr 02:aa:bb:cc:dd:ee", log_file.read_text())

            # 2. gts8wifi-wifi-setup patches board-2.bin and installs amss.bin + m3.bin
            def pack_ie(ie_id, payload):
                pad = ((len(payload) + 3) & ~3) - len(payload)
                return struct.pack("<II", ie_id, len(payload)) + payload + (b"\x00" * pad)

            target_name = (
                b"bus=pci,vendor=17cb,device=1103,subsystem-vendor=17cb,"
                b"subsystem-device=0108,qmi-chip-id=18,qmi-board-id=255"
            )
            board_entry = pack_ie(0, target_name) + pack_ie(1, b"OLD_BDF_DATA")
            fw_base = tmp / "fw"
            upstream_dir = fw_base / "ath11k/WCN6855/hw2.0"
            upstream_dir.mkdir(parents=True)
            (upstream_dir / "board-2.bin").write_bytes(
                b"QCA-ATH11K-BOARD\x00\x00\x00\x00" + pack_ie(0, board_entry)
            )

            vendor_dir = tmp / "vendor"
            (vendor_dir / "firmware/qca6490").mkdir(parents=True)
            (vendor_dir / "firmware/qca6490/amss20.bin").write_bytes(b"AMSS_FW")
            (vendor_dir / "firmware/qca6490/m3.bin").write_bytes(b"M3_FW")
            (vendor_dir / "firmware/qca6490/bdwlang.elf").write_bytes(b"SAMSUNG_5GHZ_BDF")

            wlan_dst = tmp / "fw-updates/ath11k/WCN6855/hw2.0"
            env_wifi = {
                **os.environ,
                "GTS8_LIBEXEC": str(overlay / "usr/lib/gts8wifi"),
                "GTS8_FW_BASE": str(fw_base),
                "GTS8_WLAN_DST": str(wlan_dst),
            }
            subprocess.run(
                ["sh", str(wifi_helper), "--vendor", str(vendor_dir), "--no-reload"],
                env=env_wifi,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual((wlan_dst / "amss.bin").read_bytes(), b"AMSS_FW")
            self.assertEqual((wlan_dst / "m3.bin").read_bytes(), b"M3_FW")
            patched_board = (wlan_dst / "board-2.bin").read_bytes()
            self.assertIn(b"SAMSUNG_5GHZ_BDF", patched_board)
            self.assertNotIn(b"OLD_BDF_DATA", patched_board)


if __name__ == "__main__":
    unittest.main()
