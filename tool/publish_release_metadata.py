#!/usr/bin/env python3
"""Publish Ohda release metadata to Supabase app_releases.

Uses the Supabase Management API with SUPABASE_ACCESS_TOKEN from the
environment. The token is never printed. This script is used by GitHub
Actions after a public APK exists; it refuses private source-repo URLs.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

CATEGORIES = {"addition", "update", "fix", "security"}


def sql_literal(value) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    text = str(value)
    return "'" + text.replace("'", "''") + "'"


def load_notes(path: str) -> tuple[dict, list[dict]]:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    notes = data.get("notes") or data.get("release_notes") or []
    if not isinstance(notes, list):
        raise ValueError("release notes must be a list")
    clean = []
    for note in notes:
        if not isinstance(note, dict):
            raise ValueError("each release note must be an object")
        category = str(note.get("category", "")).strip().lower()
        text = str(note.get("text", "")).strip()
        if category not in CATEGORIES or not text:
            raise ValueError(f"invalid release note: {note!r}")
        clean.append({"category": category, "text": text})
    return data, clean


def build_sql(meta: dict) -> str:
    notes_json = json.dumps(meta["notes"], ensure_ascii=False)
    return f"""
insert into public.app_releases (
  version, build_number, min_version, min_build_number, force_update,
  download_url, sha256, size_bytes, release_notes, published, published_at
) values (
  {sql_literal(meta['version'])},
  {sql_literal(meta['build_number'])},
  {sql_literal(meta['min_version'])},
  {sql_literal(meta['min_build_number'])},
  {sql_literal(meta['force_update'])},
  {sql_literal(meta['download_url'])},
  {sql_literal(meta['sha256'])},
  {sql_literal(meta['size_bytes'])},
  {sql_literal(notes_json)}::jsonb,
  {sql_literal(meta['published'])},
  case when {sql_literal(meta['published'])} then now() else null end
)
on conflict (version, build_number) do update set
  min_version = excluded.min_version,
  min_build_number = excluded.min_build_number,
  force_update = excluded.force_update,
  download_url = excluded.download_url,
  sha256 = excluded.sha256,
  size_bytes = excluded.size_bytes,
  release_notes = excluded.release_notes,
  published = excluded.published,
  published_at = excluded.published_at,
  updated_at = now()
returning id, version, build_number, published;
""".strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--notes-file", default="release-notes.json")
    parser.add_argument("--version", default=os.getenv("RELEASE_VERSION", ""))
    parser.add_argument("--build-number", type=int, default=int(os.getenv("BUILD_NUMBER", "0") or 0))
    parser.add_argument("--min-version", default=os.getenv("MIN_VERSION", ""))
    parser.add_argument("--min-build-number", type=int, default=int(os.getenv("MIN_BUILD_NUMBER", "0") or 0))
    parser.add_argument("--force-update", action="store_true", default=os.getenv("FORCE_UPDATE", "").lower() == "true")
    parser.add_argument("--download-url", default=os.getenv("DOWNLOAD_URL", ""))
    parser.add_argument("--sha256", default=os.getenv("SHA256", ""))
    parser.add_argument("--size-bytes", type=int, default=int(os.getenv("SIZE_BYTES", "0") or 0))
    parser.add_argument("--published", action="store_true", default=os.getenv("PUBLISHED", "true").lower() != "false")
    parser.add_argument("--project-ref", default=os.getenv("SUPABASE_PROJECT_REF", "eobjjkjxxkgsjmankesz"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    file_meta, notes = load_notes(args.notes_file)
    meta = {
        "version": args.version or str(file_meta.get("version", "")),
        "build_number": args.build_number or int(file_meta.get("build_number", 0)),
        "min_version": args.min_version or file_meta.get("min_version"),
        "min_build_number": args.min_build_number or int(file_meta.get("min_build_number", 0)),
        "force_update": bool(args.force_update or file_meta.get("force_update", False)),
        "download_url": args.download_url.strip(),
        "sha256": args.sha256.strip().lower(),
        "size_bytes": args.size_bytes or None,
        "notes": notes,
        "published": bool(args.published),
    }

    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?", meta["version"]):
        raise SystemExit(f"Invalid version: {meta['version']!r}")
    if meta["build_number"] <= 0:
        raise SystemExit("build_number must be > 0")
    if not meta["download_url"].startswith("https://"):
        raise SystemExit("download_url must be a public HTTPS URL")
    if "github.com/badawy-cloud/ohda/releases/" in meta["download_url"]:
        raise SystemExit("Refusing private source-repo release URL for public metadata")
    if not re.fullmatch(r"[a-f0-9]{64}", meta["sha256"]):
        raise SystemExit("sha256 must be 64 lowercase hex characters")

    sql = build_sql(meta)
    if args.dry_run:
        print(sql)
        return 0

    token = os.getenv("SUPABASE_ACCESS_TOKEN", "")
    if not token:
        raise SystemExit("SUPABASE_ACCESS_TOKEN is missing")
    request = urllib.request.Request(
        f"https://api.supabase.com/v1/projects/{args.project_ref}/database/query",
        data=json.dumps({"query": sql}).encode(),
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            body = response.read().decode()
            print(f"Supabase metadata HTTP {response.status}: {body[:500]}")
    except urllib.error.HTTPError as error:
        body = error.read().decode(errors="replace")
        raise SystemExit(f"Supabase metadata failed HTTP {error.code}: {body[:1000]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
