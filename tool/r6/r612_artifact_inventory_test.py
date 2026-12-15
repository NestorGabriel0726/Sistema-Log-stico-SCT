import hashlib
from pathlib import Path
import tempfile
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


if __name__ == "__main__":
    unittest.main(verbosity=2)
