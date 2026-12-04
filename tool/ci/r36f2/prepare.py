"""R3.6-F2 offline SDK build probe; mutate ONLY an exported disposable copy."""
import argparse
import re
from pathlib import Path
import xml.etree.ElementTree as ET

A = "{http://schemas.android.com/apk/res/android}"
T = "{http://schemas.android.com/tools}"
ET.register_namespace("android", A[1:-1])
ET.register_namespace("tools", T[1:-1])
FLAGS = {
    "firebase_messaging_auto_init_enabled": "false",
    "firebase_analytics_collection_enabled": "false",
    "firebase_analytics_collection_deactivated": "true",
    "firebase_messaging_installation_id_enabled": "true",
}
BLOCKED_PERMISSIONS = (
    "android.permission.INTERNET",
    "android.permission.POST_NOTIFICATIONS",
    "com.google.android.c2dm.permission.RECEIVE",
)
PROBE_ID = "com.projeto_nestor.transport_logistics.r36f2probe"


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected one template anchor: {old}")
    return source.replace(old, new, 1)


def patch_manifest(source):
    root = ET.fromstring(source)
    for name in BLOCKED_PERMISSIONS:
        for element in list(root.findall("uses-permission")):
            if element.get(A + "name") == name:
                root.remove(element)
        ET.SubElement(root, "uses-permission", {A + "name": name, T + "node": "remove"})
    app = root.find("application")
    if app is None:
        raise ValueError("Missing Android application")
    app.set(A + "label", "SCT SDK Probe - OFFLINE")
    for activity in app.findall("activity"):
        for intent in list(activity.findall("intent-filter")):
            actions = {e.get(A + "name") for e in intent.findall("action")}
            if "android.intent.action.MAIN" not in actions:
                activity.remove(intent)
    for name, value in FLAGS.items():
        for element in list(app.findall("meta-data")):
            if element.get(A + "name") == name:
                app.remove(element)
        ET.SubElement(app, "meta-data", {A + "name": name, A + "value": value, T + "replace": "android:value"})
    ET.SubElement(app, "provider", {
        A + "name": "com.google.firebase.provider.FirebaseInitProvider",
        T + "node": "remove",
    })
    return ET.tostring(root, encoding="unicode") + "\n"


def probe_gradle_properties(source):
    # The standard SCT runs with a small heap/metaspace on user hardware.
    # Only the isolated hosted build probe needs additional JVM memory.
    for old, new in (
        ("-Xmx1024m", "-Xmx3072m"),
        ("-XX:MaxMetaspaceSize=512m", "-XX:MaxMetaspaceSize=1536m"),
        ("-XX:ReservedCodeCacheSize=128m", "-XX:ReservedCodeCacheSize=256m"),
    ):
        source = replace_once(source, old, new)
    return source


def prepare(root, templates):
    root = root.resolve()
    # Never accept a checkout/worktree, even a nested directory.
    if any((parent / ".git").exists() for parent in (root, *root.parents)) or root == templates.resolve() or templates.resolve().is_relative_to(root):
        raise ValueError("Use an exported disposable copy outside the checkout")
    for name in ("google-services.json", "GoogleService-Info.plist", "firebase_options.dart"):
        if any(root.rglob(name)):
            raise ValueError(f"Unexpected provider configuration: {name}")
    pubspec = root / "pubspec.yaml"
    original = pubspec.read_text()
    if "firebase_core:" in original or "firebase_messaging:" in original:
        raise ValueError("Unexpected Firebase dependency in baseline")
    pubspec.write_text(replace_once(original, "\ndependencies:\n",
        "\ndependencies:\n  firebase_core: 5.2.0\n  firebase_messaging: 17.1.0\n"))
    gradle = root / "android/app/build.gradle.kts"
    source = gradle.read_text()
    source = replace_once(source, 'applicationId = "com.projeto_nestor.transport_logistics"',
        f'applicationId = "{PROBE_ID}"')
    source = replace_once(source, "minSdk = flutter.minSdkVersion", "minSdk = maxOf(24, flutter.minSdkVersion)")
    source = replace_once(source, 'signingConfig = signingConfigs.getByName("debug")',
        'signingConfig = signingConfigs.getByName("debug")\n            isMinifyEnabled = true\n            isShrinkResources = true')
    gradle.write_text(source)
    # CI-only memory setting; original SCT memory tuning unchanged.
    props = root / "android/gradle.properties"
    props.write_text(probe_gradle_properties(props.read_text()))
    main = root / "android/app/src/main/AndroidManifest.xml"
    main.write_text(patch_manifest(main.read_text()))
    # Debug/profile overlays must not restore network permissions.
    for variant in ("debug", "profile"):
        p = root / f"android/app/src/{variant}/AndroidManifest.xml"
        if p.exists():
            raise ValueError(f"Unexpected baseline overlay: {variant}")
        p.parent.mkdir(parents=True, exist_ok=True)
        overlay = ET.Element("manifest")
        for name in BLOCKED_PERMISSIONS:
            ET.SubElement(overlay, "uses-permission", {A + "name": name, T + "node": "remove"})
        p.write_text(ET.tostring(overlay, encoding="unicode") + "\n")
    for dest, template in (
        ("lib/r36f2_probe.dart", "probe.dart.in"),
        ("lib/r36f2_fid_surface.dart", "fid_surface.dart.in"),
        ("test/r36f2_sdk_probe_test.dart", "sdk_probe_test.dart.in"),
    ):
        target = root / dest
        if target.exists():
            raise ValueError(f"Unexpected probe destination {dest}")
        target.write_text((templates / template).read_text())
    print("PASS: R3.6-F2 isolated export, pinned candidates, inert entrypoint and disabled manifest")


