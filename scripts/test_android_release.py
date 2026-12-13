"""Exercise Android release selection with local stand-ins for Flutter and the gateway."""
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


class AndroidRelease(unittest.TestCase):
    def setUp(self):
        main = runpy.run_path(str(Path(__file__).with_name("build-release.py")))["main"]
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.publish = Mock()
        main.__globals__.update(ROOT=self.root, run=Mock(), publish_android=self.publish)
        self.main = main
        apk = self.root / "client/build/app/outputs/flutter-apk/app-release.apk"
        apk.parent.mkdir(parents=True)
        apk.write_bytes(b"fixture")
        (self.root / "client/pubspec.yaml").write_text("version: 0.1.0+1")

    def test_only_universal_apk_after_success(self):
        with patch.object(sys, "argv", ["build-release.py", "--android-only"]):
            self.main()
        folder = self.root / "artifacts/v0.1.0"
        universal = folder / "CodexLink-v0.1.0-android-universal.apk"
        self.publish.assert_called_once_with(universal)
        self.assertIn(universal.name, (folder / "SHA256SUMS").read_text())
        self.assertEqual(universal.read_bytes(), b"fixture")
        calls = self.main.__globals__["run"].call_args_list
        self.assertFalse(any(c.args[0] == "dotnet" or "--split-per-abi" in c.args for c in calls))

    def test_no_upload_on_failure(self):
        self.main.__globals__["run"].side_effect = RuntimeError("test failed")
        with patch.object(sys, "argv", ["build-release.py", "--android-only"]):
            with self.assertRaises(RuntimeError):
                self.main()
        self.publish.assert_not_called()


if __name__ == "__main__":
    unittest.main()
