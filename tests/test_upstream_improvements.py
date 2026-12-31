import os
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]


class UpstreamImprovementsTests(unittest.TestCase):
    def test_fossfrog_repo_is_pinned_and_deprioritized(self):
        content = (ROOT / "include/packages-base.yaml").read_text()
        self.assertIn("26537e88a5b003bd56b095a74c8b98ddc5e6b8cc", content)
        self.assertIn("Pin-Priority: 100", content)
        self.assertIn("apt-get install --fix-broken -y", content)
        self.assertNotIn("curl -fsSL https://repo.fossfrog.in/setup.sh | sudo bash", content)
        self.assertIn("- openssh-server", content)
        self.assertIn("- nano", content)

    def test_rootfs_yaml_extra_packages_and_gating(self):
        content = (ROOT / "rootfs.yaml").read_text()
        self.assertIn('{{- $hostname := or .hostname "cerberus" -}}', content)
        self.assertIn('{{- $packages := or .packages "" -}}', content)
        self.assertIn('{{ if eq $contrib "true" }}', content)
        self.assertIn('{{ if eq $nonfree "true" }}', content)
        self.assertIn('{{ if ne $packages "" }}', content)
        self.assertIn("packages: [ {{ $packages }} ]", content)
        self.assertIn('{{- $os_edition := or .os_edition "cerberusos" -}}', content)
        self.assertIn('{{ if eq $os_edition "cerberusos" }}', content)
        self.assertIn("overlays/cerberus-cyan/", content)
        self.assertIn("dconf update", content)
        self.assertIn("scripts/setup-system.sh {{ $hostname }} {{ $os_edition }}", content)
        self.assertIn("chmod 700 /home/{{ $username }}/.ssh", content)

        setup_system = (ROOT / "scripts/setup-system.sh").read_text()
        self.assertIn('OS_EDITION="${2:-cerberusos}"', setup_system)
        self.assertIn('if [ "${OS_EDITION}" = "cerberusos" ] && [ -f /etc/os-release ]; then', setup_system)

    def test_extract_parts_uses_artifactdir(self):
        content = (ROOT / "devices/qcom/extract-parts.sh").read_text()
        self.assertIn('[ -n "${ARTIFACTDIR}" ] || exit 1', content)
        self.assertIn('cd "${ARTIFACTDIR}"', content)

    def test_losetup_root_img_creates_loop_node_and_stays_nonfatal(self):
        content = (
            ROOT / "devices/qcom/initramfs-tools/scripts/init-premount/losetup_root_img"
        ).read_text()
        self.assertNotIn("\nset -e\n", content)
        self.assertIn('mknod "${LOOP}" b 7 "${LOOP##*loop}"', content)
        self.assertIn('MNTDIR="/run/rootimg-mnt"', content)
        self.assertIn("WAITED=$((WAITED + 1))", content)

    def test_build_upstream_help_and_samsung_targets(self):
        result = subprocess.run(
            [str(ROOT / "build-upstream.sh"), "--help"],
            check=True,
            capture_output=True,
            text=True,
        )
        out = result.stdout
        for expected in ("r8q", "gts8wifi", "sm8450", "sm7325", "wip", "cerberus", "--packages", "--edition", "nethunterpro", "cerberusos"):
            self.assertIn(expected, out)

        script = (ROOT / "build-upstream.sh").read_text()
        self.assertIn('mkdir -pv "${SCRATCHPAD_DIR}/"', script)
        self.assertIn('OUT_FILENAME="kali-nethunterpro-${VERSION}-${VARIANT,,}-${_desktop,,}-${ARCH,,}"', script)
        self.assertIn('OUT_FILENAME="cerberusos-${VERSION}-${VARIANT,,}-${_desktop,,}-${ARCH,,}"', script)
        self.assertIn('[ "${VARIANT}" = "qcom-wip" ] && VARIANT="wip"', script)

    def test_build_sh_supports_packages_and_all_qcom_targets(self):
        script = (ROOT / "build.sh").read_text()
        self.assertIn("\nminiramfs=\n", script)
        self.assertIn("O:", script)
        self.assertIn("P:", script)
        self.assertIn("-t os_edition:${os_edition}", script)
        self.assertIn('run_debos rootfs.yaml', script)
        self.assertIn('-t "packages:${packages_formatted}"', script)
        self.assertIn('[ -f "${file}" ] || continue', script)
        for target in ("sc7280", "sm7150", "sm7325", "sm8450", "gts8wifi", "r8q", "qcom-wip"):
            self.assertIn(f'"{target}"', script)

    def test_container_build_files_exist_and_include_qcom_tools(self):
        dockerfile = ROOT / "Dockerfile"
        wrapper = ROOT / "build-in-container.sh"
        self.assertTrue(dockerfile.is_file())
        self.assertTrue(wrapper.is_file())
        self.assertTrue(os.access(wrapper, os.X_OK))

        df_text = dockerfile.read_text()
        for pkg in (
            "debos",
            "yq",
            "android-sdk-libsparse-utils",
            "mkbootimg",
            "bmap-tools",
            "squashfs-tools-ng",
            "7zip",
            "device-tree-compiler",
            "python3",
        ):
            self.assertIn(pkg, df_text)

        wrapper_text = wrapper.read_text()
        self.assertIn("--legacy", wrapper_text)
        self.assertIn('BUILD_SCRIPT="build.sh"', wrapper_text)
        self.assertIn('if [ "${BUILD_SCRIPT}" = "build-upstream.sh" ]; then', wrapper_text)


if __name__ == "__main__":
    unittest.main()
