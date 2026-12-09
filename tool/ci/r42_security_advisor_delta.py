"""Compare local advisor warnings/errors without printing raw metadata."""
import collections
import json
import re
import sys
from pathlib import Path

SAFE = re.compile(r"^[a-zA-Z0-9_.-]{1,128}$")

def identifier(value):
    return value if isinstance(value, str) and SAFE.fullmatch(value) else "unclassified"

def collect(document):
    # Accept the CLI list and known JSON envelopes, never silently interpret
    # an unknown format as a clean security report.
    if isinstance(document, list):
        return document
    if isinstance(document, dict):
        # CLI 3.2.0 machine output uses success("db advisors", {results}).
        # Never accept an error envelope as a successful empty result.
        if document.get("success") is False or document.get("ok") is False or document.get("error"):
            raise ValueError("advisor error envelope")
        for key in ("lints", "issues", "advisors", "data", "result", "results"):
            if key in document:
                return collect(document[key])
    raise ValueError("unrecognized advisor JSON structure")

def load(path):
    records = collect(json.loads(Path(path).read_text()))
    result = collections.Counter()
    for record in records:
        if not isinstance(record, dict):
            raise ValueError("invalid advisor record")
        name = record.get("name") or record.get("code")
        level = str(record.get("level") or record.get("severity") or "").upper()
        if not isinstance(name, str) or level not in ("INFO", "WARN", "WARNING", "ERROR"):
            raise ValueError("unrecognized advisor name or severity")
        if level == "INFO":
            continue
        if level == "WARNING":
            level = "WARN"
        metadata = record.get("metadata") or {}
        if not isinstance(metadata, dict):
            raise ValueError("invalid advisor metadata")
        # The cache key is used internally to preserve object-level identity,
        # but is never printed. The remaining tuple catches older CLI output.
        # Machine mode emits the native camelCase AdvisorLint; text mode
        # uses the established snake_case field. Normalize both identities.
        cache_key = record.get("cacheKey", record.get("cache_key", ""))
        if not isinstance(cache_key, str):
            raise ValueError("invalid advisor identity")
        key = (name, level, cache_key,
               str(metadata.get("schema", "")), str(metadata.get("name", "")),
               str(metadata.get("type", "")))
        result[key] += 1
    return result

def main():
    try:
        before, after = map(load, sys.argv[1:])
        delta = after - before
        print(f"R42_ADVISOR before={sum(before.values())} after={sum(after.values())} new={sum(delta.values())}")
        # Baseline inventory for the final audit; never emit raw advisor
        # descriptions, cache keys or other potentially sensitive metadata.
        for (name, level, _, schema, obj, _), count in sorted(before.items()):
            print(f"R42_ADVISOR_BASELINE code={identifier(name)} level={level} schema={identifier(schema)} object={identifier(obj)} count={count}")
        for (name, level, _, schema, obj, _), count in sorted(delta.items()):
            print(f"R42_ADVISOR_NEW code={identifier(name)} level={level} schema={identifier(schema)} object={identifier(obj)} count={count}")
        if delta:
            print("::error::New local security advisor warnings/errors require review")
            return 1
        return 0
    except (ValueError, TypeError, OSError, KeyError):
        print("::error::Advisor JSON validation failed; raw payload withheld")
        return 1

if __name__ == "__main__":
    sys.exit(main())
