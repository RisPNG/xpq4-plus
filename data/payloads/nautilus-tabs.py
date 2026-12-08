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

    def open_tabs(self, action, parameter, application):
        locations = [Gio.File.new_for_uri(uri) for uri in parameter.unpack()]
        if not locations:
            return

        window = application.get_active_window()
        if window is None:
            application.open([locations.pop(0)], "new-window")
            window = application.get_active_window()
        else:
            window.present()

        if locations:
            self.open_locations(application, window, locations)

    def open_locations(self, application, window, locations):
        while locations:
            if window is None or not window.find_property("active-slot"):
                application.open(locations, "")
                return

            slot = window.get_property("active-slot")
            if slot is None:
                application.open(locations, "")
                return
            if slot.get_property("location") is None:
                def loaded(loading_slot, property_spec):
                    if loading_slot.get_property("location") is not None:
                        loading_slot.disconnect(load_handler)
                        self.open_locations(application, window, locations)

                load_handler = slot.connect("notify::location", loaded)
                return

            if not window.activate_action("win.new-tab", None):
                application.open(locations, "")
                return
            new_slot = window.get_property("active-slot")
            if new_slot is None or new_slot == slot or not new_slot.activate_action(
                "slot.open-location", GLib.Variant("s", locations[0].get_uri())
            ):
                application.open(locations, "")
                return
            locations.pop(0)
