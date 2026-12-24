#!/usr/bin/env python3
"""Drive the installed Capture on GNOME Wayland without a person at the keyboard.

xdotool cannot see or press into native Wayland windows, so this uses the two
interfaces GNOME itself offers:

  key <combo>        inject a key chord through the Mutter RemoteDesktop
                     session API. The press passes through the compositor's
                     own grab, so a GlobalShortcuts portal binding fires
                     exactly as it does for a physical key, activation
                     token included.
  screenshot <file>  save the screen through the Screenshot portal
                     (non-interactive; a host app gets no dialog).
  shortcut-scenario [dir]
                     the #498 check: raise Capture, minimize it, press
                     Ctrl+Alt+R (the window must come forward on the
                     recording screen), minimize, press Ctrl+Alt+R again
                     (the window must stay hidden). Saves one screenshot per
                     step for review; it does not judge them itself.

Every key goes to whatever window has focus, and the scenario records a real
capture into the library the app runs against. Read the "Scripted check on
GNOME Wayland" section of docs/architecture/shortcuts.md before running it.

Requires Python 3 and PyGObject, both shipped with GNOME.
"""

import os
import shutil
import subprocess
import sys
import time
import urllib.parse

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

APP_ID = "ai.augustyniak.capture"
_RD = "org.gnome.Mutter.RemoteDesktop"
_RD_SESSION = "org.gnome.Mutter.RemoteDesktop.Session"
_PORTAL = "org.freedesktop.portal.Desktop"
_PORTAL_PATH = "/org/freedesktop/portal/desktop"

_MODIFIERS = {
    "ctrl": 0xFFE3,
    "shift": 0xFFE1,
    "alt": 0xFFE9,
    "super": 0xFFEB,
}
_NAMED = {
    "space": 0x0020,
    "return": 0xFF0D,
    "escape": 0xFF1B,
    "tab": 0xFF09,
    **{"f%d" % n: 0xFFBE + n - 1 for n in range(1, 13)},
}

_bus = Gio.bus_get_sync(Gio.BusType.SESSION)


def _call(dest, path, iface, method, args=None):
    return _bus.call_sync(
        dest, path, iface, method, args, None, Gio.DBusCallFlags.NONE, 10000, None
    )


def _keysyms(combo):
    syms = []
    for part in combo.lower().split("+"):
        if part in _MODIFIERS:
            syms.append(_MODIFIERS[part])
        elif part in _NAMED:
            syms.append(_NAMED[part])
        elif len(part) == 1:
            syms.append(ord(part))
        else:
            raise SystemExit("unknown key %r in %r" % (part, combo))
    return syms


def key(combo):
    """Press and release a chord such as ctrl+alt+r, in order, then reversed."""
    syms = _keysyms(combo)
    session = _call(_RD, "/org/gnome/Mutter/RemoteDesktop", _RD, "CreateSession")
    path = session.unpack()[0]
    _call(_RD, path, _RD_SESSION, "Start")
    try:
        for pressed, order in ((True, syms), (False, list(reversed(syms)))):
            for sym in order:
                _call(
                    _RD,
                    path,
                    _RD_SESSION,
                    "NotifyKeyboardKeysym",
                    GLib.Variant("(ub)", (sym, pressed)),
                )
                time.sleep(0.05)
    finally:
        _call(_RD, path, _RD_SESSION, "Stop")


def screenshot(target):
    """Save the whole screen to target through the Screenshot portal."""
    token = "capture_e2e_%d" % int(time.time() * 1000)
    sender = _bus.get_unique_name()[1:].replace(".", "_")
    request = "%s/request/%s/%s" % (_PORTAL_PATH, sender, token)
    loop = GLib.MainLoop()
    result = {}

    def on_response(_conn, _sender, _path, _iface, _signal, params):
        result["response"] = params.unpack()
        loop.quit()

    # Subscribed before the call: the portal may answer before call_sync returns.
    subscription = _bus.signal_subscribe(
        _PORTAL,
        "org.freedesktop.portal.Request",
        "Response",
        request,
        None,
        Gio.DBusSignalFlags.NONE,
        on_response,
    )
    try:
        _call(
            _PORTAL,
            _PORTAL_PATH,
            "org.freedesktop.portal.Screenshot",
            "Screenshot",
            GLib.Variant(
                "(sa{sv})",
                (
                    "",
                    {
                        "handle_token": GLib.Variant("s", token),
                        "interactive": GLib.Variant("b", False),
                    },
                ),
            ),
        )
        GLib.timeout_add_seconds(15, loop.quit)
        loop.run()
    finally:
        _bus.signal_unsubscribe(subscription)
    code, options = result.get("response", (None, {}))
    uri = options.get("uri", "")
    if code != 0 or not uri.startswith("file://"):
        raise SystemExit("screenshot refused or timed out (response %r)" % code)
    shutil.move(urllib.parse.unquote(uri[len("file://") :]), target)
    return target


def shortcut_scenario(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    shots = []

    def step(label, action, settle):
        action()
        time.sleep(settle)
        shots.append((label, screenshot(os.path.join(out_dir, "%d-%s.png" % (len(shots) + 1, label)))))

    # gtk-launch activates the running instance with a startup id, which is the
    # one reliable way to hand Capture the focus the minimize step depends on.
    step("raised", lambda: subprocess.run(["gtk-launch", APP_ID], check=True), 3)
    step("minimized", lambda: key("super+h"), 1.5)
    step("after-start", lambda: key("ctrl+alt+r"), 3)
    step("minimized-again", lambda: key("super+h"), 1.5)
    step("after-stop", lambda: key("ctrl+alt+r"), 3)

    expected = {
        "raised": "Capture on top",
        "minimized": "Capture hidden",
        "after-start": "Capture on top, recording screen with REC and a running timer",
        "minimized-again": "Capture hidden",
        "after-stop": "Capture still hidden",
    }
    for label, path in shots:
        print("%-16s %s\n%16s expect: %s" % (label, path, "", expected[label]))
    print("\nThe scenario saved a real capture. Delete it from the queue.")


def main(argv):
    if os.environ.get("XDG_SESSION_TYPE") != "wayland":
        raise SystemExit("not a Wayland session; on X11 use xdotool instead")
    if len(argv) >= 2 and argv[0] == "key":
        key(argv[1])
    elif len(argv) >= 2 and argv[0] == "screenshot":
        print(screenshot(argv[1]))
    elif argv and argv[0] == "shortcut-scenario":
        shortcut_scenario(argv[1] if len(argv) > 1 else "build/wayland-e2e")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
