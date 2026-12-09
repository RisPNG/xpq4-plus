import ctypes
from pathlib import Path

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Nautilus", "4.0")
from gi.repository import Gio, GLib, GObject, Gtk, Nautilus


class WinQ4Tabs(GObject.Object, Nautilus.MenuProvider):
    def __init__(self):
        super().__init__()
        application = Gtk.Application.get_default()
        action = Gio.SimpleAction.new("winq4-open-tabs", GLib.VariantType.new("as"))
        action.connect("activate", self.open_tabs, application)
        application.add_action(action)
        incoming = Gio.SimpleAction.new("winq4-open-request", GLib.VariantType.new("(asbs)"))
        incoming.connect("activate", self.handle_open, application)
        application.add_action(incoming)

        connection = application.get_dbus_connection()
        bridge = Path(GLib.get_user_data_dir(), "winq4", "helpers", "winq4-nautilus-dbus.so")
        if connection is not None and bridge.is_file():
            self.bridge = ctypes.CDLL(str(bridge))
            pointer = ctypes.pythonapi.PyCapsule_GetPointer
            pointer.argtypes = (ctypes.py_object, ctypes.c_char_p)
            pointer.restype = ctypes.c_void_p
            add_filter = self.bridge.winq4_nautilus_add_open_filter
            add_filter.argtypes = (ctypes.c_void_p,)
            add_filter.restype = ctypes.c_uint
            filter_id = add_filter(pointer(application.__gpointer__, None))
            application.connect("shutdown", lambda *_: connection.remove_filter(filter_id))

    def handle_open(self, action, parameter, application):
        uris, reveal, startup_id = parameter.unpack()
        locations = {}
        for uri in uris:
            file = Gio.File.new_for_uri(uri)
            parent = file.get_parent() if reveal else None
            location = parent if parent is not None else file
            _, selection = locations.setdefault(location.get_uri(), (location, set()))
            if parent is not None:
                selection.add(file.get_uri())
        self.open_locations(application, list(locations.values()), startup_id)

    def open_tabs(self, action, parameter, application):
        self.open_locations(application, [(Gio.File.new_for_uri(uri), set()) for uri in parameter.unpack()])

    def open_locations(self, application, locations, startup_id=None, window=None):
        if not locations:
            return

        if window not in application.get_windows():
            window = next((candidate for candidate in application.get_windows()
                           if candidate.find_property("active-slot")), None)
            if window is None:
                location, selection = locations.pop(0)
                application.open([location], "new-window")
                window = next((candidate for candidate in application.get_windows()
                               if candidate.find_property("active-slot")), None)
                if window is not None and selection:
                    slot = window.get_property("active-slot")
                    if slot is not None:
                        self.select_when_loaded(slot, location, selection)
        if window is None:
            return
        if startup_id:
            window.set_startup_id(startup_id)
        window.present()

        while locations:
            slot = window.get_property("active-slot")
            if slot is None:
                application.open([location for location, _ in locations], "")
                return
            if slot.get_property("location") is None:
                def loaded(loading_slot, property_spec):
                    if loading_slot.get_property("location") is not None:
                        loading_slot.disconnect(load_handler)
                        self.open_locations(application, locations, window=loading_slot.get_root())

                load_handler = slot.connect("notify::location", loaded)
                return

            if not window.activate_action("win.new-tab", None):
                application.open([location for location, _ in locations], "")
                return
            new_slot = window.get_property("active-slot")
            location, selection = locations[0]
            if new_slot is None or new_slot == slot or not new_slot.activate_action(
                "slot.open-location", GLib.Variant("s", location.get_uri())
            ):
                application.open([location for location, _ in locations], "")
                return
            if selection:
                self.select_when_loaded(new_slot, location, selection)
            locations.pop(0)

    def select_when_loaded(self, slot, location, selection):
        pending = 0

        def select_if_ready(current):
            nonlocal pending
            pending = 0
            folder = current.get_property("location")
            if folder is not None and folder.equal(location) and not current.get_property("loading"):
                current.disconnect(load_handler)
                current.disconnect(location_handler)
                self.select_items(current, selection)
            return GLib.SOURCE_REMOVE

        def update_selection(current, *_):
            nonlocal pending
            # The slot may announce its location before the view starts loading.
            if not pending:
                pending = GLib.idle_add(select_if_ready, current)

        load_handler = slot.connect("notify::loading", update_selection)
        location_handler = slot.connect("notify::location", update_selection)
        update_selection(slot)

    def select_items(self, slot, selection):
        children = [slot]
        while children:
            widget = children.pop()
            if isinstance(widget, (Gtk.ColumnView, Gtk.GridView)):
                model = widget.get_model()
                if model is None:
                    continue
                indices = []
                for index in range(model.get_n_items()):
                    row = model.get_item(index)
                    item = row.get_item() if isinstance(row, Gtk.TreeListRow) else row
                    if item is not None and item.find_property("file"):
                        file = item.get_property("file")
                        if file is not None and file.get_uri() in selection:
                            indices.append(index)
                for count, index in enumerate(indices):
                    model.select_item(index, count == 0)
                if indices:
                    if isinstance(widget, Gtk.ColumnView):
                        widget.scroll_to(indices[0], None, Gtk.ListScrollFlags.FOCUS, None)
                    else:
                        widget.scroll_to(indices[0], Gtk.ListScrollFlags.FOCUS, None)
                    return
            child = widget.get_first_child()
            while child is not None:
                children.append(child)
                child = child.get_next_sibling()
