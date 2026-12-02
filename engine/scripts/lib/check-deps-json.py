#!/usr/bin/env python3
"""Assert every download in checksums/deps.json is fully pinned.

Used by scripts/self-test.sh: an unpinned dependency is an M2 failure, so it
should break a test rather than only a review.
"""
import json
import re
import sys

path = sys.argv[1]
manifest = json.load(open(path))
downloads = manifest.get("downloads") or []
if not downloads:
    sys.exit("no downloads pinned")

seen = set()
for d in downloads:
    name = d.get("id", "<unnamed>")
    if not re.fullmatch(r"[0-9a-f]{64}", d.get("sha256", "")):
        sys.exit(f"{name}: sha256 is not a 64-hex-digit digest")
    if not d.get("url", "").startswith("https://"):
        sys.exit(f"{name}: url is not https")
    if not isinstance(d.get("size_bytes"), int) or d["size_bytes"] <= 0:
        sys.exit(f"{name}: size_bytes missing or not a positive integer")
    if not d.get("version"):
        sys.exit(f"{name}: no version pinned")
    if name in seen:
        sys.exit(f"{name}: duplicate id")
    seen.add(name)
print(f"{len(downloads)} downloads pinned")
