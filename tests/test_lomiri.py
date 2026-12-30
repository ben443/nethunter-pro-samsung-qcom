from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]


class LomiriTests(unittest.TestCase):
    def test_include_packages_lomiri(self):
        content = (ROOT / "include/packages-lomiri.yaml").read_text()
        self.assertIn("recommends: false", content)
        for pkg in (
            "lightdm",
            "lomiri",
            "lomiri-desktop-session",
            "lomiri-greeter",
            "mir-platform-graphics-gbm-kms",
            "lomiri-keyboard",
            "lomiri-system-settings",
            "lomiri-terminal-app",
            "accountsservice",
            "nethunter",
        ):
            self.assertIn(f"- {pkg}", content)
        self.assertIn("greeter-hide-users=false", content)
        self.assertIn("systemctl disable getty@tty1.service || true", content)

    def test_all_device_families_have_lomiri_recipe(self):
        for family in ("amd64", "librem5", "qcom", "rockchip", "sunxi"):
            recipe = ROOT / f"devices/{family}/packages-lomiri.yaml"
            self.assertTrue(recipe.is_file(), f"Missing {recipe}")

        qcom = (ROOT / "devices/qcom/packages-lomiri.yaml").read_text()
        self.assertIn('{{ if ne $device "gts8wifi" }}', qcom)
        self.assertIn("- lomiri-camera-app", qcom)
        self.assertIn("- lomiri-dialer-app", qcom)
        self.assertIn("- lomiri-system-settings-cellular", qcom)

    def test_gts8wifi_lightdm_renderer_overlay(self):
        conf = (
            ROOT
            / "devices/qcom/overlays/gts8wifi/etc/systemd/system/lightdm.service.d/20-gts8wifi-renderer.conf"
        )
        self.assertTrue(conf.is_file())
        text = conf.read_text()
        self.assertIn("After=gts8wifi-gpu-setup.service", text)
        self.assertIn("EnvironmentFile=-/run/gts8wifi-renderer/lightdm.env", text)
        helper = (
            ROOT
            / "devices/qcom/overlays/gts8wifi/usr/lib/gts8wifi/configure-renderer.sh"
        ).read_text()
        self.assertIn("LIBGL_ALWAYS_SOFTWARE=1", helper)
        self.assertIn("MIR_MESA_KMS_DISABLE_MODESET_PROBE=1", helper)

    def test_setup_system_configures_lightdm_for_lomiri(self):
        text = (ROOT / "scripts/setup-system.sh").read_text()
        self.assertIn("command -v lightdm", text)
        self.assertIn("command -v lomiri", text)
        self.assertIn("systemctl enable lightdm.service", text)
        self.assertIn("mask_services phosh.service greetd.service gdm.service gdm3.service sddm.service", text)
        self.assertIn("write_plymouth_handoff_vt_dropin lightdm.service", text)
        self.assertNotIn("write_vt_ordering_dropin lightdm.service", text)
        self.assertIn("After=plymouth-start.service systemd-user-sessions.service", text)
        self.assertIn("Conflicts=getty@tty1.service", text)

    def test_build_upstream_and_workflow_list_lomiri(self):
        result = subprocess.run(
            [str(ROOT / "build-upstream.sh"), "--help"],
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertIn("phosh plasma-mobile lomiri", result.stdout)

        workflow = (ROOT / ".github/workflows/build-nethunter-pro.yml").read_text()
        self.assertIn("- lomiri", workflow)


if __name__ == "__main__":
    unittest.main()
