#!/usr/bin/env python3
"""Decide whether a push may ship as a Shorebird patch.

Ohda policy is deliberately stricter than Shorebird's maximum capability:
only Dart code under lib/ may patch. Native code, assets, dependencies,
pubspec/shorebird config, or a version bump require a full release.
Docs/tests/backend/CI files do not ship in the APK and do not block a patch
when they accompany a Dart-only app change.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys

BLOCKED_PREFIXES = (
    "android/",
    "ios/",
    "macos/",
    "windows/",
    "linux/",
    "web/",
    "assets/",
)
BLOCKED_FILES = {
    "pubspec.yaml",
    "pubspec.lock",
    "shorebird.yaml",
}


def classify(files: list[str]) -> dict:
    normalized = [f.strip().replace("\\", "/").lstrip("./") for f in files if f.strip()]
    dart_files = [f for f in normalized if f.startswith("lib/") and f.endswith(".dart")]
    blocked: list[str] = []
    for path in normalized:
        if path in BLOCKED_FILES or path.startswith(BLOCKED_PREFIXES):
            blocked.append(path)
        elif path.startswith("lib/") and not path.endswith(".dart"):
            blocked.append(path)

    if blocked:
        return {
            "patchable": False,
            "reason": "native_assets_or_dependencies_changed",
            "message": "التغيير فيه native/assets/dependencies أو إعداد إصدار، فلازم إصدار كامل مش باتش.",
            "dart_files": dart_files,
            "blocked_files": blocked,
        }
    if not dart_files:
        return {
            "patchable": False,
            "reason": "no_dart_changes",
            "message": "مفيش تعديل Dart في lib/، فمفيش باتش يتنشر.",
            "dart_files": [],
            "blocked_files": [],
        }
    return {
        "patchable": True,
        "reason": "dart_only",
        "message": "التعديل Dart فقط في lib/، ينفع باتش Shorebird.",
        "dart_files": dart_files,
        "blocked_files": [],
    }


def changed_files(base: str, head: str) -> list[str]:
    if not base or set(base) == {"0"}:
        base = f"{head}^"
    result = subprocess.run(
        ["git", "diff", "--name-only", base, head],
        check=True,
        text=True,
        stdout=subprocess.PIPE,
    )
    return result.stdout.splitlines()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default="")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--files", nargs="*", default=None)
    parser.add_argument("--github-output", default="")
    args = parser.parse_args()

    files = args.files if args.files is not None else changed_files(args.base, args.head)
    result = classify(files)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as handle:
            handle.write(f"patchable={str(result['patchable']).lower()}\n")
            handle.write(f"reason={result['reason']}\n")
            handle.write(f"message={result['message']}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
