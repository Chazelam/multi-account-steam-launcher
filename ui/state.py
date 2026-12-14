#!/usr/bin/env python3
"""UI state for the launcher: favorites, recents, categories (ui/state.json).

Usage:
  state.py get                            -> full state JSON
  state.py toggle-fav <game_id>           -> updated state JSON
  state.py record <game_id>               -> updated state JSON
  state.py create-category <name...>      -> updated state JSON (or error)
  state.py delete-category <name...>      -> updated state JSON
  state.py toggle-category-game <cat...> <game_id>
      category is everything except the last arg (game_id has no spaces)

steam.py reads the same file for the catalog (favorite/last_played/
categories fields) and stamps recents on every launch_game() call.
"""
import json
import sys
import time
from pathlib import Path

STATE = Path(__file__).resolve().parent / "state.json"


def _normalize(data) -> dict:
    state = {"favorites": [], "recent": {}, "categories": []}
    if not isinstance(data, dict):
        return state
    state["favorites"] = [str(x) for x in data.get("favorites") or []]
    state["recent"] = dict(data.get("recent") or {})
    for cat in data.get("categories") or []:
        if isinstance(cat, dict) and cat.get("name"):
            state["categories"].append(
                {"name": str(cat["name"]),
                 "games": [str(g) for g in cat.get("games") or []]})
    return state


def read_state() -> dict:
    try:
        return _normalize(json.loads(STATE.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return _normalize(None)


def write_state(state: dict) -> dict:
    state = _normalize(state)
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")
    tmp.replace(STATE)
    return state


def find_category(state: dict, name: str):
    for cat in state["categories"]:
        if cat["name"] == name:
            return cat
    return None


def main(argv) -> int:
    state = read_state()
    error = None
    if len(argv) == 3 and argv[1] == "toggle-fav":
        favs = state["favorites"]
        if argv[2] in favs:
            favs.remove(argv[2])
        else:
            favs.append(argv[2])
        state = write_state(state)
    elif len(argv) == 3 and argv[1] == "record":
        state["recent"][argv[2]] = int(time.time())
        state = write_state(state)
    elif len(argv) >= 3 and argv[1] == "create-category":
        name = " ".join(argv[2:]).strip()
        if not name:
            error = "empty category name"
        elif find_category(state, name):
            error = f"category already exists: {name}"
        else:
            state["categories"].append({"name": name, "games": []})
            state = write_state(state)
    elif len(argv) >= 3 and argv[1] == "delete-category":
        name = " ".join(argv[2:])
        state["categories"] = [c for c in state["categories"]
                               if c["name"] != name]
        state = write_state(state)
    elif len(argv) >= 4 and argv[1] == "toggle-category-game":
        name = " ".join(argv[2:-1])
        cat = find_category(state, name)
        if cat is None:
            error = f"no such category: {name}"
        else:
            game_id = argv[-1]
            if game_id in cat["games"]:
                cat["games"].remove(game_id)
            else:
                cat["games"].append(game_id)
            state = write_state(state)
    elif len(argv) != 2 or argv[1] != "get":
        error = ("usage: state.py get|toggle-fav <key>|record <key>|"
                 "create-category <name>|delete-category <name>|"
                 "toggle-category-game <category> <key>")
    if error:
        print(json.dumps({"error": error}, ensure_ascii=False))
    else:
        print(json.dumps(state, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
