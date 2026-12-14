# multi-account-steam-launcher

**English** | [Русский](README.md)

Launch Steam and non-Steam games under the right remembered account on Linux.
CLI: account switching, launching a game without showing the Steam window,
launching non-Steam games via Proton under a bound account, and launching
Proton-only games without Steam.

The CLI and the `Steam` class in `steam.py` are the core. On top of them sit
a minimal own UI in `ui/` (one Quickshell file) and a `.desktop` generator;
both call the same CLI/class and do not duplicate launch logic.

## Requirements

- Linux, Python ≥ 3.10 (standard library only).
- Steam in `PATH` (binary `steam`, `steam_binary` parameter).
- For each account — at least one manual sign-in via the Steam GUI with
  "Remember me" enabled (see [Limitations](#limitations)).
- Optional: Hyprland + `hyprctl` — to hide Steam windows
  (see [Hyprland behaviour](#hyprland-behaviour)).

## Setup

```bash
cp config.example.py config.py   # config.py is git-ignored, never committed
$EDITOR config.py
```

`config.py` holds data only and is imported by `_main()` in `steam.py`.
When publishing to a separate repository, publish `config.example.py`,
not `config.py`: the latter contains SteamID64s, home paths and launch
commands.

| Variable | Type | Purpose |
|---|---|---|
| `steam_path` | str | Steam installation directory (`~/.local/share/Steam`); `~` is expanded |
| `steam_accounts` | `{steamid64: {"name": alias}}` | Accounts. Optional `"username"`/`"login"` keys override the `AccountName` from `loginusers.vdf` when resolving an identifier |
| `steam_games` | `{name: {"game_id": appid, "account_id": steamid64}}` | Games from Steam |
| `non_steam_games` | `{name: {"command", "dir", "env", "account_id"}}` | Non-Steam launch (shell command). Steam must run under `account_id` (licence check) |
| `proton_games` | `{name: {"command", "dir", "env"}}` | Proton + its own prefix only. No account and no Steam client needed |

Fields of non-Steam/Proton entries: `command` — a shell command string
(run via `shell=True`, inner quoting is required), `dir` — working
directory (nonexistent = `FileNotFoundError`), `env` — extra environment
variables on top of the current ones, `~` in values is expanded.
`non_steam_games` additionally uses `account_id`; a `proton_games`
entry has no account.

Game names are config keys (e.g. `Elden_Ring`), not Steam display names.

## Usage

```bash
python3 steam.py <GameName>           # launch a game by name from config.py
python3 steam.py --switch <account>   # open Steam under this account, no game
python3 steam.py --list               # accounts and games from the config, current account marked
python3 steam.py --list --json        # same catalog machine-readable: accounts, games, account, icon
python3 steam.py --write-desktop [dir]  # one .desktop per game (default ~/.local/share/applications)
```

The account identifier for `--switch` may be any of: SteamID64, an alias
(`name` from `steam_accounts`), or the `AccountName` from
`loginusers.vdf` (the `Steam.resolve_account` method).

Examples:

```bash
./steam.py --list
./steam.py --switch main
./steam.py Elden_Ring
./steam.py Arknights          # Proton game: Steam is not started

```

Exit code: `0` on success, `1` on a wrong number of arguments (usage is
printed). Launch failures are Python exceptions with a traceback and a
non-zero exit code (see [Troubleshooting](#troubleshooting)).

### Own launcher (`ui/`, optional)

Needs only an installed Quickshell (plus Python `evdev` for the gamepad).
Network is only needed for the optional SteamGridDB cover picker (below).

```bash
./ui/toggle.sh   # daemon starts hidden, SUPER+G shows/hides (IPC toggle/open)
```

Hyprland bind: `command("G", "/path/to/repo/ui/toggle.sh")`.

**Catalog and launching**

- The catalog comes from `steam.py --list --json` on every show; covers
  come from the local Steam cache (`librarycache`/`userdata/.../grid`).
- Launching goes through `steam.py <key>`, so the account switch always
  happens in `Steam.launch_game()`.
- Installed games only (Steam: `appmanifest` in any library; others: the
  config `dir`); not-installed games are hidden (count shown in the
  header) and never appear in `.desktop` files.
- Steam-like shelves: Favorites, then one shelf per user category, then
  All games (most recently played first: `LastPlayed` from the manifest
  or the `launch_game` stamp in `ui/state.json`); each shelf scrolls
  horizontally.

**Keyboard controls**

| Key | Action |
|---|---|
| ←/→ | navigate the flat shelf list |
| ↑/↓ | between shelves, keeping the column |
| Enter | launch the selected game |
| typing | search by title/key |
| Tab | filter by account |
| Alt+F | favorite (★ badge) |
| Alt+A | game categories (picker: Enter assign/remove, Del delete) |
| Alt+N | new category (name dialog) |
| Ctrl+C / F2 | pick a cover |
| Esc | close |
| double-click | launch the game |

Shortcuts match physical evdev scan codes, so they work under a
non-Latin layout (Alt+F is "а" in RU). The selected card is enlarged and
highlighted (animated); appearance parameters (`selectedScale`,
`selectedBorder`, `animMs`, `cardW`/`cardH`/`cardGap`) live in a block at
the top of `ui/shell.qml`.

**Gamepad** (`ui/gamepad.py`, evdev)

| Button | Action |
|---|---|
| d-pad / stick | navigate |
| A | launch the selected game |
| B | back |
| Y | favorite |
| LB+Y | covers |
| Start | categories |
| Home+A or Start+A | open/close the menu (never launches a game directly) |

Home sends `KEY_HOMEPAGE` on some pads, `BTN_MODE` on others —
`gamepad.py` accepts both; a chord fires once per hold and unconfigured
button combos are ignored.

**Configuration**

- Keys and buttons are configurable in `ui/keys.json` (gitignored; absent
  file falls back to `ui/keys.example.json`): keyboard `"Alt+F"`,
  `"Ctrl+C"`, `"F2"`, etc.; gamepad one button `"A"` or a chord
  `"LB+Y"`/`"Home+A"` (names: A B X Y LB RB LT RT Start Select Home).
- Favorites, categories and last launches live in `ui/state.json` (via
  `ui/state.py`); the catalog exposes them as `favorite`/`last_played`/
  `categories` in `--list --json`.

**Backdrop**

The backdrop is blurred by Hyprland: `decoration.blur` must be enabled
and this layerrule must match the panel:

```lua
hl.layer_rule({ name = "steam-launcher-blur",
  match = { namespace = "steam-launcher" },
  blur = true, ignore_alpha = 0.2 })
```

(namespace set via `WlrLayershell.namespace` in `ui/shell.qml`).

**SteamGridDB covers**

- Key: put it in `ui/sgdb.key` (gitignored) or set env
  `STEAMGRIDDB_API_KEY`.
- Ctrl+C/F2 on a game opens the variant picker; Enter downloads the
  selected variant to `ui/cache/<game-key>.*`, and the catalog prefers
  it over the Steam cache.
- The picker's last two tiles import your own image by URL or local file
  (`sgdb.py save-url|save-file`).
- Without a key the picker shows the error (import still works).

**Without Quickshell**

Quickshell-free alternative — `--write-desktop`: entries whose `Exec`
goes through `steam.py` work in any launcher (fuzzel, walker, rofi,
Noctalia). Steam's own `.desktop` files (`steam://rungameid`) do not
switch accounts.


### How a game is launched

| Entry type | What happens |
|---|---|
| `steam_games` | Switches the account if needed. Cold start: `-applaunch <appid>` in the same client invocation. Warm start (client already runs under the right account): `-applaunch` forwarded to the running client |
| `non_steam_games` | `open_steam(account_id)`, then a detached shell command in `dir` with `env` |
| `proton_games` | Detached shell command immediately. Steam is not touched |

### Use as a library

```python
from steam import Steam
from config import non_steam_games, proton_games, steam_accounts, steam_games, steam_path

steam = Steam(steam_path=steam_path, steam_accounts=steam_accounts,
              steam_games=steam_games, non_steam_games=non_steam_games,
              proton_games=proton_games)

steam.launch_game("Elden_Ring")        # name from any of the three game dicts
steam.switch_account("main")           # alias, SteamID64 or AccountName
steam.get_current_steam_account()      # SteamID64 of the current account or None
steam.resolve_account("main")          # -> SteamID64
```

Constructor: `Steam(steam_path, steam_accounts, steam_games,
non_steam_games, proton_games=None, steam_binary="steam",
silent=True)`. `silent=True` starts the client with `-silent -nofriendsui`
(cold start only; see Limitations) and, on Hyprland, hides Steam windows.

## Account switching

No password is stored, entered, or passed on the command line. Steam's
built-in "Remember me" does the work: the remembered-login token lives in
`<steam_path>/config/loginusers.vdf`, and exactly one account carries
`AutoLogin=1` — the client signs into it automatically on start.

Switching an account:

1. Steam is shut down (`steam -shutdown`, escalating to `SIGTERM`, then
   `SIGKILL` if ignored).
2. In `loginusers.vdf` the `AutoLogin`/`MostRecent` flags are set only on
   the target account; in `registry.vdf`, `AutoLoginUser=<AccountName>`.
   Both stores must agree: flipping `loginusers.vdf` alone is reverted by
   the client a few seconds after startup.
3. The client is relaunched and the current account is verified against
   the same files; a mismatch is a `RuntimeError`.

## Hyprland behaviour

With `silent=True` and `hyprctl` present, a separate process
(`steam.py --hide-steam-windows`, 90 s) moves `steam`-class windows to
`special:steamhidden` without changing the current workspace or focus.
It stops when a game window appears, when a window the user must act on
appears (title matches `sign in`, `log in`, `steam guard`,
`verification`/`code`, `error`, `warning`, `failed`), or on timeout.
`steamwebhelper` windows are not touched. A window may flash for one
poll interval. Off Hyprland only `-silent` remains.
`--hide-steam-windows` is an internal mode, not a user command.

## Limitations

- Linux only. Paths, `loginusers.vdf`/`registry.vdf`, `pidof` are Linux-specific.
- The first sign-in of an account is manual, via the Steam GUI with
  "Remember me": there is no scriptable password entry or Steam Guard.
  Without a remembered token, launching fails with `RuntimeError`
  (see Troubleshooting).
- `loginusers.vdf` may only be edited while the client is stopped:
  on exit the client rewrites the file.
- `-silent` only takes effect on the invocation that creates the client;
  Steam ignores it on a forwarder to an already running client (hence a
  cold start with a game passes `-applaunch` in the original invocation).

## Troubleshooting

| Message | Cause | Action |
|---|---|---|
| `loginusers.vdf not found: ...` | File missing in `<steam_path>/config/` | Check `steam_path` in `config.py` |
| `Account ... is not in loginusers.vdf` / `has no remembered password` | No "Remember me" sign-in | Sign in once via the Steam GUI with "Remember me" checked |
| `Unknown Steam account: ...` | Identifier did not resolve | SteamID64, `name` from the config, or `AccountName` |
| `Steam failed to start within timeout` | Client did not come up within 30 s | Check `steam` in `PATH`, start it manually |
| `Steam started but current account is ..., expected ...` | Client rewrote the markers back | Check `AutoLoginUser` in `registry.vdf` |
| `Game '...' not found in game lists` | Name not in the config | `./steam.py --list` |
| `Working directory not found: ...` | Entry's `dir` does not exist | Fix `dir` in `config.py` |
| `Steam client not found: ...` | Binary not in `PATH` | Install Steam or pass `steam_binary` |
