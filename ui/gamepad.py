#!/usr/bin/env python3
"""Gamepad -> JSON lines on stdout for shell.qml.

Actions: left/right/up/down (d-pad hat or left stick, with repeat) plus
binds from ui/keys.json (fallback keys.example.json): confirm, back,
favorite, covers, categories, launch. A bind is one button ("A") or a
chord ("LB+Y", "Home+A"); several binds may share an action (list).

Device detection normalizes evdev capabilities: EV_ABS entries come back
as (code, AbsInfo) tuples, so a plain `code in caps` check misses pads
whose d-pad is a hat (e.g. GameSir T4 Pro) -- normalize before testing.
All pads are polled together (select), so a second pad never starves.
Runs for the daemon's lifetime; QML ignores everything except the launch
chord while the launcher is hidden.
"""
import itertools
import json
import os
import select
import sys
import time
from pathlib import Path

try:
    import evdev
    from evdev import ecodes
except ImportError:
    print(json.dumps({"type": "error", "msg": "evdev not installed"}), flush=True)
    sys.exit(1)

# Button names usable in keys.json -> evdev codes (Xbox-style naming).
# A name may map to several codes: pads disagree on Home (GameSir T4 Pro
# sends KEY_HOMEPAGE 172, Xbox-style pads send BTN_MODE 316) -- a chord
# naming Home must match either, else it silently degrades to A's single.
BUTTON_CODES = {}
for _name, _attr in (("A", "BTN_SOUTH"), ("B", "BTN_EAST"), ("X", "BTN_WEST"),
                     ("Y", "BTN_NORTH"), ("LB", "BTN_TL"), ("RB", "BTN_TR"),
                     ("LT", "BTN_TL2"), ("RT", "BTN_TR2"),
                     ("Start", "BTN_START"), ("Select", "BTN_SELECT"),
                     ("Home", "BTN_MODE")):
    if hasattr(ecodes, _attr):
        BUTTON_CODES[_name] = getattr(ecodes, _attr)
NAME_CODES = {n: {c} for n, c in BUTTON_CODES.items()}
for _name, _attr in (("Home", "KEY_HOMEPAGE"),):
    if _name in NAME_CODES and hasattr(ecodes, _attr):
        NAME_CODES[_name].add(getattr(ecodes, _attr))
BTN_A = BUTTON_CODES["A"]

DEFAULT_BINDS = {
    "confirm": "A",
    "back": "B",
    "favorite": "Y",
    "covers": ["LB+Y", "LB+X"],
    "categories": "Start",
    "launch": ["Home+A", "Start+A"],
}


def load_binds():
    """(singles, chords) from ui/keys.json, else keys.example.json."""
    here = Path(__file__).resolve().parent
    binds = dict(DEFAULT_BINDS)
    for path in (here / "keys.json", here / "keys.example.json"):
        try:
            data = json.loads(path.read_text())
        except Exception:
            continue
        gamepad = data.get("gamepad") if isinstance(data, dict) else None
        if isinstance(gamepad, dict):
            for action in DEFAULT_BINDS:
                if action in gamepad:
                    binds[action] = gamepad[action]
        break
    singles, chords = {}, []
    for action, spec in binds.items():
        for s in spec if isinstance(spec, list) else [spec]:
            if not isinstance(s, str):
                continue
            names = s.split("+")
            if any(n not in NAME_CODES for n in names):
                continue
            option_sets = [NAME_CODES[n] for n in names]
            if len(names) == 1:
                for code in option_sets[0]:
                    singles[code] = action
            else:
                # One chord per alias combination (e.g. Home+A with
                # KEY_HOMEPAGE and with BTN_MODE).
                for combo in itertools.product(*option_sets):
                    codes = frozenset(combo)
                    if len(codes) == len(names):
                        chords.append((codes, action))
    chords = list(dict.fromkeys(chords))
    chords.sort(key=lambda c: -len(c[0]))
    return singles, chords


