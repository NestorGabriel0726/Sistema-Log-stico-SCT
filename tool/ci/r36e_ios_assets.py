"""Verify the checked-in iOS asset catalogs before invoking Xcode."""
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
