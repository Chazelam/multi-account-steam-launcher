# Copy to config.py and fill in. config.py is git-ignored: put real
# SteamID64s, home paths and launch commands only there, never commit it.

steam_path = "~/.local/share/Steam"

# {steamid64: {"name": alias}} — alias is what you pass to --switch.
# Optional "username"/"login" overrides the AccountName from loginusers.vdf.
steam_accounts = {
    '76561190000000001': {'name': 'main'},
    '76561190000000002': {'name': 'alt'},
}

# {name: {"game_id": appid, "account_id": steamid64}}
steam_games = {
    "Example_Steam_Game": {"game_id": "1234560", "account_id": "76561190000000001"},
}

# {name: {"command", "dir", "env", "account_id"}}
# Steam must run under account_id (license check); command runs via shell.
non_steam_games = {
    "Example_NonSteam": {
        "command": "/path/to/proton run '/path/to/game.exe'",
        "dir": "/path/to/game",
        "env": {"STEAM_COMPAT_DATA_PATH": "/path/to/compatdata/1234560"},
        "account_id": "76561190000000001",
    },
}

# {name: {"command", "dir", "env"}} — Proton only, no Steam/account.
proton_games = {
    "Example_Proton": {
        "command": "/path/to/proton run '/path/to/game.exe'",
        "dir": "/path/to/game",
        "env": {"STEAM_COMPAT_DATA_PATH": "/path/to/compatdata/3140114286"},
    },
}
