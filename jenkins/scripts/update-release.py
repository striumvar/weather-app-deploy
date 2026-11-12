#!/usr/bin/env python3
"""Set the image tag in an environment's release-state file; print the tag it replaces.

usage: update-release.py ENVIRONMENT VALUES_FILE IMAGE_TAG
  production: production-v<version> in values-production.yaml
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

TAG_PREFIX = {"production": "production-v"}


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: {message}")


try:
    _, environment, values_arg, image_tag = sys.argv
except ValueError:
    fail("usage: update-release.py ENVIRONMENT VALUES_FILE IMAGE_TAG")

if environment not in TAG_PREFIX:
    fail(f"unknown environment: {environment}")
prefix = TAG_PREFIX[environment]
if not re.fullmatch(re.escape(prefix) + r"[0-9]+(?:\.[0-9]+){1,2}", image_tag):
    fail(f"invalid {environment} tag: {image_tag}")

values_path = Path(values_arg)
content = values_path.read_text(encoding="utf-8")
match = re.search(r'(?m)^image:\n  tag:\s*"([^"]+)"\s*$', content)
if not match:
    fail("could not find image.tag")

def version(tag: str) -> tuple[int, ...]:
    """Version numbers of a tag such as production-v5.0.20."""
    return tuple(int(part) for part in tag.rsplit("v", 1)[1].split("."))


current = match.group(1)
if re.fullmatch(re.escape(prefix) + r"[0-9]+(?:\.[0-9]+){1,2}", current) and version(current) > version(image_tag):
    fail(f"{current} is newer than {image_tag}; not replacing it (another release landed)")

# Only the tag line changes: the rest of the file (environment settings) stays as it is.
values_path.write_text(
    content[: match.start(1)] + image_tag + content[match.end(1):],
    encoding="utf-8",
)
print(match.group(1))
