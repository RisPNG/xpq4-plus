import os
from pathlib import Path
from tempfile import TemporaryDirectory

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("GdkX11", "4.0")
gi.require_version("Gtk", "4.0")
gi.require_version("Nautilus", "4.0")
from gi.repository import Gdk, GdkX11, Gio, GLib, GObject, Gtk, Nautilus
from Xlib import X, Xatom, display as xlib_display, error as xlib_error


COLORS = {
    "background": ("window-bg-color", "headerbar-bg-color", "headerbar-backdrop-color",
                   "sidebar-bg-color", "sidebar-backdrop-color", "secondary-sidebar-bg-color",
                   "secondary-sidebar-backdrop-color", "dialog-bg-color", "popover-bg-color"),
    "foreground": ("window-fg-color", "headerbar-fg-color", "headerbar-border-color",
                   "sidebar-fg-color", "secondary-sidebar-fg-color", "dialog-fg-color", "popover-fg-color"),
    "windowBackground": ("view-bg-color", "card-bg-color", "thumbnail-bg-color", "scrollbar-outline-color"),
    "windowForeground": ("view-fg-color", "card-fg-color", "thumbnail-fg-color"),
    "buttonBackground": ("active-toggle-bg-color",),
    "buttonForeground": ("active-toggle-fg-color",),
    "selectBackground": ("accent-bg-color",),
    "selectForeground": ("accent-fg-color",),
    "linkColor": ("accent-color",),
}

FRAME_STYLE = """
window.winq4-native-frame {
    --window-radius: 0px;
    border-radius: 0;
    box-shadow: none;
    outline: none;
    padding: 0;
}
"""