SINGLES, CHORDS = load_binds()

def config_stamp():
    here = Path(__file__).resolve().parent
    for name in ("keys.json", "keys.example.json"):
        p = here / name
        try:
            return (str(p), p.stat().st_mtime_ns)
        except OSError:
            continue
    return None

HAT = {ecodes.ABS_HAT0X: ("left", "right"), ecodes.ABS_HAT0Y: ("up", "down")}
DPAD_BUTTONS = {ecodes.BTN_DPAD_LEFT: "left", ecodes.BTN_DPAD_RIGHT: "right",
                ecodes.BTN_DPAD_UP: "up", ecodes.BTN_DPAD_DOWN: "down"}
DEADZONE_LO, DEADZONE_HI = 72, 183   # axes are 0..255, center 128
REPEAT_S = 0.18
CHORD_WINDOW_S = 0.3  # defer a single whose button is also a chord member this long


def emit(action):
    print(json.dumps({"type": "action", "action": action}), flush=True)



_code_names = {v: k for k, v in vars(ecodes).items() if k.startswith("BTN_") and isinstance(v, int)}
if hasattr(ecodes, "KEY_HOMEPAGE"):  # GameSir Home; otherwise logs show bare 172
    _code_names[ecodes.KEY_HOMEPAGE] = "KEY_HOMEPAGE"
_padlog = open(os.environ["STEAM_LAUNCHER_PADLOG"], "a", buffering=1) if os.environ.get("STEAM_LAUNCHER_PADLOG") else None


def padlog(line):
    if _padlog:
        _padlog.write(f"{time.strftime('%H:%M:%S')} {line}\n")

def _codes(cap_list):
    return {c[0] if isinstance(c, tuple) else c for c in cap_list}


def is_gamepad(dev):
    caps = dev.capabilities()
    keys = _codes(caps.get(ecodes.EV_KEY, []))
    axes = _codes(caps.get(ecodes.EV_ABS, []))
    return BTN_A in keys and (
        ecodes.ABS_HAT0X in axes or ecodes.BTN_DPAD_LEFT in keys
        or ecodes.ABS_X in axes)


def _axis_action(code, direction):
    pair = ("left", "right") if code == ecodes.ABS_X else ("up", "down")
    return pair[1] if direction > 0 else pair[0]


def emit_button(code, pressed, state=None, now=0.0):
    for chord, action in CHORDS:
        if code in chord and chord.issubset(pressed):
            if state is not None:
                state.pending.clear()
                if chord in state.latched_chords:
                    return  # already fired this hold; swallow re-taps of A
                state.latched_chords.add(chord)
            emit(action)
            return
    # No chord matched but another button is held: an unconfigured combo
    # (e.g. Select+A while testing chords). Swallow it -- and any pending
    # single it would upgrade into -- instead of degrading to confirm,
    # which launches the selected game.
    if state is not None and len(pressed) > 1:
        state.pending.clear()
        return
    action = SINGLES.get(code)
    if not action:
        return
    members = set()
    for chord, _a in CHORDS:
        members |= chord
    if state is not None and code in members:
        state.pending[code] = now + CHORD_WINDOW_S
        return
    emit(action)


