"""Unit tests for the offline probe's security and lock gates (stdlib only)."""
import tempfile
import unittest
from pathlib import Path
import xml.etree.ElementTree as ET

import prepare as p

MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android">
<uses-permission android:name="android.permission.INTERNET"/>
<application android:label="SCT"><activity android:name=".MainActivity">
<intent-filter><action android:name="android.intent.action.MAIN"/></intent-filter>
<intent-filter><action android:name="android.intent.action.VIEW"/>
<data android:scheme="com.projeto_nestor.transport_logistics"/></intent-filter>
</activity></application></manifest>"""

def package(name, version, dependency="direct main"):
    return (f"  {name}:\n    dependency: \"{dependency}\"\n"
            f"    description: {name}\n    source: hosted\n    version: \"{version}\"\n")


def lock(*packages):
    return "# generated fixture\npackages:\n" + "".join(packages) + 'sdks:\n  dart: ">=3.13.0 <4.0.0"\n'


class ProbeTests(unittest.TestCase):
    def test_probe_gradle_memory_only_changes_exact_jvm_limits(self):
        original = ("org.gradle.jvmargs=-Xmx1024m -XX:MaxMetaspaceSize=512m "
                    "-XX:ReservedCodeCacheSize=128m -XX:+HeapDumpOnOutOfMemoryError "
                    "-Dfile.encoding=UTF-8\norg.gradle.workers.max=1\n"
                    "org.gradle.parallel=false\nkotlin.compiler.execution.strategy=in-process\n")
        expected = original.replace("-Xmx1024m", "-Xmx3072m").replace(
            "MaxMetaspaceSize=512m", "MaxMetaspaceSize=1536m").replace(
            "ReservedCodeCacheSize=128m", "ReservedCodeCacheSize=256m")
        self.assertEqual(p.probe_gradle_properties(original), expected)
        with self.assertRaises(ValueError):
            p.probe_gradle_properties(original.replace("MaxMetaspaceSize=512m", "MaxMetaspaceSize=256m"))

    def test_manifest_removes_real_links_and_flags(self):
        root = ET.fromstring(p.patch_manifest(MANIFEST))
        app = root.find("application")
        self.assertEqual(app.get(p.A + "label"), "SCT SDK Probe - OFFLINE")
        self.assertEqual(len(app.findall("activity/intent-filter")), 1)
        self.assertEqual({e.get(p.A+"name"): e.get(p.A+"value") for e in app.findall("meta-data")}, p.FLAGS)
        self.assertEqual({e.get(p.A+"name") for e in root.findall("uses-permission") if e.get(p.T+"node") == "remove"}, set(p.BLOCKED_PERMISSIONS))
        self.assertEqual(app.find("provider").get(p.T+"node"), "remove")

    def test_packaged_manifest_gate_denies_network_auto_init_and_wrong_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            f = Path(tmp) / "manifest.xml"
            root = ET.fromstring(p.patch_manifest(MANIFEST))
            root.set("package", p.PROBE_ID)
            ET.SubElement(root, "uses-sdk", {p.A+"minSdkVersion": "24"})
            for element in list(root.findall("uses-permission")):
                root.remove(element)
            app = root.find("application")
            app.remove(app.find("provider"))
            def verify():
                f.write_text(ET.tostring(root, encoding="unicode"))
                p.verify_manifest(f)
            verify()
            perm = ET.SubElement(root, "uses-permission", {p.A+"name": "android.permission.INTERNET"})
            with self.assertRaises(ValueError):
                verify()
            root.remove(perm)
            flag = next(e for e in app.findall("meta-data") if e.get(p.A+"name") == "firebase_messaging_auto_init_enabled")
            flag.set(p.A+"value", "true")
            with self.assertRaises(ValueError):
                verify()
            flag.set(p.A+"value", "false")
            root.set("package", "com.projeto_nestor.transport_logistics")
            with self.assertRaises(ValueError):
                verify()

    def test_lock_exact_preservation(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)/"base.lock"
            candidate = Path(tmp)/"candidate.lock"
            old = package("supabase_flutter", "2.18.3")
            new = package("firebase_core","5.2.0") + package("firebase_messaging","17.1.0")
            base.write_text(lock(old))
            candidate.write_text(lock(new, old))
            p.verify_lock(base, candidate)
            candidate.write_text(lock(new, package("supabase_flutter","3.0.0")))
            with self.assertRaises(ValueError):
                p.verify_lock(base, candidate)

    def test_sdk_baseline_allows_only_confirmed_flutter_delta(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "base.lock"
            resolved = Path(tmp) / "resolved.lock"
            supabase = package("supabase_flutter", "2.18.3")
            base.write_text(lock(supabase, package("meta", "1.18.3"),
                package("test_api", "0.7.12"), package("vector_math", "2.4.0")))
            stable = lock(supabase, package("meta", "1.19.0"),
                package("test_api", "0.7.14"), package("vector_math", "2.4.4"),
                package("listen", "1.0.1"))
            resolved.write_text(stable)
            p.verify_sdk_baseline(base, resolved)
            resolved.write_text(stable.replace('version: "2.18.3"', 'version: "3.0.0"'))
            with self.assertRaises(ValueError):
                p.verify_sdk_baseline(base, resolved)

    def test_export_guard_refuses_checkout(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/".git").mkdir()
            with self.assertRaises(ValueError):
                p.prepare(root, root/"templates")


if __name__ == "__main__":
    unittest.main()
