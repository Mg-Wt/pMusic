#!/usr/bin/env python3
"""Sync lx-music source plugins from pdone/lx-music-source into the app bundle.

Fetches every `<name>/latest.js` from the upstream repo through the GitHub API
and writes them to BubbleMusicSwift/Resources/Sources/<name>.js along with a
manifest.json recording version, ETag and fetch time.

Usage:
    python3 sync_sources.py                  # fetch all sources
    python3 sync_sources.py --check          # only check for updates (no writes)
    python3 sync_sources.py --only juhe      # fetch one source

The app loads these bundled plugins at runtime via JavaScriptCore. Re-run this
script (or wire it to a scheduled job / CI) whenever upstream releases a new
version, then rebuild the app to ship the updated sources.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DEST = ROOT / "BubbleMusicSwift" / "Resources" / "Sources"
MANIFEST = DEST / "manifest.json"
API = "https://api.github.com/repos/pdone/lx-music-source"
UA = "BubbleMusicSwift-source-sync/1.0"


def api_get(url: str, etag: str | None = None) -> tuple[bytes, dict]:
    req = urllib.request.Request(url)
    req.add_header("User-Agent", UA)
    req.add_header("Accept", "application/vnd.github+json")
    if etag:
        req.add_header("If-None-Match", etag)
    try:
        resp = urllib.request.urlopen(req, timeout=30)
    except urllib.error.HTTPError as e:
        if e.code == 304 and etag:
            return b"", {"status": 304}
        raise
    return resp.read(), dict(resp.headers)


def list_sources() -> dict[str, dict]:
    """Return {name: {version, sha, path}} parsed from CreateLatest.py + tree."""
    _, tree_headers = api_get(f"{API}/git/trees/main?recursive=1")
    del tree_headers
    raw, _ = api_get(f"{API}/git/trees/main?recursive=1")
    tree = json.loads(raw)
    if "tree" not in tree:
        raise RuntimeError(f"Cannot list repo tree: {tree}")

    # Every directory that has a latest.js is a source (skip archive/tests/.github).
    versions: dict[str, str] = {}
    try:
        create_raw, _ = api_get(f"{API}/contents/CreateLatest.py")
        text = create_raw.decode("utf-8", "replace")
        for name, ver in re.findall(r"'([^']+)':\s*'([^']+)'", text):
            versions[name] = ver
    except Exception as e:
        print(f"warn: cannot read version list: {e}", file=sys.stderr)

    sources: dict[str, dict] = {}
    for entry in tree["tree"]:
        path = entry.get("path", "")
        if not path.endswith("/latest.js"):
            continue
        name = path.split("/")[0]
        if name in ("archive", "tests", ".github") or name.startswith("."):
            continue
        sources[name] = {
            "name": name,
            "path": path,
            "version": versions.get(name, ""),
            "sha": entry.get("sha", ""),
        }
    return dict(sorted(sources.items()))


def fetch_file(path: str) -> tuple[str, str]:
    """Return (js_source, etag) for a repo path."""
    url = f"{API}/contents/{path}"
    req = urllib.request.Request(url)
    req.add_header("User-Agent", UA)
    req.add_header("Accept", "application/vnd.github.raw+json")
    resp = urllib.request.urlopen(req, timeout=45)
    return resp.read().decode("utf-8", "replace"), resp.headers.get("ETag", "")


def load_manifest() -> dict:
    if MANIFEST.exists():
        try:
            return json.loads(MANIFEST.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {"sources": {}, "lastSync": ""}


def meta_from_js(js: str) -> dict:
    """Parse @name/@version/@description/@author header comments."""
    head = js[:1500]
    out = {}
    for key in ("name", "description", "version", "author"):
        m = re.search(r"@" + key + r"\s+([^\r\n]+)", head)
        if m:
            out[key] = m.group(1).strip()
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="only report updates")
    ap.add_argument("--only", help="sync a single source by name")
    args = ap.parse_args()

    print("Fetching source list from GitHub...")
    catalog = list_sources()
    if args.only:
        if args.only not in catalog:
            print(f"source '{args.only}' not found; available: {', '.join(catalog)}")
            return 1
        catalog = {args.only: catalog[args.only]}
    print(f"Found {len(catalog)} sources: {', '.join(catalog)}")

    manifest = load_manifest()
    old = manifest.get("sources", {})
    DEST.mkdir(parents=True, exist_ok=True)

    updated, unchanged, failed = [], [], []
    new_sources = {}
    for name, info in catalog.items():
        prior = old.get(name, {})
        # Skip download when the tree SHA is unchanged (cheap check).
        if prior.get("sha") == info["sha"] and (DEST / f"{name}.js").exists():
            new_sources[name] = prior
            unchanged.append(name)
            continue
        try:
            js, etag = fetch_file(info["path"])
        except Exception as e:
            print(f"  FAIL {name}: {e}")
            failed.append(name)
            if name in prior:
                new_sources[name] = prior
            continue
        if args.check:
            changed = prior.get("sha") != info["sha"]
            (updated if changed else unchanged).append(name)
            new_sources[name] = prior
            continue
        (DEST / f"{name}.js").write_text(js, encoding="utf-8")
        meta = meta_from_js(js)
        new_sources[name] = {
            "id": name,
            "name": meta.get("name") or name,
            "version": meta.get("version") or info["version"],
            "description": meta.get("description", ""),
            "author": meta.get("author", ""),
            "file": f"{name}.js",
            "sha": info["sha"],
            "etag": etag,
            "url": f"https://raw.githubusercontent.com/pdone/lx-music-source/main/{info['path']}",
            "syncedAt": datetime.now(timezone.utc).isoformat(),
        }
        updated.append(name)

    if not args.check:
        manifest["sources"] = new_sources
        manifest["lastSync"] = datetime.now(timezone.utc).isoformat()
        MANIFEST.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"Wrote {len(new_sources)} plugins to {DEST}")

    print(f"Updated: {', '.join(updated) or '(none)'}")
    print(f"Unchanged: {len(unchanged)}")
    if failed:
        print(f"Failed: {', '.join(failed)}")
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
