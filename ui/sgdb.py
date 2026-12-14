#!/usr/bin/env python3
"""SteamGridDB cover variants for the launcher picker (ui/shell.qml).

Usage:
  sgdb.py list <game_id> <appid-or-empty> <title...>   -> {"variants": [{thumb, url, width, height}], "error": null|str}
  sgdb.py download <game_id> <url>                     -> {"path": "<ui/cache/<game_id>.<ext>>", "error": null|str}
  sgdb.py save-url <game_id> <url>                      -> same shape, downloads an arbitrary image URL
  sgdb.py save-file <game_id> <path>                    -> same shape, copies a local image file

API key: env STEAMGRIDDB_API_KEY, else ui/sgdb.key (gitignored, one line).
Always exits 0 and prints one JSON line; failures are in "error" so the
QML side can show them instead of dying on a traceback.
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

API = "https://www.steamgriddb.com/api/v2"
HERE = Path(__file__).resolve().parent
CACHE = HERE / "cache"
UA = {"Authorization": "", "User-Agent": "multi-account-steam-launcher/1.0"}


def api_key() -> str:
    key = os.environ.get("STEAMGRIDDB_API_KEY", "").strip()
    if not key:
        keyfile = HERE / "sgdb.key"
        if keyfile.exists():
            key = keyfile.read_text(encoding="utf-8").strip()
    return key


def get_json(path: str, key: str):
    headers = dict(UA, Authorization=f"Bearer {key}")
    req = urllib.request.Request(API + path, headers=headers)
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.load(resp)


def grids_for(appid: str, title: str, key: str) -> list:
    try:
        steam_id = int(appid)
    except (TypeError, ValueError):
        steam_id = 0
    if 0 < steam_id < 2_000_000_000:  # real appid; shortcut ids are >= 2^31-ish
        data = get_json(f"/grids/steam/{steam_id}?dimensions=600x900", key)
        return data.get("data") or []
    found = get_json(f"/search/autocomplete/{urllib.parse.quote(title)}", key)
    hits = found.get("data") or []
    if not hits:
        return []
    hit = hits[0]
    data = get_json(f"/grids/{hit.get('type', 'steam')}/{hit['id']}?dimensions=600x900", key)
    return data.get("data") or []


def cmd_list(game_id: str, appid: str, title: str) -> dict:
    key = api_key()
    if not key:
        return {"variants": [], "error": "No SteamGridDB API key: set STEAMGRIDDB_API_KEY or put it in ui/sgdb.key"}
    variants = [{"thumb": g.get("thumb", ""), "url": g.get("url", ""),
                 "width": g.get("width"), "height": g.get("height")}
                for g in grids_for(appid, title, key) if g.get("url")]
    if not variants:
        return {"variants": [], "error": f"No SteamGridDB covers for {title}"}
    return {"variants": variants, "error": None}   # all of them; the picker grid virtualizes


def _save(game_id: str, data: bytes, ext: str) -> dict:
    if not data:
        return {"path": None, "error": "image data is empty"}
    CACHE.mkdir(exist_ok=True)
    for old in CACHE.glob(f"{game_id}.*"):
        if old.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp"):
            old.unlink()
    dest = CACHE / f"{game_id}{ext}"
    tmp = dest.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(dest)
    return {"path": str(dest), "error": None}


def _image_ext(data: bytes) -> str:
    if data[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    return ""


def cmd_download(game_id: str, url: str) -> dict:
    suffix = Path(urllib.parse.urlparse(url).path).suffix.lower()
    ext = suffix if suffix in (".jpg", ".jpeg", ".png", ".webp") else ""
    req = urllib.request.Request(url, headers={"User-Agent": UA["User-Agent"]})
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = resp.read()
    ext = _image_ext(data) or ext
    if not ext:
        return {"path": None, "error": "download did not return a JPEG/PNG/WebP image"}
    return _save(game_id, data, ext)


def cmd_save_url(game_id: str, url: str) -> dict:
    if urllib.parse.urlparse(url).scheme not in ("http", "https"):
        return {"path": None, "error": "URL must start with http:// or https://"}
    req = urllib.request.Request(url, headers={"User-Agent": UA["User-Agent"]})
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = resp.read()
    ext = _image_ext(data)
    if not ext:
        return {"path": None, "error": "URL did not return a JPEG/PNG/WebP image"}
    return _save(game_id, data, ext)


def cmd_save_file(game_id: str, path: str) -> dict:
    src = Path(path).expanduser()
    if not src.is_file():
        return {"path": None, "error": f"file not found: {src}"}
    data = src.read_bytes()
    ext = _image_ext(data)
    if not ext:
        return {"path": None, "error": "file is not a JPEG/PNG/WebP image"}
    return _save(game_id, data, ext)


def main(argv) -> int:
    try:
        if len(argv) >= 5 and argv[1] == "list":
            result = cmd_list(argv[2], argv[3], " ".join(argv[4:]))
        elif len(argv) == 4 and argv[1] == "download":
            result = cmd_download(argv[2], argv[3])
        elif len(argv) == 4 and argv[1] == "save-url":
            result = cmd_save_url(argv[2], argv[3])
        elif len(argv) == 4 and argv[1] == "save-file":
            result = cmd_save_file(argv[2], argv[3])
        else:
            result = {"error": "usage: sgdb.py list <game_id> <appid> <title...> | download|save-url|save-file <game_id> <url-or-path>"}
    except urllib.error.HTTPError as e:
        result = {"error": f"SteamGridDB HTTP {e.code}"}
    except Exception as e:  # network, JSON, ... -> reported to the picker UI
        result = {"error": str(e)}
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
