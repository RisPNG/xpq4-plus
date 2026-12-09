import collections
import fcntl
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

from gi.repository import Gio, GLib
from Xlib import X, Xatom, display, error
from Xlib.protocol import event


Rectangle = collections.namedtuple("Rectangle", "x y width height")
state_dir = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "winq4"
positions_file = state_dir / "window-positions.json"


def load_positions():
    try:
        state = json.loads(positions_file.read_text(encoding="utf-8"))
    except (FileNotFoundError, ValueError):
        return {}
    if not isinstance(state, dict):
        return {}
    return {key: value for key, value in state.items()
            if isinstance(value, list) and len(value) == 2 and all(type(axis) is int for axis in value)}


def store_positions(updates, replace=True):
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (state_dir / "window-positions.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        positions = load_positions()
        positions.update(updates if replace else {key: value for key, value in updates.items() if key not in positions})
        Gio.File.new_for_path(str(positions_file)).replace_contents(
            (json.dumps(positions, sort_keys=True) + "\n").encode(), None, False,
            Gio.FileCreateFlags.PRIVATE | Gio.FileCreateFlags.REPLACE_DESTINATION, None)
        return positions


def migrate_software_centre():
    command = ["/opt/trinity/bin/kreadconfig", "--file", "twinrulesrc", "--group"]
    count = subprocess.check_output([*command, "General", "--key", "count", "--default", "0"], text=True)
    for index in range(1, int(count) + 1):
        rule = [*command, str(index), "--key"]
        description = subprocess.check_output([*rule, "Description"], text=True).strip()
        if description != "WinQ4: Remember Software Centre position":
            continue
        value = subprocess.check_output([*rule, "position"], text=True).strip()
        try:
            x, y = map(int, value.split(","))
        except ValueError:
            return
        store_positions({"swcentre.exu": [x, y]}, replace=False)
        return


def intersection(a, b):
    x, y = max(a.x, b.x), max(a.y, b.y)
    width = min(a.x + a.width, b.x + b.width) - x
    height = min(a.y + a.height, b.y + b.height) - y
    return Rectangle(x, y, max(0, width), max(0, height))


def tiled(frame, areas):
    for area in areas:
        half_width, half_height = area.width // 2, area.height // 2
        for width, height in ((half_width, area.height), (area.width, half_height), (half_width, half_height)):
            if frame.width != width or frame.height != height:
                continue
            if width < area.width and frame.x not in (area.x, area.x + half_width):
                continue
            if height < area.height and frame.y not in (area.y, area.y + half_height):
                continue
            if (width < area.width or frame.x == area.x) and (height < area.height or frame.y == area.y):
                return True
    return False


class WindowPositions:
    def __init__(self, connection, root, loop, lease):
        self.connection = connection
        self.root = root
        self.loop = loop
        self.lease = lease
        self.atoms = {name: connection.intern_atom(name) for name in (
            "_NET_CLIENT_LIST", "_NET_WM_WINDOW_TYPE", "_NET_WM_WINDOW_TYPE_NORMAL",
            "_NET_WM_STATE", "_NET_WM_STATE_MAXIMIZED_VERT", "_NET_WM_STATE_MAXIMIZED_HORZ",
            "_NET_WM_STATE_FULLSCREEN", "_NET_WM_STATE_HIDDEN", "_NET_WM_STATE_SHADED",
            "_NET_WM_ALLOWED_ACTIONS", "_NET_WM_ACTION_MOVE", "_NET_FRAME_EXTENTS",
            "_NET_CURRENT_DESKTOP", "_NET_WORKAREA", "_NET_MOVERESIZE_WINDOW",
        )}
        self.excluded_states = {self.atoms["_NET_WM_STATE_" + state] for state in
                                ("MAXIMIZED_VERT", "MAXIMIZED_HORZ", "FULLSCREEN", "HIDDEN", "SHADED")}
        self.clients = {}
        self.pending_open = set()
        self.positions = load_positions()
        self.dirty = {}
        self.save_timer = 0
        self.update_areas()

    def values(self, window, name, property_type):
        prop = window.get_full_property(self.atoms[name], property_type)
        return list(prop.value) if prop is not None else []

    def update_areas(self):
        geometry = self.root.get_geometry()
        screen = Rectangle(0, 0, geometry.width, geometry.height)
        monitors = [screen]
        if self.connection.has_extension("XINERAMA") and self.connection.xinerama_is_active():
            monitors = [Rectangle(m.x, m.y, m.width, m.height)
                        for m in self.connection.xinerama_query_screens().screens] or monitors
        elif self.connection.has_extension("RANDR"):
            version = self.connection.xrandr_query_version()
            if (version.major_version, version.minor_version) >= (1, 5):
                monitors = [Rectangle(m.x, m.y, m.width_in_pixels, m.height_in_pixels)
                            for m in self.root.xrandr_get_monitors(True).monitors] or monitors
        desktops = self.values(self.root, "_NET_CURRENT_DESKTOP", Xatom.CARDINAL)
        workareas = self.values(self.root, "_NET_WORKAREA", Xatom.CARDINAL)
        start = 4 * (desktops[0] if desktops else 0)
        workarea = Rectangle(*workareas[start:start + 4]) if len(workareas) >= start + 4 else screen
        areas = [intersection(monitor, workarea) for monitor in monitors]
        self.areas = [area for area in areas if area.width > 0 and area.height > 0] or monitors

    def update_clients(self, new_windows):
        ids = self.values(self.root, "_NET_CLIENT_LIST", Xatom.WINDOW)
        for window_id in set(self.clients).difference(ids):
            del self.clients[window_id]
            self.pending_open.discard(window_id)
        for window_id in ids:
            if window_id in self.clients:
                continue
            window = self.connection.create_resource_object("window", window_id)
            window.change_attributes(event_mask=X.StructureNotifyMask, onerror=lambda *_: None)
            self.clients[window_id] = window
            if new_windows:
                self.pending_open.add(window_id)
                GLib.idle_add(self.restore, window_id)
            else:
                try:
                    self.remember(window, unseen_only=True)
                except error.BadWindow:
                    pass
        self.connection.flush()

    def normal_window(self, window, notification=None):
        kinds = self.values(window, "_NET_WM_WINDOW_TYPE", Xatom.ATOM)
        if (kinds and kinds[0] != self.atoms["_NET_WM_WINDOW_TYPE_NORMAL"]) or window.get_wm_transient_for():
            return None
        if self.excluded_states.intersection(self.values(window, "_NET_WM_STATE", Xatom.ATOM)):
            return None
        actions = self.values(window, "_NET_WM_ALLOWED_ACTIONS", Xatom.ATOM)
        if actions and self.atoms["_NET_WM_ACTION_MOVE"] not in actions:
            return None
        wm_class = window.get_wm_class()
        if not wm_class or not wm_class[1]:
            return None
        extents = self.values(window, "_NET_FRAME_EXTENTS", Xatom.CARDINAL)
        left, right, top, bottom = extents if len(extents) == 4 else (0, 0, 0, 0)
        if notification is None:
            where = self.root.translate_coords(window, 0, 0)
            geometry = window.get_geometry()
        else:
            where = geometry = notification
        frame = Rectangle(where.x - left, where.y - top, geometry.width + left + right, geometry.height + top + bottom)
        if tiled(frame, self.areas):
            return None
        return wm_class[1].casefold(), frame

    def restore(self, window_id):
        self.pending_open.discard(window_id)
        window = self.clients.get(window_id)
        if window is not None:
            try:
                resolved = self.normal_window(window)
                if resolved is not None:
                    name, frame = resolved
                    self.update_areas()
                    visible = [(intersection(frame, area), area) for area in self.areas]
                    _, area = max(visible, key=lambda pair: pair[0].width * pair[0].height)
                    x = area.x + max(0, (area.width - frame.width) // 2)
                    y = area.y + max(0, (area.height - frame.height) // 2)
                    if name in self.positions:
                        saved = Rectangle(*self.positions[name], frame.width, frame.height)
                        matches = [(intersection(saved, area), area) for area in self.areas]
                        overlap, area = max(matches, key=lambda pair: pair[0].width * pair[0].height)
                        if overlap.width and overlap.height:
                            x = min(max(saved.x, area.x), area.x + max(0, area.width - saved.width))
                            y = min(max(saved.y, area.y), area.y + max(0, area.height - saved.height))
                    if (x, y) != (frame.x, frame.y):
                        flags = X.NorthWestGravity | (1 << 8) | (1 << 9) | (2 << 12)
                        self.root.send_event(event.ClientMessage(
                            window=window, client_type=self.atoms["_NET_MOVERESIZE_WINDOW"],
                            data=(32, [flags, x & 0xffffffff, y & 0xffffffff, 0, 0])),
                            event_mask=X.SubstructureRedirectMask | X.SubstructureNotifyMask)
                        self.connection.flush()
                    else:
                        self.remember(window)
            except error.BadWindow:
                pass
        # Synchronous Xlib requests can queue events without leaving data on the socket.
        if self.connection.pending_events():
            GLib.idle_add(self.handle_events, None, GLib.IO_IN)
        return GLib.SOURCE_REMOVE

    def remember(self, window, notification=None, unseen_only=False):
        resolved = self.normal_window(window, notification)
        if resolved is None:
            return
        name, frame = resolved
        if unseen_only and name in self.positions:
            return
        position = [frame.x, frame.y]
        if self.positions.get(name) != position and any(
                (visible := intersection(frame, area)).width and visible.height for area in self.areas):
            self.positions[name] = self.dirty[name] = position
            if not self.save_timer:
                self.save_timer = GLib.timeout_add(300, self.save)

    def save(self):
        self.save_timer = 0
        if self.dirty:
            self.positions = store_positions(self.dirty)
            self.dirty.clear()
        return GLib.SOURCE_REMOVE

    def handle_events(self, fd, condition):
        if condition & (GLib.IO_HUP | GLib.IO_ERR):
            self.loop.quit()
            return GLib.SOURCE_REMOVE
        while self.connection.pending_events():
            message = self.connection.next_event()
            if message.type == X.SelectionClear and message.atom == self.lease:
                self.loop.quit()
                return GLib.SOURCE_REMOVE
            if message.type == X.PropertyNotify and message.window == self.root:
                if message.atom == self.atoms["_NET_CLIENT_LIST"]:
                    self.update_clients(True)
                elif message.atom in (self.atoms["_NET_WORKAREA"], self.atoms["_NET_CURRENT_DESKTOP"]):
                    self.update_areas()
            elif message.type == X.ConfigureNotify:
                if message.window == self.root:
                    self.update_areas()
                elif message.send_event and message.window.id not in self.pending_open:
                    window = self.clients.get(message.window.id)
                    if window is not None:
                        try:
                            self.remember(window, message)
                        except error.BadWindow:
                            pass
        return fd is not None


if __name__ == "__main__":
    if sys.argv[1:] == ["--migrate-software-centre"]:
        migrate_software_centre()
        sys.exit()

    connection = display.Display()
    screen = connection.get_default_screen()
    root = connection.screen().root
    lease = connection.intern_atom(f"_WINQ4_WINDOW_POSITIONS_S{screen}")
    version = connection.intern_atom("_WINQ4_WINDOW_POSITIONS_VERSION")
    digest = hashlib.sha256(Path(__file__).read_bytes()).hexdigest().encode()
    if sys.argv[1:] == ["--status"]:
        owner = connection.get_selection_owner(lease)
        try:
            property = owner.get_full_property(version, Xatom.STRING) if owner != X.NONE else None
        except error.BadWindow:
            property = None
        print("running" if property is not None and property.value == digest else "stopped")
        connection.close()
        sys.exit()

    loop = GLib.MainLoop()
    tracker = WindowPositions(connection, root, loop, lease)
    root.change_attributes(event_mask=X.PropertyChangeMask | X.StructureNotifyMask)
    tracker.update_clients(False)
    holder = root.create_window(0, 0, 1, 1, 0, 0, X.InputOnly, X.CopyFromParent)
    holder.change_property(version, Xatom.STRING, 8, digest)
    holder.set_selection_owner(lease, X.CurrentTime)
    connection.sync()
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, loop.quit)
    GLib.io_add_watch(connection.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                     tracker.handle_events)
    GLib.idle_add(tracker.handle_events, None, GLib.IO_IN)
    loop.run()
    tracker.save()
    connection.close()
