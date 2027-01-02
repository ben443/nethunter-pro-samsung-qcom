from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
ALL_ENVIRONMENTS = ("phosh", "plasma-mobile", "lomiri", "gnome", "plasma-desktop", "xfce")
ALL_FAMILIES = ("amd64", "librem5", "qcom", "rockchip", "sunxi")


class DesktopEnvironmentsTests(unittest.TestCase):
    def test_all_environments_have_include_and_device_family_recipes(self):
        for env in ALL_ENVIRONMENTS:
            inc = ROOT / f"include/packages-{env}.yaml"
            self.assertTrue(inc.is_file(), f"Missing {inc}")
            content = inc.read_text()
            self.assertIn("systemctl disable getty@tty1.service", content)
            self.assertIn("- nethunter", content)
            for family in ALL_FAMILIES:
                recipe = ROOT / f"devices/{family}/packages-{env}.yaml"
                self.assertTrue(recipe.is_file(), f"Missing {recipe}")

    def test_plasma_mobile_boot_and_tablet_fixes(self):
        inc = (ROOT / "include/packages-plasma-mobile.yaml").read_text()
        for pkg in (
            "mobian-plasma-mobile",
            "greetd",
            "phrog",
            "plasma-keyboard",
            "qml6-module-qtquick-virtualkeyboard",
            "dbus-user-session",
            "polkitd",
            "libgl1-mesa-dri",
            "nethunter",
        ):
            self.assertIn(f"- {pkg}", inc)
        self.assertIn("systemctl mask plasma-mobile.service || true", inc)
        self.assertIn("systemctl disable getty@tty1.service || true", inc)

        qcom = (ROOT / "devices/qcom/packages-plasma-mobile.yaml").read_text()
        self.assertIn('{{ if eq $device "gts8wifi" }}', qcom)
        self.assertIn("- plasma-mobile-tablet", qcom)
        self.assertIn("- mobian-plasma-mobile-phone", qcom)

        overlay = (
            ROOT
            / "devices/qcom/overlays/gts8wifi/etc/systemd/system/greetd.service.d/20-gts8wifi-renderer.conf"
        )
        self.assertTrue(overlay.is_file())
        overlay_text = overlay.read_text()
        self.assertIn("After=gts8wifi-gpu-setup.service", overlay_text)
        self.assertIn("EnvironmentFile=-/run/gts8wifi-renderer/greetd.env", overlay_text)

    def test_lomiri_boot_compatibility_fixes(self):
        inc = (ROOT / "include/packages-lomiri.yaml").read_text()
        for pkg in ("dbus-user-session", "polkitd", "libgl1-mesa-dri"):
            self.assertIn(f"- {pkg}", inc)
        self.assertIn("/etc/lightdm/lightdm.conf.d/50-lomiri.conf", inc)
        self.assertIn("greeter-session=lomiri-greeter", inc)
        self.assertIn("user-session=lomiri", inc)

    def test_gnome_tablet_environment_and_gts8wifi_overlay(self):
        inc = (ROOT / "include/packages-gnome.yaml").read_text()
        for pkg in (
            "gdm3",
            "gnome-shell",
            "gnome-session",
            "gnome-control-center",
            "iio-sensor-proxy",
            "dbus-user-session",
            "polkitd",
            "libgl1-mesa-dri",
            "xwayland",
            "nethunter",
        ):
            self.assertIn(f"- {pkg}", inc)
        self.assertIn("WaylandEnable=true", inc)

        overlay = (
            ROOT
            / "devices/qcom/overlays/gts8wifi/etc/systemd/system/gdm.service.d/20-gts8wifi-renderer.conf"
        )
        self.assertTrue(overlay.is_file())
        overlay_text = overlay.read_text()
        self.assertIn("After=gts8wifi-gpu-setup.service", overlay_text)
        self.assertIn("EnvironmentFile=-/run/gts8wifi-renderer/gdm.env", overlay_text)

    def test_plasma_desktop_tablet_environment_and_gts8wifi_overlay(self):
        inc = (ROOT / "include/packages-plasma-desktop.yaml").read_text()
        for pkg in (
            "kde-plasma-desktop",
            "kwin-wayland",
            "sddm",
            "sddm-theme-breeze",
            "plasma-keyboard",
            "qt6-virtualkeyboard-plugin",
            "qml6-module-qtquick-virtualkeyboard",
            "pipewire-pulse",
            "wireplumber",
            "kscreen",
            "iio-sensor-proxy",
            "dbus-user-session",
            "polkitd",
            "libgl1-mesa-dri",
            "mesa-vulkan-drivers",
            "xwayland",
            "nethunter",
        ):
            self.assertIn(f"- {pkg}", inc)
        self.assertIn("/etc/sddm.conf.d/10-wayland.conf", inc)
        self.assertIn("Current=breeze", inc)
        self.assertIn("DisplayServer=wayland", inc)
        self.assertIn("InputMethod=qtvirtualkeyboard", inc)

        qcom = (ROOT / "devices/qcom/packages-plasma-desktop.yaml").read_text()
        self.assertIn('{{ if eq $device "gts8wifi" }}', qcom)
        for pkg in ("kate", "ark", "gwenview", "plasma-systemmonitor", "breeze-gtk-theme", "exfatprogs"):
            self.assertIn(f"- {pkg}", qcom)

        overlay = (
            ROOT
            / "devices/qcom/overlays/gts8wifi/etc/systemd/system/sddm.service.d/20-gts8wifi-renderer.conf"
        )
        self.assertTrue(overlay.is_file())
        overlay_text = overlay.read_text()
        self.assertIn("After=gts8wifi-gpu-setup.service", overlay_text)
        self.assertIn("EnvironmentFile=-/run/gts8wifi-renderer/sddm.env", overlay_text)

    def test_xfce_tablet_environment(self):
        inc = (ROOT / "include/packages-xfce.yaml").read_text()
        for pkg in (
            "xfce4",
            "onboard",
            "onboard-data",
            "lightdm",
            "lightdm-gtk-greeter",
            "xserver-xorg-core",
            "xserver-xorg-input-libinput",
            "xserver-xorg-video-fbdev",
            "dbus-user-session",
            "polkitd",
            "libgl1-mesa-dri",
            "nethunter",
        ):
            self.assertIn(f"- {pkg}", inc)
        self.assertIn("/etc/lightdm/lightdm.conf.d/50-xfce.conf", inc)
        self.assertIn("greeter-session=lightdm-gtk-greeter", inc)
        self.assertIn("user-session=xfce", inc)
        self.assertIn("greeter-hide-users=false", inc)
        self.assertIn("/etc/lightdm/lightdm-gtk-greeter.conf.d/50-onboard.conf", inc)
        self.assertIn("keyboard=onboard", inc)

    def test_setup_system_supports_all_display_managers(self):
        text = (ROOT / "scripts/setup-system.sh").read_text()
        self.assertIn("systemctl enable phosh.service", text)
        self.assertIn("systemctl enable greetd.service", text)
        self.assertIn("systemctl enable lightdm.service", text)
        self.assertIn("command -v startxfce4", text)
        self.assertIn("systemctl enable gdm3.service", text)
        self.assertIn("systemctl enable gdm.service", text)
        self.assertIn("systemctl enable sddm.service", text)
        self.assertIn("write_plymouth_handoff_vt_dropin lightdm.service", text)
        self.assertIn("write_plymouth_handoff_vt_dropin gdm.service", text)
        self.assertNotIn("write_vt_ordering_dropin lightdm.service", text)
        self.assertNotIn("write_vt_ordering_dropin gdm.service", text)
        self.assertIn("write_vt_ordering_dropin greetd.service", text)
        self.assertIn("write_vt_ordering_dropin sddm.service", text)
        self.assertIn("set_display_manager_service lightdm.service /usr/sbin/lightdm", text)
        self.assertIn("set_display_manager_service gdm3.service /usr/sbin/gdm3", text)
        self.assertIn("set_display_manager_service gdm.service /usr/sbin/gdm3", text)
        self.assertIn("set_display_manager_service sddm.service /usr/bin/sddm", text)
        self.assertIn("rm -f /etc/systemd/system/display-manager.service", text)
        self.assertIn("/usr/share/plymouth/themes/kali/kali.plymouth", text)
        self.assertIn("/usr/share/plymouth/themes/mobian/mobian.plymouth", text)
        self.assertIn("systemctl set-default graphical.target", text)

    def test_build_upstream_and_workflow_list_all_environments(self):
        result = subprocess.run(
            [str(ROOT / "build-upstream.sh"), "--help"],
            check=True,
            capture_output=True,
            text=True,
        )
        for env in ALL_ENVIRONMENTS:
            self.assertIn(env, result.stdout)

        workflow = (ROOT / ".github/workflows/build-nethunter-pro.yml").read_text()
        for env in ALL_ENVIRONMENTS:
            self.assertIn(f"- {env}", workflow)
        self.assertNotIn("matrix:", workflow)
        self.assertIn("os_edition:", workflow)
        self.assertIn("- nethunterpro", workflow)
        self.assertIn("- cerberusOS", workflow)
        self.assertIn("build_script:", workflow)
        self.assertIn("- build.sh", workflow)
        self.assertIn("- build-upstream.sh", workflow)
        self.assertIn("sudo ./build-upstream.sh", workflow)
        self.assertIn("*{prefix}-*.boot-gts8wifi.img", workflow)
        self.assertIn(
            "name: ${{ steps.args.outputs.edition }}-bootimg-${{ inputs.device }}-${{ inputs.environment }}-${{ github.run_number }}",
            workflow,
        )
        self.assertIn(
            "name: ${{ steps.args.outputs.edition }}-rootfs-${{ inputs.device }}-${{ inputs.environment }}-${{ github.run_number }}",
            workflow,
        )
        self.assertIn("path: workflow-artifacts/bootimg", workflow)
        self.assertIn("path: workflow-artifacts/rootfs", workflow)


if __name__ == "__main__":
    unittest.main()
