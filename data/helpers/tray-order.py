import re
import subprocess
import sys

from Xlib import X, display, error


READ_CONFIG = "/opt/trinity/bin/kreadconfig"
WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig"
DCOP = "/opt/trinity/bin/dcop"
PRIORITY = ("!copyq", "!Nm-applet", "!Tdenetworkmanager", "!Kmix", "!Tdepowersave")


def tray_icons(owner, xembed, watch):
    icons = {}
    if owner == X.NONE:
        return icons
    try:
        for container in owner.query_tree().children:
            try:
                if watch:
                    container.change_attributes(event_mask=X.SubstructureNotifyMask)
                for window in container.query_tree().children:
                    if watch:
                        window.change_attributes(event_mask=X.PropertyChangeMask)
                    wm_class = window.get_wm_class()
                    if wm_class and re.fullmatch(r"[^,\\\r\n]+", wm_class[1]):
                        icons["!" + wm_class[1]] = window.get_wm_name()
                    elif not wm_class and window.get_full_property(xembed, xembed) is not None:
                        icons["!"] = window.get_wm_name()
            except error.BadWindow:
                continue
    except error.BadWindow:
        pass
    return icons


def tray_configuration(filename, icons, apply=False, visibility=True):
    pinned = {token.casefold() for token in PRIORITY}
    pinned_names = {name for token, name in icons.items() if token.casefold() in pinned and name}
    order_args = ["--file", filename, "--group", "SortedTrayIcons", "--key", "SortOrder"]
    current = subprocess.check_output([READ_CONFIG, *order_args], text=True).rstrip("\n")
    order = [item for item in re.split(r"(?<!\\),", current)
             if item and item.casefold() not in pinned and item not in pinned_names]
    order.extend(token for token, name in icons.items()
                 if token.casefold() not in pinned and name not in order)
    for known in PRIORITY:
        order += [token for token in icons if token.casefold() == known.casefold()] or [known]
    desired = ",".join(dict.fromkeys(order))

    hidden_changed = False
    if visibility:
        hidden_args = ["--file", filename, "--group", "HiddenTrayIcons", "--key", "Hidden"]
        hidden = subprocess.check_output([READ_CONFIG, *hidden_args], text=True).rstrip("\n")
        visible = ",".join(item for item in re.split(r"(?<!\\),", hidden)
                           if item.casefold() not in pinned and item not in pinned_names)
        hidden_changed = hidden != visible
        if apply and hidden_changed:
            subprocess.run([WRITE_CONFIG, *hidden_args, visible], check=True)
    if current != desired and apply:
        subprocess.run([WRITE_CONFIG, *order_args, desired], check=True)
    return "hidden" if hidden_changed else "order" if current != desired else "matching"


def watch_tray(connection, tray, lease, xembed, filename):
    root = connection.screen().root
    root.change_attributes(event_mask=X.StructureNotifyMask)
    manager = connection.intern_atom("MANAGER")
    wm_class = connection.intern_atom("WM_CLASS")
    holder = root.create_window(0, 0, 1, 1, 0, 0, X.InputOnly, X.CopyFromParent)
    holder.set_selection_owner(lease, X.CurrentTime)
    connection.sync()
    owner = X.NONE
    previous = None
    while True:
        current = connection.get_selection_owner(tray)
        if current != owner and current != X.NONE:
            current.change_attributes(event_mask=X.StructureNotifyMask | X.SubstructureNotifyMask)
        owner = current
        icons = tray_icons(owner, xembed, True)
        if owner != X.NONE and icons != previous:
            if tray_configuration(filename, icons, apply=True, visibility=False) != "matching":
                subprocess.run([DCOP, "--no-user-time", "kicker", "SystemTrayApplet", "iconSizeChanged"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        previous = icons
        connection.flush()
        while True:
            event = connection.next_event()
            if event.type == X.SelectionClear and event.atom == lease:
                return
            if event.type in (X.CreateNotify, X.DestroyNotify, X.ReparentNotify, X.MapNotify, X.UnmapNotify):
                break
            if event.type == X.ClientMessage and event.client_type == manager:
                break
            if event.type == X.PropertyNotify and event.atom in (wm_class, xembed):
                break


mode, filename = sys.argv[1:]
connection = display.Display()
screen = connection.get_default_screen()
tray = connection.intern_atom(f"_NET_SYSTEM_TRAY_S{screen}")
lease = connection.intern_atom(f"_WINQ4_TRAY_ORDER_S{screen}")
xembed = connection.intern_atom("_XEMBED_INFO")
try:
    if mode == "watch":
        watch_tray(connection, tray, lease, xembed, filename)
    else:
        if mode != "status":
            windows = tray_icons(connection.get_selection_owner(tray), xembed, False)
            print(tray_configuration(filename, windows, apply=mode == "apply"))
        print("running" if connection.get_selection_owner(lease) != X.NONE else "stopped")
finally:
    connection.close()
