import os
import pathlib
import stat
import subprocess
import tempfile
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
PATCH_DIR = REPO_ROOT / "devices" / "qcom" / "kernel" / "patches" / "gts8wifi"
R8Q_PATCH_DIR = REPO_ROOT / "devices" / "qcom" / "kernel" / "patches"
DEFCONFIG_PATH = REPO_ROOT / "devices" / "qcom" / "kernel" / "gts8wifi_defconfig"
BUILD_SCRIPT = REPO_ROOT / "devices" / "qcom" / "build-kernel-gts8wifi.sh"

EXPECTED_PATCH_MARKERS = {
    "0001-drm-msm-dpu-active-ctl-for-bonded-dsi.patch": (
        "drivers/gpu/drm/msm/disp/dpu1/catalog/dpu_8_1_sm8450.h",
        "CTL_SC7280_MASK",
    ),
    "0002-drm-msm-dsi-bonded-phy-setup-order-and-error-irq.patch": (
        "drivers/gpu/drm/msm/dsi/dsi_host.c",
        "dsi_err_rearm",
    ),
    "0003-drm-panel-novatek-nt36523-gts8wifi.patch": (
        "drivers/gpu/drm/panel/panel-novatek-nt36523.c",
        "samsung,gts8-csot-nt36523",
    ),
    "0004-drm-simpledrm-hold-interconnect-bandwidth.patch": (
        "drivers/gpu/drm/tiny/simpledrm.c",
        "icc_paths",
    ),
    "0005-interconnect-qcom-sm8450-fix-node-link-symbols.patch": (
        "drivers/interconnect/qcom/sm8450.c",
        "SM8450_",
    ),
    "0006-input-novatek-nvt-ts-samsung-firmware.patch": (
        "drivers/input/touchscreen/novatek-nvt-ts.c",
        "novatek,nt36523-ts",
    ),
    "0007-iio-qcom-spmi-adc5-expose-adc7-raw-code.patch": (
        "drivers/iio/adc/qcom-spmi-adc5.c",
        "IIO_CHAN_INFO_RAW",
    ),
    "0008-power-supply-max17042-add-max77705-battery.patch": (
        "drivers/power/supply/max17042_battery.c",
        "maxim,max77705-battery",
    ),
    "0009-power-supply-x700-max77705-and-sm5440-chargers.patch": (
        "MAX77705_CHARGER_MONITOR",
        "SM5440_CHARGER_MONITOR",
    ),
    "0010-regulator-userspace-consumer-tolerate-unknown-state.patch": (
        "drivers/regulator/userspace-consumer.c",
        "regulator_is_enabled",
    ),
    "0011-asoc-qcom-mi2s-codec-format-and-lpaif-type.patch": (
        "sound/soc/qcom/sc8280xp.c",
        "lpaif_type",
    ),
    "0012-input-touchscreen-wacom-wez01-s-pen.patch": (
        "wacom-wez01.o",
        "wacom,w90xx",
    ),
    "0013-usb-dwc3-set-suspendenable-soon-after-phy-init.patch": (
        "drivers/usb/dwc3/core.c",
        "SUSPENDENABLE",
    ),
    "0014-usb-typec-mux-add-parade-ps5169.patch": (
        "TYPEC_MUX_PS5169",
        "parade,ps5169",
    ),
    "0015-pinctrl-qcom-lpass-lpi-runtime-pm.patch": (
        "drivers/pinctrl/qcom/pinctrl-lpass-lpi.c",
        "lpi_pm_get",
    ),
    "0016-asoc-codecs-lpass-macros-drop-core-votes-in-runtime-suspend.patch": (
        "sound/soc/codecs/lpass-va-macro.c",
        "clk_disable_unprepare(va->dcodec)",
    ),
    "0017-arm64-dts-qcom-add-sm8450-samsung-gts8wifi.patch": (
        "arch/arm64/boot/dts/qcom/sm8450-samsung-gts8wifi.dts",
        "samsung,gts8-csot-nt36523",
    ),
}


