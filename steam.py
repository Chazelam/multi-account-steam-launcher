#!/usr/bin/env python3
"""Launch Steam/non-Steam games under the right remembered account on Linux.

No GUI automation: account switching uses Steam's own remembered-login
state. With "Remember me" a per-account token lives in
``<steam_path>/config/loginusers.vdf`` and exactly one account carries
``AutoLogin=1`` -- the client auto-logs that account on start. Switching
an account is therefore: shut the client down gracefully (it rewrites
loginusers.vdf on exit, so the file must only be edited while it is
stopped), flip ``AutoLogin`` to the target account, relaunch. No password
is stored, typed or passed on the command line.

The first-ever login of an account still needs the Steam GUI once (with
"Remember me" checked); Steam Guard has no scriptable password login.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

_BLOCK_RE = re.compile(r'"(\d+)"\s*\{(?P<body>[^{}]*)\}')
_KV_RE = re.compile(r'"(\w+)"\s*"([^"]*)"')
# Windows the user must see/action: never swept away by the hider.
_KEEP_VISIBLE_RE = re.compile(
    r"sign in|log ?in|steam guard|verification|verif\w* code|error|warning|failed",
    re.IGNORECASE)
# Hyprland special workspace the hider parks Steam's own windows on.
_HIDDEN_WS = "special:steamhidden"
_HIDE_TIMEOUT = 90.0


class Steam:
    """Switch remembered Steam accounts and launch games, headless."""

    def __init__(self, steam_path: str, steam_accounts: dict,
                 steam_games: dict, non_steam_games: dict,
                 proton_games: dict = None,
                 steam_binary: str = "steam", silent: bool = True):
        """
        Args:
            steam_path: Steam installation dir (Linux: ~/.local/share/Steam).
            steam_accounts: {steamid64: {'name': alias, ...}}; an optional
                'username'/'login' entry overrides the AccountName from
                loginusers.vdf (normally unnecessary).
            steam_games: {name: {'game_id': appid, 'account_id': steamid64}}.
            non_steam_games: {name: {'command': str, 'dir': str,
                'account_id': steamid64}}.
            proton_games: {name: {'command': str, 'dir': str,
                'env': dict}}; like non_steam_games but no account/Steam
                at all -- Proton + prefix only. Defaults to {}.
            steam_binary: Client executable, resolved via PATH.
            silent: Start the client with -silent (tray, no main window);
                on Hyprland also park any Steam window that still flashes
                on a hidden special workspace until the game window appears.
        """
        self.steam_path = Path(steam_path).expanduser()
        self.steam_accounts = steam_accounts
        self.steam_games = steam_games
        self.non_steam_games = non_steam_games
        self.proton_games = proton_games or {}
        self.steam_binary = steam_binary
        self.silent = silent

    # --- loginusers.vdf -------------------------------------------------

    @property
    def _loginusers_path(self) -> Path:
        return self.steam_path / "config" / "loginusers.vdf"

    def _read_users(self) -> dict:
        """Return {steamid64: {key: value}} parsed from loginusers.vdf."""
        path = self._loginusers_path
        if not path.exists():
            raise FileNotFoundError(f"loginusers.vdf not found: {path}")
        users = {}
        for m in _BLOCK_RE.finditer(path.read_text(encoding="utf-8")):
            users[m.group(1)] = dict(_KV_RE.findall(m.group("body")))
        return users

    def get_current_steam_account(self):
        """SteamID64 of the auto-login account, or None if not set.

        Modern clients mark it with AutoLogin=1; older ones used
        MostRecent=1. If several are flagged, the newest timestamp wins.
        """
        users = self._read_users()
        for flag in ("AutoLogin", "MostRecent"):
            flagged = [sid for sid, kv in users.items() if kv.get(flag) == "1"]
            if flagged:
                return max(flagged, key=lambda s: int(users[s].get("timestamp", 0)))
        return None

    def resolve_account(self, ident: str) -> str:
        """Resolve a SteamID64, config alias ('name') or AccountName to a SteamID64."""
        if ident in self.steam_accounts or ident in self._read_users():
            return ident
        for sid, cfg in self.steam_accounts.items():
            if ident in (cfg.get("username"), cfg.get("login"), cfg.get("name")):
                return sid
        for sid, kv in self._read_users().items():
            if ident == kv.get("AccountName"):
                return sid
        raise ValueError(f"Unknown Steam account: {ident!r}")

    def _validate_remembered(self, acc_id: str) -> None:
        """Require a stored login token for acc_id (first login must be manual)."""
        users = self._read_users()
        if acc_id not in users:
            raise RuntimeError(
                f"Account {acc_id} is not in loginusers.vdf. Log in to it once "
                "via the Steam GUI with 'Remember me' checked, then retry.")
        if users[acc_id].get("RememberPassword") != "1":
            raise RuntimeError(
                f"Account {acc_id} has no remembered password. Log in to it "
                "once via the Steam GUI with 'Remember me' checked, then retry.")

    @staticmethod
    def _atomic_write(path: Path, text: str) -> None:
        tmp = path.with_suffix(".vdf.tmp")
        tmp.write_text(text, encoding="utf-8")
        os.chmod(tmp, path.stat().st_mode)
        os.replace(tmp, path)

    def _registry_path(self):
        """registry.vdf holding AutoLoginUser; the client picks the login
        account from it and rewrites loginusers.vdf to match on startup."""
        for cand in (self.steam_path / "registry.vdf",
                     self.steam_path.parent / "registry.vdf",
                     Path.home() / ".steam" / "registry.vdf"):
            if cand.exists():
                return cand
        return None

    def _set_autologin(self, acc_id: str) -> None:
        """Point every 'default account' marker at acc_id.

        Both stores must agree: flipping AutoLogin in loginusers.vdf alone
        is reverted seconds after startup, because the client logs in the
        AutoLoginUser from registry.vdf and writes that back. Call only
        while Steam is stopped.
        """
        users = self._read_users()
        if acc_id not in users:
            raise RuntimeError(f"Account {acc_id} not in {self._loginusers_path}")
        account_name = users[acc_id].get("AccountName", "")

        path = self._loginusers_path
        text = path.read_text(encoding="utf-8")

        def repl(m: re.Match) -> str:
            block, val = m.group(0), "1" if m.group(1) == acc_id else "0"
            for key in ("AutoLogin", "MostRecent"):
                block = re.sub(rf'("{key}"\s*")[01](")', rf"\g<1>{val}\g<2>", block)
            if '"AutoLogin"' not in block:
                block = block[:-1].rstrip() + f'\n\t\t"AutoLogin"\t\t"{val}"\n\t}}'
            return block

        self._atomic_write(path, _BLOCK_RE.sub(repl, text))

        reg = self._registry_path()
        if reg is not None and account_name:
            rtext = reg.read_text(encoding="utf-8")
            new = re.sub(r'("AutoLoginUser"\s*")[^"]*(")',
                         lambda m: f"{m.group(1)}{account_name}{m.group(2)}", rtext)
            if new != rtext:
                self._atomic_write(reg, new)

    # --- client process ---------------------------------------------------

    def _pid(self):
        for pidfile in (Path.home() / ".steam" / "steam.pid",
                        self.steam_path / "steam.pid"):
            try:
                return int(pidfile.read_text().strip())
            except (OSError, ValueError):
                continue
        out = subprocess.run(["pidof", "steam"], capture_output=True,
                             text=True, check=False).stdout.split()
        return int(out[0]) if out else None

    def _is_running(self) -> bool:
        pid = self._pid()
        if pid is None:
            return False
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False

    def _wait_stopped(self, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        while self._is_running() and time.monotonic() < deadline:
            time.sleep(0.25)
        return not self._is_running()

    def _shutdown(self, timeout: float = 20) -> None:
        """Gracefully quit Steam (`steam -shutdown`), escalating if ignored."""
        if not self._is_running():
            return
        subprocess.run([self.steam_binary, "-shutdown"],
                       capture_output=True, timeout=15, check=False)
        if self._wait_stopped(timeout):
            return
        pid = self._pid()
        if pid:
            os.kill(pid, signal.SIGTERM)
        if not self._wait_stopped(5) and pid:
            os.kill(pid, signal.SIGKILL)
            self._wait_stopped(5)

    def _spawn(self, *args) -> subprocess.Popen:
        if shutil.which(self.steam_binary) is None:
            raise RuntimeError(f"Steam client not found: {self.steam_binary!r}")
        return subprocess.Popen([self.steam_binary, *args],
                                stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL,
                                start_new_session=True)

    def _launch_client(self, timeout: float = 30, extra_args: tuple = ()) -> None:
        # -silent only takes effect on the invocation that creates the
        # client; on a forwarder to a running client it is ignored. So a
        # cold start that also launches a game must pass -applaunch here,
        # in this same invocation, instead of a second `steam` process.
        flags = (("-silent", "-nofriendsui") if self.silent else ()) + tuple(extra_args)
        self._spawn(*flags)
        deadline = time.monotonic() + timeout
        while not self._is_running() and time.monotonic() < deadline:
            time.sleep(0.5)
        if not self._is_running():
            raise RuntimeError("Steam failed to start within timeout.")

    def _start_steam_window_sweep(self) -> None:
        """Detach a helper that parks Steam's own windows on Hyprland.

        Even with -silent the client can flash its main/loading window
        (and a warm -applaunch forwarder raises it), so on Hyprland a
        short-lived detached copy of this script (see
        _hide_steam_windows) moves class=steam windows to a hidden
        special workspace until the game window appears. Detached
        because this process exits right after spawning Steam, long
        before that window shows up. No-op off Hyprland: there the
        -silent flags above are all Steam offers.
        """
        if not self.silent or shutil.which("hyprctl") is None:
            return
        if not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
            return
        subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()),
             "--hide-steam-windows"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True)

    # --- public API -------------------------------------------------------

    def _open_steam(self, acc_id: str, timeout: float = 30,
                    game_id: str = None) -> bool:
        """Ensure Steam runs logged into acc_id; optionally launch a game.

        Returns True only if the game was already launched by the client
        invocation started here (cold/restarted client). Returns False
        when the client was already running on acc_id, so the caller
        must still forward `-applaunch` to it.
        """
        acc_id = self.resolve_account(acc_id)
        self._validate_remembered(acc_id)
        if self._is_running() and self.get_current_steam_account() == acc_id:
            return False
        switch = self.get_current_steam_account() != acc_id
        if self._is_running():
            self._shutdown()  # must stop before editing vdf; it overwrites on exit
        if switch:
            self._set_autologin(acc_id)
        self._start_steam_window_sweep()
        extra = ("-applaunch", str(game_id)) if game_id else ()
        self._launch_client(timeout=timeout, extra_args=extra)
        deadline = time.monotonic() + timeout
        while self.get_current_steam_account() != acc_id and time.monotonic() < deadline:
            time.sleep(0.5)
        if self.get_current_steam_account() != acc_id:
            raise RuntimeError(
                f"Steam started but current account is "
                f"{self.get_current_steam_account()}, expected {acc_id}; "
                "check AutoLoginUser in registry.vdf.")
        return game_id is not None

    def open_steam(self, acc_id: str, timeout: float = 30) -> bool:
        """Ensure Steam runs logged into acc_id (SteamID, alias or AccountName).

        No-op if already running on that account. Otherwise: graceful
        shutdown, point both default-account markers at acc_id, relaunch,
        then verify the client kept acc_id as current (it rewrites the
        markers on login -- a mismatch means it logged into another
        account and the switch did not take).
        """
        self._open_steam(acc_id, timeout=timeout)
        return True

    def switch_account(self, ident: str) -> bool:
        """CLI convenience: switch/open Steam on the given account, no game."""
        return self.open_steam(ident)

    def _start_non_steam_game(self, command: str, dir: str = "",
                              env: dict = None) -> None:
        """Run command (shell) detached, optionally in dir, with extra env vars."""
        if dir and not Path(dir).is_dir():
            raise FileNotFoundError(f"Working directory not found: {dir}")
        full_env = None
        if env:
            full_env = {**os.environ,
                        **{k: os.path.expanduser(str(v)) for k, v in env.items()}}
        # Fully detached like _spawn: no inherited stdio, otherwise Proton
        # keeps the launching terminal/pipe open (and spams it) for its
        # whole lifetime instead of the launcher returning immediately.
        subprocess.Popen(command, shell=True, cwd=dir or None, env=full_env,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)

    def launch_game(self, game_name: str) -> None:
        """Launch entry by name from steam/non_steam/proton game lists."""
        if game_name in self.steam_games:
            game = self.steam_games[game_name]
            # Cold/restarted client: game rides along in the -silent
            # startup invocation. Warm client: -silent on the forwarder
            # is ignored by Steam, so sweep its window on Hyprland.
            print(f"Launching game {game['game_id']}...")
            if not self._open_steam(game["account_id"],
                                    game_id=str(game["game_id"])):
                self._start_steam_window_sweep()
                self._spawn(*((("-silent",) if self.silent else ())
                             + ("-applaunch", str(game["game_id"]))))
        elif game_name in self.non_steam_games:
            # Account-bound: Steam must run on account_id (license check).
            game = self.non_steam_games[game_name]
            self.open_steam(acc_id=game["account_id"])
            self._start_non_steam_game(game.get("command", ""), game.get("dir", ""),
                                       game.get("env"))
        elif game_name in self.proton_games:
            # Proton-only: no Steam client/account, just Proton + prefix.
            game = self.proton_games[game_name]
            self._start_non_steam_game(game.get("command", ""), game.get("dir", ""),
                                       game.get("env"))
        else:
            raise ValueError(f"Game '{game_name}' not found in game lists")


def _hyprland_clients() -> list:
    try:
        out = subprocess.run(["hyprctl", "clients", "-j"],
                             capture_output=True, text=True, timeout=2,
                             check=False)
        return json.loads(out.stdout or "[]")
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def _move_window_to_hidden_ws(addr: str) -> None:
    """Move one window to _HIDDEN_WS without following it.

    Hyprland >= 0.55 parses `hyprctl dispatch` as Lua, so go through
    `hyprctl eval` (`hl.dsp.window.move(..., follow=false)` is the new
    movetoworkspacesilent); fall back to the legacy dispatcher spelling
    on older versions where eval/Lua dispatch does not exist.
    """
    code = (
        'local t; for _,w in ipairs(hl.get_windows()) do '
        f'if w.address == "{addr}" then t = w end end; '
        f'if t then hl.dispatch(hl.dsp.window.move('
        f'{{ workspace = "{_HIDDEN_WS}", follow = false, window = t }})) end')
    try:
        out = subprocess.run(["hyprctl", "eval", code],
                             capture_output=True, text=True, timeout=2,
                             check=False)
    except (OSError, subprocess.SubprocessError):
        out = None
    if out is not None and out.returncode == 0 \
            and "error" not in (out.stdout + out.stderr).lower():
        return
    try:
        subprocess.run(["hyprctl", "dispatch", "movetoworkspacesilent",
                        f"{_HIDDEN_WS},{addr}"],
                       capture_output=True, timeout=2, check=False)
    except (OSError, subprocess.SubprocessError):
        pass


def _hide_steam_windows(timeout: float = _HIDE_TIMEOUT) -> int:
    """Park Steam's own windows on a hidden Hyprland special workspace.

    Detached helper (`--hide-steam-windows`): polls `hyprctl clients`
    and moves every class=steam window (main, loading splash, friends,
    news) to _HIDDEN_WS without switching workspaces/focus. Stops when
    a new non-Steam window appears (the game), when a window the user
    must action shows up (sign-in / Steam Guard / error -- kept visible),
    or after `timeout`. Best effort only: a window can flash for up to
    one poll interval (~100 ms) before it is moved.
    """
    if shutil.which("hyprctl") is None:
        return 0
    if not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return 0
    baseline = {c.get("address") for c in _hyprland_clients()}
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for c in _hyprland_clients():
            cls = (c.get("class") or c.get("initialClass") or "").lower()
            addr = c.get("address") or ""
            if cls == "steamwebhelper":
                continue  # overlay/CEF plumbing: neither game nor target
            if cls != "steam":
                if addr not in baseline:
                    return 0  # game (or another app) window appeared
                continue
            if _KEEP_VISIBLE_RE.search(c.get("title") or ""):
                return 0  # sign-in/guard/error: leave it for the user
            ws = (c.get("workspace") or {}).get("name", "")
            if ws.startswith("special:") or not addr:
                continue
            _move_window_to_hidden_ws(addr)
        time.sleep(0.1)
    return 0


def _main(argv) -> int:
    if len(argv) == 2 and argv[1] == "--hide-steam-windows":
        return _hide_steam_windows()
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from config import (non_steam_games, proton_games, steam_accounts,
                        steam_games, steam_path)

    steam = Steam(steam_path=steam_path, steam_accounts=steam_accounts,
                  steam_games=steam_games, non_steam_games=non_steam_games,
                  proton_games=proton_games)

    if len(argv) == 2 and argv[1] == "--list":
        current = steam.get_current_steam_account()
        for sid, cfg in steam_accounts.items():
            print(f"account {cfg.get('name', '?'):>4}  {sid}"
                  f"{'  <- current' if sid == current else ''}")
        for kind, games in (("steam", steam_games),
                            ("non-steam", non_steam_games),
                            ("proton", proton_games)):
            for name, g in games.items():
                label = name.ljust(20) + " " + kind.ljust(10)
                print("game    " + label + "appid=" + str(g.get("game_id", "-")) + "  account=" + str(g.get("account_id", "-")))
        return 0

    if len(argv) == 3 and argv[1] == "--switch":
        steam.switch_account(argv[2])
        print(f"Steam running on account {steam.get_current_steam_account()}")
        return 0

    if len(argv) != 2:
        print("Usage: steam.py <GameName> | --switch <account> | --list")
        return 1
    steam.launch_game(argv[1])
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv))