class WinQ4Appearance(GObject.Object, Nautilus.MenuProvider):
    def __init__(self):
        super().__init__()
        display = Gdk.Display.get_default()
        if not isinstance(display, GdkX11.X11Display) or not (
            os.environ.get("TDE_FULL_SESSION") == "true" or os.environ.get("QDSK_SESSION") == "trinity"
        ):
            return

        self.settings = Gtk.Settings.get_for_display(display)
        self.icons = Gtk.IconTheme.get_for_display(display)
        self.original_icons = self.settings.get_property("gtk-icon-theme-name")
        self.icon_directory = None
        self.provider = Gtk.CssProvider()
        Gtk.StyleContext.add_provider_for_display(display, self.provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.configuration = Path(os.environ.get("TDEHOME", Path.home() / ".trinity")) / "share/config"
        self.palette_update = 0
        self.monitor = Gio.File.new_for_path(str(self.configuration)).monitor_directory(
            Gio.FileMonitorFlags.WATCH_MOVES, None
        )
        self.monitor.connect("changed", self.palette_changed)
        self.reload_palette()

        self.x11 = xlib_display.Display(display.get_name())
        self.extents = self.x11.intern_atom("_NET_FRAME_EXTENTS")
        self.wm_check = self.x11.intern_atom("_NET_SUPPORTING_WM_CHECK")
        self.windows = {}
        GLib.unix_fd_add_full(GLib.PRIORITY_DEFAULT, self.x11.fileno(), GLib.IOCondition.IN,
                              self.frame_changed)
        application = Gtk.Application.get_default()
        application.connect("shutdown", self.release_icons)
        application.connect("window-added", self.window_added)
        for window in application.get_windows():
            self.window_added(application, window)

    def palette_changed(self, monitor, file, other_file, event):
        if all(item is None or item.get_basename() != "kdeglobals" for item in (file, other_file)):
            return
        if self.palette_update:
            GLib.source_remove(self.palette_update)
        self.palette_update = GLib.timeout_add(100, self.reload_palette)

    def reload_palette(self):
        self.palette_update = 0
        palette = GLib.KeyFile()
        try:
            palette.load_from_file(str(self.configuration / "kdeglobals"), GLib.KeyFileFlags.NONE)
        except GLib.Error:
            self.provider.load_from_string(FRAME_STYLE)
            self.settings.set_property("gtk-icon-theme-name", self.original_icons)
            return GLib.SOURCE_REMOVE

        variables = []
        general = palette.get_keys("General")[0] if palette.has_group("General") else ()
        for role, names in COLORS.items():
            if role not in general:
                continue
            channels = palette.get_string("General", role).split(",")
            if len(channels) != 3 or not all(channel.isascii() and channel.isdecimal() for channel in channels):
                continue
            if any(len(channel) > 3 or int(channel) > 255 for channel in channels):
                continue
            color = "rgb(" + ", ".join(channels) + ")"
            variables.extend(f"--{name}: {color};" for name in names)
        colors = ":root { " + " ".join(variables) + " }" if variables else ""
        self.provider.load_from_string(FRAME_STYLE + colors)

        if palette.has_group("Icons") and "Theme" in palette.get_keys("Icons")[0]:
            self.apply_icons(palette.get_string("Icons", "Theme"))
        else:
            self.settings.set_property("gtk-icon-theme-name", self.original_icons)
        return GLib.SOURCE_REMOVE

    def apply_icons(self, selected):
        icon_theme = self.original_icons
        if selected and Path(selected).name == selected and any(
            (Path(directory) / selected / "index.theme").is_file() for directory in self.icons.get_search_path()
        ):
            try:
                if self.icon_directory is None:
                    self.icon_directory = TemporaryDirectory(prefix="winq4-nautilus-icons-",
                                                            ignore_cleanup_errors=True)
                    self.icons.add_search_path(self.icon_directory.name)
                theme = "WinQ4-" + selected
                index = Path(self.icon_directory.name) / theme / "index.theme"
                if not index.is_file():
                    index.parent.mkdir(exist_ok=True)
                    inherited = ",".join(dict.fromkeys((selected, self.original_icons, "Adwaita")))
                    index.write_text(f"[Icon Theme]\nName=WinQ4 Nautilus icons\nInherits={inherited}\nDirectories=\n",
                                     encoding="utf-8")
                icon_theme = theme
            except OSError:
                pass
        self.settings.set_property("gtk-icon-theme-name", icon_theme)

    def release_icons(self, application):
        if self.icon_directory is not None:
            self.icon_directory.cleanup()

    def window_added(self, application, window):
        if window.__gtype__.name != "NautilusWindow":
            return
        window.connect("map", self.request_native_frame)
        window.connect("unmap", self.release_native_frame)
        if window.get_mapped():
            self.request_native_frame(window)

    def request_native_frame(self, window):
        surface = window.get_surface()
        if not isinstance(surface, GdkX11.X11Surface) or not surface.get_xid():
            return
        try:
            wm = self.x11.screen().root.get_full_property(self.wm_check, Xatom.WINDOW)
            if wm is None or len(wm.value) != 1:
                return
            manager = self.x11.create_resource_object("window", wm.value[0])
            wm_class = manager.get_wm_class()
        except xlib_error.XError:
            return
        if not wm_class or wm_class[0].lower() != "twin":
            return

        xid = self.x11.create_resource_object("window", surface.get_xid())
        xid.change_attributes(event_mask=X.PropertyChangeMask)
        self.x11.flush()
        record = window, xid, {}
        self.windows[xid.id] = record
        surface.set_decorated(True)
        self.sync_native_frame(*record)
        self.frame_changed(None, None)

    def release_native_frame(self, window):
        window.remove_css_class("winq4-native-frame")
        for xid, record in tuple(self.windows.items()):
            if record[0] == window:
                _, xwindow, layouts = self.windows.pop(xid)
                xwindow.change_attributes(event_mask=X.NoEventMask)
                self.x11.flush()
                for widget, layout in layouts.items():
                    widget.set_decoration_layout(layout)
                break

    def frame_changed(self, fd, condition, *data):
        while self.x11.pending_events():
            event = self.x11.next_event()
            if event.type == X.PropertyNotify and event.atom == self.extents:
                if event.window.id in self.windows:
                    self.sync_native_frame(*self.windows[event.window.id])
        return GLib.SOURCE_CONTINUE

    def sync_native_frame(self, window, xwindow, layouts):
        try:
            frame = xwindow.get_full_property(self.extents, Xatom.CARDINAL)
        except xlib_error.XError:
            return
        if frame is None or len(frame.value) != 4 or frame.value[2] == 0:
            window.remove_css_class("winq4-native-frame")
            for widget, layout in layouts.items():
                widget.set_decoration_layout(layout)
            layouts.clear()
            return

        window.add_css_class("winq4-native-frame")
        pending = [window]
        while pending:
            widget = pending.pop()
            if isinstance(widget, Gtk.WindowControls) and widget not in layouts:
                layouts[widget] = widget.get_decoration_layout()
                widget.set_decoration_layout(":")
            child = widget.get_first_child()
            while child is not None:
                pending.append(child)
                child = child.get_next_sibling()
