"""Offline inventory of a local SCT build artifact. No network or writes."""
import argparse
import hashlib
import json
from pathlib import Path
import re


def inventory(platform, root, commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("commit must be a full lowercase Git SHA")
    root = Path(root)
    if root.is_symlink():
        raise ValueError("symlink artifact is not supported")
    if platform == "android":
        if not root.is_file() or root.suffix.lower() != ".apk":
            raise ValueError("Android artifact must be an APK file")
        paths = [(root.name, root)]
    elif platform in ("web", "windows"):
        if not root.is_dir():
            raise ValueError("Web/Windows artifact must be a directory")
        entries = list(root.rglob("*"))
        if any(p.is_symlink() for p in entries):
            raise ValueError("symlink inside artifact is not supported")
        paths = [(p.relative_to(root).as_posix(), p) for p in entries if p.is_file()]
    else:
        raise ValueError("unsupported platform")
    if not paths:
        raise ValueError("empty artifact")
    files = []
    for name, path in sorted(paths):
        digest = hashlib.sha256()
        size = 0
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(block)
                size += len(block)
        files.append({"path": name, "bytes": size, "sha256": digest.hexdigest()})
    return {"schema_version": 1, "platform": platform, "declared_source_commit": commit,
            "file_count": len(files), "total_bytes": sum(f["bytes"] for f in files),
            "files": files}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("android", "web", "windows"))
    parser.add_argument("artifact", type=Path)
    parser.add_argument("commit", help="declared source commit; not independently verified")
    args = parser.parse_args()
    try:
        result = inventory(args.platform, args.artifact, args.commit)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"Inventory failed: {exc}\n")
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
