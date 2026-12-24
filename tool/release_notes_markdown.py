#!/usr/bin/env python3
"""Render release-notes.json as Arabic GitHub Release markdown."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

LABELS = [
    ("addition", "إضافة"),
    ("update", "تحديث"),
    ("fix", "إصلاح"),
    ("security", "تحديث أمني"),
]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--notes-file", default="release-notes.json")
    parser.add_argument("--sha256", default=os.getenv("SHA256", ""))
    parser.add_argument("--size-bytes", default=os.getenv("SIZE_BYTES", ""))
    parser.add_argument("--public-url", default=os.getenv("PUBLIC_DOWNLOAD_URL", ""))
    args = parser.parse_args()

    data = json.loads(Path(args.notes_file).read_text(encoding="utf-8"))
    version = data.get("version", "")
    build = data.get("build_number", "")
    notes = data.get("notes") or []
    lines = [f"# عهدة {version}+{build}", ""]
    for key, label in LABELS:
        items = [n.get("text", "") for n in notes if n.get("category") == key]
        if not items:
            continue
        lines.extend([f"## {label}", ""])
        lines.extend(f"- {item}" for item in items)
        lines.append("")
    lines.extend([
        "## التحقق",
        "",
        f"- SHA-256: `{args.sha256}`" if args.sha256 else "- SHA-256: هيتنشر مع بيانات الإصدار في التطبيق",
        f"- الحجم: {args.size_bytes} بايت" if args.size_bytes else "- الحجم: شوف ملف APK المرفق",
    ])
    if args.public_url:
        lines.extend(["", f"رابط التحميل العام: {args.public_url}"])
    lines.extend([
        "",
        "> ملحوظة: أول نسخة بتوقيع إنتاج ثابت. لو عندك نسخة debug قديمة، أندرويد ممكن يرفض التثبيت فوقها وتحتاج إلغاء تثبيت القديمة الأول.",
    ])
    print("\n".join(lines))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