class PadState:
    def __init__(self):
        self.pressed = set()
        self.axis_dir = {}      # code -> -1/0/+1 currently deflected
        self.next_repeat = {}   # code -> monotonic time of next repeat emit
        self.hat_dir = {}
        self.hat_repeat = {}    # hat code -> action while deflected
        self.btn_repeat = {}    # d-pad button code -> action while held
        self.pending = {}         # code -> deadline: single deferred while a chord may complete
        self.latched_chords = set()  # chords fired this hold, until fully released

    def process(self, event, now):
        if event.type == ecodes.EV_KEY:
            padlog(f"key {_code_names.get(event.code, event.code)} val={event.value} pressed={[ _code_names.get(c, c) for c in sorted(self.pressed)]}")
        elif event.type == ecodes.EV_ABS and event.code in HAT:
            padlog(f"hat {event.code} val={event.value}")
        if event.type == ecodes.EV_KEY:
            if event.value == 1:
                self.pressed.add(event.code)
                action = DPAD_BUTTONS.get(event.code)
                if action:
                    self.pending.clear()
                    emit(action)
                    self.btn_repeat[event.code] = action
                    self.next_repeat[event.code] = now + REPEAT_S
                else:
                    emit_button(event.code, self.pressed, self, now)
            elif event.value == 0:
                self.pressed.discard(event.code)
                self.btn_repeat.pop(event.code, None)
                for chord in list(self.latched_chords):
                    if chord.isdisjoint(self.pressed):
                        self.latched_chords.discard(chord)
                if event.code in self.pending:
                    del self.pending[event.code]
                    pending_action = SINGLES.get(event.code)
                    if pending_action:
                        emit(pending_action)
        elif event.type == ecodes.EV_ABS:
            if event.code in HAT:
                lo, hi = HAT[event.code]
                d = (1 if event.value > 0 else -1 if event.value < 0 else 0)
                if d != 0 and self.hat_dir.get(event.code) != d:
                    self.pending.clear()
                    emit(hi if d > 0 else lo)
                if d != 0:
                    self.hat_repeat[event.code] = hi if d > 0 else lo
                    self.next_repeat[event.code] = now + REPEAT_S
                else:
                    self.hat_repeat.pop(event.code, None)
            elif event.code in (ecodes.ABS_X, ecodes.ABS_Y):
                d = (1 if event.value > DEADZONE_HI
                     else -1 if event.value < DEADZONE_LO else 0)
                if d != self.axis_dir.get(event.code):
                    self.axis_dir[event.code] = d
                    if d != 0:
                        self.pending.clear()
                        emit(_axis_action(event.code, d))
                        self.next_repeat[event.code] = now + REPEAT_S

    def tick(self, now):
        for code, direction in list(self.axis_dir.items()):
            if direction != 0 and now >= self.next_repeat.get(code, 0):
                emit(_axis_action(code, direction))
                self.next_repeat[code] = now + REPEAT_S
        for code, action in list(self.hat_repeat.items()) + list(self.btn_repeat.items()):
            if now >= self.next_repeat.get(code, 0):
                emit(action)
                self.next_repeat[code] = now + REPEAT_S
        for code, deadline in list(self.pending.items()):
            if now >= deadline:
                del self.pending[code]
                pending_action = SINGLES.get(code)
                if pending_action:
                    emit(pending_action)




def main():
    global SINGLES, CHORDS
    stamp = config_stamp()
    devices = {}   # fd -> (dev, PadState)
    last_scan = 0.0
    while True:
        now = time.monotonic()
        if now - last_scan >= 2.0:   # hotplug: pick up pads added later too
            known = {dev.path for dev, _ in devices.values()}
            for path in evdev.list_devices():
                if path in known:
                    continue
                try:
                    dev = evdev.InputDevice(path)
                except OSError:
                    continue
                if is_gamepad(dev):
                    devices[dev.fd] = (dev, PadState())
            last_scan = now
            stamp_now = config_stamp()
            if stamp_now != stamp:
                stamp = stamp_now
                SINGLES, CHORDS = load_binds()
                for _dev, st in devices.values():
                    st.pending.clear()
                    st.latched_chords.clear()
        if not devices:
            time.sleep(0.2)
            continue
        now = time.monotonic()
        for dev, state in list(devices.values()):
            state.tick(now)
        ready, _, _ = select.select(list(devices), [], [], 0.05)
        for fd in ready:
            dev, state = devices[fd]
            try:
                for event in dev.read():
                    state.process(event, time.monotonic())
            except OSError:
                devices.pop(fd, None)


if __name__ == "__main__":
    main()
