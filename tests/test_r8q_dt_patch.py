import pathlib
import re
import subprocess
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
PATCH_PATH = (
    REPO_ROOT
    / "devices"
    / "qcom"
    / "kernel"
    / "patches"
    / "0001-arm64-dts-qcom-sm8250-samsung-common-r8q-display-fix.patch"
)
BUILD_SCRIPT = REPO_ROOT / "devices" / "qcom" / "build-kernel-r8q.sh"
DTB_PATH = REPO_ROOT / "devices" / "qcom" / "sm8250-samsung-r8q.dtb"


class R8qDtPatchTests(unittest.TestCase):
    def test_display_fix_patch_contents(self):
        self.assertTrue(PATCH_PATH.is_file(), f"Missing patch: {PATCH_PATH}")
        text = PATCH_PATH.read_text(encoding="utf-8")
        self.assertIn("arch/arm64/boot/dts/qcom/sm8250-samsung-common.dtsi", text)
        self.assertIn("power-domains = <&dispcc MDSS_GDSC>;", text)
        self.assertIn("panel = <&fb_panel>;", text)
        self.assertIn("fb_panel: panel-info { width-mm = <68>; height-mm = <151>; };", text)

        match = re.search(r"protected-clocks\s*=\s*<([^>]+)>;", text)
        self.assertIsNotNone(match, "Missing protected-clocks property in DT patch")
        clocks = {int(value) for value in match.group(1).split()}
        self.assertEqual(clocks, set(range(58)))

    def test_premade_dtb_contains_display_fix_markers(self):
        self.assertTrue(DTB_PATH.is_file(), f"Missing premade DTB: {DTB_PATH}")
        data = DTB_PATH.read_bytes()
        for marker in (b"framebuffer@9c000000", b"panel-info", b"protected-clocks"):
            self.assertIn(marker, data, f"Missing marker {marker!r} in {DTB_PATH}")

    def test_build_kernel_r8q_syntax(self):
        result = subprocess.run(
            ["sh", "-n", str(BUILD_SCRIPT)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
