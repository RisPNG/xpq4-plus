import os
import subprocess
from pathlib import Path

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("Gtk", "4.0")
gi.require_version("Nautilus", "4.0")
from gi.repository import Gdk, Gio, GLib, GObject, Gtk, Nautilus


class WinQ4LocationCommand(GObject.Object, Nautilus.MenuProvider):
    def __init__(self):
        super().__init__()
        application = Gtk.Application.get_default()
        application.connect("window-added", self.window_added)
        for window in application.get_windows():
            self.window_added(application, window)

    def window_added(self, application, window):
        if window.__gtype__.name != "NautilusWindow":
            return
        # Nautilus has no location-entry extension point. Capture Enter before it navigates.
        controller = Gtk.EventControllerKey()
        controller.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
        controller.connect("key-pressed", self.location_entered)
        window.add_controller(controller)

    def location_entered(self, controller, key, keycode, state):
        if key not in (Gdk.KEY_Return, Gdk.KEY_KP_Enter) or state & Gtk.accelerator_get_default_mod_mask():
            return False

        window = controller.get_widget()
        entry = window.get_focus()
        while entry is not None and entry.__gtype__.name != "NautilusLocationEntry":
            entry = entry.get_parent()
        if entry is None or not entry.get_editable():
            return False

        slot = window.get_property("active-slot")
        location = slot.get_property("location") if slot is not None else None
        if location is None or not location.is_native():
            return False

        entered = entry.get_text()
        command = entered
        path = location.get_parse_name()
        if os.path.isabs(path) and command.startswith(path):
            command = command[len(path):].lstrip()
        if len(command) < 2 or command[0] != "$" or not command[1].isspace():
            return False
        command = command[1:].lstrip()
        if not command:
            return False
        directory = location.get_path()
        # Match Nautilus's ASCII trimming for relative locations. Keep absolute spelling intact.
        native_path = entered if os.path.isabs(entered) else os.path.join(directory, entered.strip(" \t\n\r\v\f"))
        if os.path.lexists(Gio.File.parse_name(native_path).get_path()):
            return False

        helper = Path(GLib.get_user_data_dir(), "winq4", "helpers", "winq4-nautilus-action")
        try:
            subprocess.Popen([str(helper), "execute", "--command=" + command, location.get_uri()])
        except OSError:
            entry.error_bell()
        else:
            entry.emit("cancel")
        return True
