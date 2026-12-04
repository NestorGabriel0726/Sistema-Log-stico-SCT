"""Verify the complete checked-in iOS runner template before invoking Xcode."""
import json
import struct
from pathlib import Path

root = Path(__file__).resolve().parents[2] / "ios/Runner/Assets.xcassets"
for folder in ("AppIcon.appiconset", "LaunchImage.imageset"):
    catalog = root / folder
    images = json.loads((catalog / "Contents.json").read_text())["images"]
    assert images, f"Empty {folder}"
    for item in images:
        filename = item["filename"]
        assert Path(filename).name == filename
        data = (catalog / filename).read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n" and data[12:16] == b"IHDR", filename
        width, height = struct.unpack(">II", data[16:24])
        assert width > 0 and height > 0, filename
        if folder == "AppIcon.appiconset":
            scale = int(item["scale"].rstrip("x"))
            expected = tuple(int(float(x) * scale) for x in item["size"].split("x"))
            assert (width, height) == expected, (filename, width, height, expected)
    print(f"PASS: R3.6-E iOS {folder} complete")

# Flutter 3.50.1 template_manifest.json, app/ios.tmpl. README excluded;
# generated plugin registrants, Generated.xcconfig and ephemeral files are
# intentionally left to Flutter tooling rather than committed as stubs.
project = Path(__file__).resolve().parents[2]
required_files = (
    "ios/.gitignore",
    "ios/Flutter/AppFrameworkInfo.plist",
    "ios/Flutter/Debug.xcconfig",
    "ios/Flutter/Release.xcconfig",
    "ios/Runner.xcodeproj/project.pbxproj",
    "ios/Runner.xcodeproj/project.xcworkspace/contents.xcworkspacedata",
    "ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist",
    "ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/WorkspaceSettings.xcsettings",
    "ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme",
    "ios/Runner.xcworkspace/contents.xcworkspacedata",
    "ios/Runner.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist",
    "ios/Runner.xcworkspace/xcshareddata/WorkspaceSettings.xcsettings",
    "ios/Runner/AppDelegate.swift",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@1x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@2x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-20x20@3x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@1x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@2x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-29x29@3x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@1x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@2x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-40x40@3x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@2x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@3x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-76x76@1x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-76x76@2x.png",
    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-83.5x83.5@2x.png",
    "ios/Runner/Assets.xcassets/LaunchImage.imageset/Contents.json",
    "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png",
    "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@2x.png",
    "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png",
    "ios/Runner/Base.lproj/LaunchScreen.storyboard",
    "ios/Runner/Base.lproj/Main.storyboard",
    "ios/Runner/Info.plist",
    "ios/Runner/Runner-Bridging-Header.h",
    "ios/Runner/SceneDelegate.swift",
    "ios/RunnerTests/RunnerTests.swift",
)
for relative in required_files:
    path = project / relative
    assert path.is_file() and path.stat().st_size > 0, f"Missing iOS template input: {relative}"
header = project / "ios/Runner/Runner-Bridging-Header.h"
assert header.read_text().strip() == '#import "GeneratedPluginRegistrant.h"'
pbxproj = (project / "ios/Runner.xcodeproj/project.pbxproj").read_text()
assert 'SWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";' in pbxproj
print(f"PASS: R3.6-E iOS complete runner template ({len(required_files)} inputs) and plugin bridging header")