def verify_manifest(file):
    root = ET.parse(file).getroot()
    if root.get("package") != PROBE_ID:
        raise ValueError("Wrong probe application ID")
    permissions = {e.get(A + "name") for e in root if e.tag.startswith("uses-permission")}
    if permissions.intersection(BLOCKED_PERMISSIONS):
        raise ValueError("Blocked permission present in packaged APK")
    sdk = root.find("uses-sdk")
    if sdk is None or int(sdk.get(A + "minSdkVersion", "0")) < 24:
        raise ValueError("Invalid minSdk")
    app = root.find("application")
    if app is None:
        raise ValueError("Missing application")
    meta = {e.get(A + "name"): e.get(A + "value") for e in app.findall("meta-data")}
    for name, value in FLAGS.items():
        if meta.get(name) != value:
            raise ValueError(f"Invalid packaged flag: {name}")
    for component in app.findall("provider"):
        if component.get(A + "name") == "com.google.firebase.provider.FirebaseInitProvider":
            raise ValueError("Automatic Firebase initializer present")
    for activity in app.findall("activity"):
        for intent in activity.findall("intent-filter"):
            if any(e.get(A + "name") == "android.intent.action.VIEW" for e in intent.findall("action")):
                raise ValueError("Probe must not claim production deep links")
    print("PASS: R3.6-F2 packaged APK isolated ID, flags, no network permission or initializer")


def lock_packages(file):
    # Pub lock format: package headers 2 spaces, fields 4 spaces.
    # Compare entire package stanza, including hosted hash and version.
    text = file.read_text()
    body = text.split("\npackages:\n", 1)[1].split("\nsdks:\n", 1)[0]
    chunks = re.split(r"(?m)^  ([a-zA-Z0-9_]+):\s*\n", body)
    if chunks[0].strip() or len(chunks) < 3:
        raise ValueError("Invalid pub lock")
    return dict(zip(chunks[1::2], (v.rstrip() for v in chunks[2::2])))


def version(stanza):
    match = re.search(r'(?m)^    version: "([^"]+)"$', stanza)
    if not match:
        raise ValueError("Invalid package version")
    return match.group(1)


def verify_sdk_baseline(committed, resolved):
    before, after = lock_packages(committed), lock_packages(resolved)
    # This exact delta was already observed in Flutter CI 187, without
    # Firebase, using the pinned Flutter 3.50.1 SDK. Fail on any new drift.
    expected = {
        "meta": ("1.18.3", "1.19.0"),
        "test_api": ("0.7.12", "0.7.14"),
        "vector_math": ("2.4.0", "2.4.4"),
    }
    changed = {k for k in before if before[k] != after.get(k)}
    if changed != set(expected) or after.keys() - before.keys() != {"listen"}:
        raise ValueError("Unexpected baseline SDK lock delta")
    for name, pair in expected.items():
        if (version(before[name]), version(after[name])) != pair:
            raise ValueError(f"Unexpected baseline SDK version: {name}")
    if version(after["listen"]) != "1.0.1":
        raise ValueError("Unexpected baseline listen version")
    print("PASS: R3.6-F2 pinned Flutter baseline lock delta matches CI 187")


def verify_lock(base, candidate):
    before, after = lock_packages(base), lock_packages(candidate)
    changed = sorted(k for k, value in before.items() if after.get(k) != value)
    if changed:
        raise ValueError("Existing package lock changed: " + ", ".join(changed))
    for name, version in (("firebase_core", "5.2.0"), ("firebase_messaging", "17.1.0")):
        if not re.search(r'(?m)^    version: "' + re.escape(version) + r'"$', after.get(name, "")):
            raise ValueError(f"Unexpected candidate version: {name}")
    print("PASS: R3.6-F2 resolved candidate lock preserves all baseline packages")
    print("R3.6-F2 new packages: " + ", ".join(sorted(after.keys() - before.keys())))


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    p = commands.add_parser("prepare")
    p.add_argument("root", type=Path)
    p.add_argument("templates", type=Path)
    p = commands.add_parser("verify-manifest")
    p.add_argument("file", type=Path)
    p = commands.add_parser("verify-sdk-baseline")
    p.add_argument("committed", type=Path)
    p.add_argument("resolved", type=Path)
    p = commands.add_parser("verify-lock")
    p.add_argument("baseline", type=Path)
    p.add_argument("candidate", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.root, args.templates)
    elif args.action == "verify-manifest":
        verify_manifest(args.file)
    elif args.action == "verify-sdk-baseline":
        verify_sdk_baseline(args.committed, args.resolved)
    else:
        verify_lock(args.baseline, args.candidate)


if __name__ == "__main__":
    main()
