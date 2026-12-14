#!/bin/bash
# SUPER+G toggle for the own launcher in ui/shell.qml.
# Real path (-p), not a symlinked -c config: shellPath("../steam.py") must
# resolve to the repo root regardless of where the config is linked from.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHELL_QML="$DIR/shell.qml"

if pgrep -f "quickshell -p $SHELL_QML" > /dev/null 2>&1; then
    qs -p "$SHELL_QML" ipc call launcher toggle
else
    quickshell -p "$SHELL_QML" > /dev/null 2>&1 &
    for _ in $(seq 1 100); do          # wait up to ~5s for the IPC handler
        if qs -p "$SHELL_QML" ipc call launcher open > /dev/null 2>&1; then
            break
        fi
        sleep 0.05
    done
fi