class Gts8WifiPatchTests(unittest.TestCase):
    def test_all_pmos_patches_present_and_well_formed(self):
        self.assertTrue(PATCH_DIR.is_dir(), f"Missing patch directory: {PATCH_DIR}")
        found = sorted(p.name for p in PATCH_DIR.glob("*.patch"))
        self.assertEqual(found, sorted(EXPECTED_PATCH_MARKERS.keys()))

        for name, markers in EXPECTED_PATCH_MARKERS.items():
            text = (PATCH_DIR / name).read_text(encoding="utf-8")
            self.assertIn("--- ", text, f"{name} missing unified diff header '--- '")
            self.assertIn("+++ ", text, f"{name} missing unified diff header '+++ '")
            self.assertIn("@@ ", text, f"{name} missing hunk header '@@ '")
            for marker in markers:
                self.assertIn(marker, text, f"{name} missing marker {marker!r}")

    def test_gts8wifi_patches_isolated_from_r8q_patch_dir(self):
        top_level_patches = [p.name for p in R8Q_PATCH_DIR.glob("*.patch")]
        for name in EXPECTED_PATCH_MARKERS:
            self.assertNotIn(
                name,
                top_level_patches,
                f"gts8wifi patch {name} must stay under patches/gts8wifi/, not top-level patches/",
            )

    def test_gts8wifi_defconfig_enables_pmos_patch_kconfigs(self):
        defconfig = DEFCONFIG_PATH.read_text(encoding="utf-8")
        for option in (
            "CONFIG_PINCTRL_LPASS_LPI=y",
            "CONFIG_PINCTRL_SM8450_LPASS_LPI=y",
            "CONFIG_REGULATOR_USERSPACE_CONSUMER=y",
            "CONFIG_IIO=y",
            "CONFIG_QCOM_SPMI_ADC5=y",
            "CONFIG_QCOM_SPMI_ADC_TM5=y",
            "CONFIG_I2C_ALGOBIT=y",
            "CONFIG_QCOM_PIL_INFO=y",
            "CONFIG_QCOM_Q6V5_COMMON=y",
            "CONFIG_QCOM_RPROC_COMMON=y",
            "CONFIG_QCOM_SYSMON=y",
            "CONFIG_QRTR=y",
            "CONFIG_QRTR_SMD=y",
            "CONFIG_ZRAM_BACKEND_ZSTD=y",
            "CONFIG_DRM_MSM=y",
            "CONFIG_DRM_AUX_BRIDGE=y",
            "CONFIG_DRM_AUX_HPD_BRIDGE=y",
            "CONFIG_DRM_PANEL_NOVATEK_NT36523=y",
            "CONFIG_F2FS_FS_COMPRESSION=y",
            "CONFIG_F2FS_FS_LZ4=y",
            "CONFIG_QCOM_PD_MAPPER=y",
            "CONFIG_INPUT_TOUCHSCREEN=y",
            "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS=y",
            "CONFIG_TYPEC_TCPM=y",
            "CONFIG_TYPEC_QCOM_PMIC=y",
            "CONFIG_TYPEC_MUX_FSA4480=y",
            "CONFIG_TYPEC_MUX_GPIO_SBU=y",
            "CONFIG_TYPEC_MUX_PS5169=y",
            "CONFIG_BATTERY_MAX17042=y",
            "CONFIG_MAX77705_CHARGER_MONITOR=y",
            "CONFIG_SM5440_CHARGER_MONITOR=y",
            "CONFIG_SND_SOC_QDSP6_APM=y",
            "CONFIG_SND_SOC_QDSP6_APM_DAI=y",
            "CONFIG_SND_SOC_QDSP6_APM_LPASS_DAI=y",
            "CONFIG_SND_SOC_QDSP6_PRM=y",
            "CONFIG_SND_SOC_QDSP6_PRM_LPASS_CLOCKS=y",
            "CONFIG_SND_SOC_LPASS_MACRO_COMMON=y",
            "CONFIG_SND_SOC_LPASS_VA_MACRO=y",
            "CONFIG_SND_SOC_CS35L45=y",
            "CONFIG_USB_DWC3_OF_SIMPLE=y",
            "# CONFIG_CRYPTO_DEV_QCOM_RNG is not set",
            "# CONFIG_BATTERY_QCOM_BATTMGR is not set",
        ):
            self.assertIn(option, defconfig)

        # Patch 0012 builds wacom-wez01.o via obj-y (no Kconfig symbol exists)
        self.assertNotIn("CONFIG_TOUCHSCREEN_WACOM_WEZ01=", defconfig)

    def test_build_kernel_gts8wifi_syntax_and_idempotent_patch_application(self):
        syntax = subprocess.run(
            ["sh", "-n", str(BUILD_SCRIPT)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            ksrc = tmp / "kernel"
            (ksrc / "scripts/kconfig").mkdir(parents=True)
            (ksrc / "arch/arm64/boot/dts/qcom").mkdir(parents=True)
            (ksrc / "Makefile").write_text("# stub\n", encoding="utf-8")
            (ksrc / "drivers").mkdir(parents=True)
            (ksrc / "drivers/demo.c").write_text("int mode = 0;\n", encoding="utf-8")

            merge_cfg = ksrc / "scripts/kconfig/merge_config.sh"
            merge_cfg.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            merge_cfg.chmod(merge_cfg.stat().st_mode | stat.S_IXUSR)

            pdir = tmp / "patches"
            pdir.mkdir()
            (pdir / "0001-edit-and-add.patch").write_text(
                "--- a/drivers/demo.c\n"
                "+++ b/drivers/demo.c\n"
                "@@ -1 +1 @@\n"
                "-int mode = 0;\n"
                "+int mode = 1;\n"
                "--- /dev/null\n"
                "+++ b/drivers/new_driver.c\n"
                "@@ -0,0 +1 @@\n"
                "+int new_driver_init(void) { return 0; }\n",
                encoding="utf-8",
            )

            # Stub make so the build script finishes cleanly after patch + config checks
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            stub_make = fake_bin / "make"
            stub_make.write_text(
                "#!/bin/sh\n"
                "set -eu\n"
                'case " $* " in\n'
                '  *" kernelrelease "*) echo "6.13.0-test-gts8wifi"; exit 0 ;;\n'
                '  *" defconfig "*) : > "${KERNEL_SRC}/.config"; exit 0 ;;\n'
                '  *" olddefconfig "*)\n'
                '    cat > "${KERNEL_SRC}/.config" <<EOF\n'
                "CONFIG_ARCH_QCOM=y\n"
                "CONFIG_DRM_SIMPLEDRM=y\n"
                "CONFIG_DRM_MSM=y\n"
                "CONFIG_DRM_MSM_DPU=y\n"
                "CONFIG_DRM_MSM_DSI=y\n"
                "CONFIG_DRM_PANEL_NOVATEK_NT36523=y\n"
                "CONFIG_SCSI_UFS_QCOM=y\n"
                "CONFIG_PHY_QCOM_QMP_UFS=y\n"
                "CONFIG_EXT4_FS=y\n"
                "CONFIG_F2FS_FS=y\n"
                "CONFIG_F2FS_FS_COMPRESSION=y\n"
                "CONFIG_F2FS_FS_LZ4=y\n"
                "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS=y\n"
                "CONFIG_BATTERY_MAX17042=y\n"
                "CONFIG_REGULATOR_USERSPACE_CONSUMER=y\n"
                "CONFIG_PINCTRL_SM8450_LPASS_LPI=y\n"
                "CONFIG_MAX77705_CHARGER_MONITOR=y\n"
                "CONFIG_SM5440_CHARGER_MONITOR=y\n"
                "CONFIG_TYPEC_MUX_PS5169=y\n"
                "EOF\n"
                "    exit 0 ;;\n"
                '  *" Image "*)\n'
                '    echo "img" > "${KERNEL_SRC}/arch/arm64/boot/Image"\n'
                '    echo "dtb" > "${KERNEL_SRC}/arch/arm64/boot/dts/qcom/sm8450-samsung-gts8wifi.dtb"\n'
                "    exit 0 ;;\n"
                "esac\n"
                "exit 0\n",
                encoding="utf-8",
            )
            stub_make.chmod(stub_make.stat().st_mode | stat.S_IXUSR)

            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env['PATH']}"
            env["KERNEL_SRC"] = str(ksrc)
            env["PATCH_DIR"] = str(pdir)
            env["INSTALL_TO_REPO"] = "0"
            env["STRICT_PATCHES"] = "1"

            first = subprocess.run(
                ["sh", str(BUILD_SCRIPT)],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertIn("Applying gts8wifi patch: 0001-edit-and-add.patch", first.stdout)
            self.assertEqual((ksrc / "drivers/demo.c").read_text(encoding="utf-8"), "int mode = 1;\n")
            self.assertTrue((ksrc / "drivers/new_driver.c").is_file())

            # Second run must detect the patch is already applied and skip cleanly
            second = subprocess.run(
                ["sh", str(BUILD_SCRIPT)],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertIn("Patch already applied; skipping 0001-edit-and-add.patch", second.stdout)

            # A broken patch under STRICT_PATCHES=1 must fail fast
            (pdir / "0002-broken.patch").write_text(
                "--- a/drivers/demo.c\n"
                "+++ b/drivers/demo.c\n"
                "@@ -1 +1 @@\n"
                "-int nonexistent = 99;\n"
                "+int nonexistent = 100;\n",
                encoding="utf-8",
            )
            strict_fail = subprocess.run(
                ["sh", str(BUILD_SCRIPT)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(strict_fail.returncode, 0)
            self.assertIn("failed to apply cleanly", strict_fail.stderr)

    def test_build_gts8wifi_kernel_workflow_configuration(self):
        wf_path = REPO_ROOT / ".github/workflows/build-gts8wifi-kernel.yml"
        self.assertTrue(wf_path.is_file(), f"Missing workflow: {wf_path}")
        wf = wf_path.read_text(encoding="utf-8")
        for required in (
            "name: Build gts8wifi Kernel",
            "workflow_dispatch:",
            'default: "bf1d29fced6e156dd6090a9b6600a8c44259c114"',
            "contents: write",
            "gcc-aarch64-linux-gnu",
            'FETCH_KERNEL: "1"',
            "sh devices/qcom/build-kernel-gts8wifi.sh",
            "tests/test_gts8wifi_blobs.py",
            "tests/test_gts8wifi_patches.py",
            "devices/qcom/blob/gts8wifi/Image.7z",
            "devices/qcom/blob/gts8wifi/kernel-modules.tar.gz",
            "devices/qcom/blob/gts8wifi/sm8450-samsung-gts8wifi.dtb",
            "devices/qcom/blob/gts8wifi/kernel.release",
        ):
            self.assertIn(required, wf)


if __name__ == "__main__":
    unittest.main()
