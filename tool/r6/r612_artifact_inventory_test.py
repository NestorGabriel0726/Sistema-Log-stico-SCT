import hashlib
import json
from pathlib import Path
import tempfile
import subprocess
import sys
import unittest

from r612_artifact_inventory import inventory

SHA = "a" * 40


class ArtifactInventoryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_apk_exact_bytes(self):
        apk = self.root / "app.apk"
        apk.write_bytes(b"synthetic apk")
        result = inventory("android", apk, SHA)
        self.assertEqual(result["files"], [{"path": "app.apk", "bytes": 13,
                                           "sha256": hashlib.sha256(b"synthetic apk").hexdigest()}])
        self.assertEqual(result["declared_source_commit"], SHA)

    def test_web_sorted_recursive_relative_paths(self):
        (self.root / "assets").mkdir()
        (self.root / "index.html").write_bytes(b"abc")
        (self.root / "assets" / "z.bin").write_bytes(b"1234")
        result = inventory("web", self.root, SHA)
        self.assertEqual([f["path"] for f in result["files"]], ["assets/z.bin", "index.html"])
        self.assertEqual(result["file_count"], 2)
        self.assertEqual(result["total_bytes"], 7)
        self.assertEqual(result, inventory("web", self.root, SHA))

    def test_windows_changed_content_changes_digest(self):
        path = self.root / "app.exe"
        path.write_bytes(b"a")
        before = inventory("windows", self.root, SHA)
        path.write_bytes(b"b")
        after = inventory("windows", self.root, SHA)
        self.assertNotEqual(before["files"][0]["sha256"], after["files"][0]["sha256"])
        self.assertEqual(before["total_bytes"], after["total_bytes"])

    def test_empty_directory_rejected(self):
        with self.assertRaisesRegex(ValueError, "empty artifact"):
            inventory("web", self.root, SHA)

    def test_wrong_platform_artifact_rejected(self):
        with self.assertRaisesRegex(ValueError, "APK file"):
            inventory("android", self.root, SHA)

    def test_short_commit_rejected(self):
        with self.assertRaisesRegex(ValueError, "full lowercase Git SHA"):
            inventory("web", self.root, "abc")


    def test_multiblock_binary_with_empty_file(self):
        payload = bytes(range(256)) * 4097
        (self.root / "large.bin").write_bytes(payload)
        (self.root / "empty.bin").write_bytes(b"")
        result = inventory("web", self.root, SHA)
        self.assertEqual(result["total_bytes"], len(payload))
        self.assertEqual(result["files"], [
            {"path": "empty.bin", "bytes": 0,
             "sha256": hashlib.sha256(b"").hexdigest()},
            {"path": "large.bin", "bytes": len(payload),
             "sha256": hashlib.sha256(payload).hexdigest()},
        ])

    def test_same_build_in_two_locations_has_same_inventory(self):
        for name in ("first", "second"):
            directory = self.root / name
            directory.mkdir()
            (directory / "index.html").write_bytes(b"same build")
        self.assertEqual(inventory("web", self.root / "first", SHA),
                         inventory("web", self.root / "second", SHA))

    def test_cli_success_outputs_json(self):
        apk = self.root / "app.apk"
        apk.write_bytes(b"synthetic apk")
        script = Path(__file__).with_name("r612_artifact_inventory.py")
        result = subprocess.run([sys.executable, str(script), "android",
                                 str(apk), SHA], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(json.loads(result.stdout), inventory("android", apk, SHA))

    def test_cli_failure_does_not_output_inventory(self):
        script = Path(__file__).with_name("r612_artifact_inventory.py")
        result = subprocess.run([sys.executable, str(script), "web",
                                 str(self.root), SHA], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("empty artifact", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
