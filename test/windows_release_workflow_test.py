import unittest
from pathlib import Path

WORKFLOW = (Path(__file__).parents[1] / ".github" / "workflows" / "release.yml").read_text()


class WindowsReleaseWorkflowTest(unittest.TestCase):
    def test_macos_release_matrix_keeps_architecture_suffixes(self):
        self.assertIn('- arch: arm64\n            runner: xcode-27\n            suffix: ""', WORKFLOW)
        self.assertIn("- arch: x64\n            runner: xcode-27\n            suffix: -x64", WORKFLOW)
        self.assertIn("MACOS_SUFFIX: ${{ matrix.suffix }}", WORKFLOW)


if __name__ == "__main__":
    unittest.main()
