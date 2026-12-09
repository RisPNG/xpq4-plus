import os
import subprocess
from pathlib import Path

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("GdkX11", "4.0")
gi.require_version("Gtk", "4.0")
gi.require_version("Nautilus", "4.0")
from gi.repository import Gdk, GdkX11, Gio, GLib, GObject, Gtk, Nautilus
from Xlib import X, Xatom, display as xlib_display, error as xlib_error


TRINITY_CONTROL = "$LIBEXEC/winq4-trinity-control"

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
    "selectBackground": ("accent-bg-color", "winq4-selection-bg-color"),
    "selectForeground": ("accent-fg-color",),
    "linkColor": ("accent-color",),
}

APPEARANCE = """
window.winq4-native-frame {
    --window-radius: 0px;
    border-radius: 0;
    box-shadow: none;
    outline: none;
    padding: 0;
}

.winq4-menu-bar {
    background-color: var(--headerbar-bg-color);
    color: var(--headerbar-fg-color);
    border-bottom: 1px solid var(--border-color);
}

.winq4-folder-tasks {
    padding: 6px;
    border-bottom: 1px solid var(--sidebar-border-color);
}

.nautilus-list-view listview,
.nautilus-list-view columnview,
.nautilus-grid-view gridview,
.nautilus-network-view listview {
    --accent-bg-color: var(--winq4-selection-bg-color, @accent_bg_color);
}

window.winq4-classic-layout popover.menu modelbutton {
    min-height: 24px;
}

popover.menu modelbutton:hover:not(:disabled),
popover.menu modelbutton:selected:not(:disabled) {
    background-color: var(--accent-bg-color);
    color: var(--accent-fg-color);
}
"""

MENUS = (
    ("_File", (("New _Folder", "view.new-folder"), ("New _Tab", "win.new-tab"),
               ("New _Window", "app.clone-window"), ("_Close Tab", "win.close-current-view"))),
    ("_Edit", (("_Undo", "win.undo"), ("_Redo", "win.redo"), ("Cu_t", "view.cut"),
               ("_Copy", "view.copy"), ("_Paste", "view.paste"), ("Select _All", "view.select-all"),
               ("P_references", "app.preferences"))),
    ("_View", (("_Reload", "slot.reload"), ("_Change View", "slot.files-view-mode-toggle"),
               ("Show _Hidden Files", "view.show-hidden-files"), ("_Toggle Sidebar", "win.toggle-sidebar"))),
    ("_Go", (("_Back", "slot.back"), ("_Forward", "slot.forward"), ("_Up", "slot.up"),
             ("_Home", "win.go-home"), ("_Search", "slot.focus-search"),
             ("Book_mark This Folder", "slot.bookmark-current-directory"))),
    ("_Help", (("_Keyboard Shortcuts", "win.show-help-overlay"), ("_Help", "app.help"),
               ("_About Files", "app.about"))),
)


def window_widgets(window):
    pending = [window]
    while pending:
        widget = pending.pop()
        yield widget
        child = widget.get_first_child()
        while child is not None:
            pending.append(child)
            child = child.get_next_sibling()


class WinQ4Appearance(GObject.Object, Nautilus.MenuProvider):
    def __init__(self):
        super().__init__()
        display = Gdk.Display.get_default()
        if not isinstance(display, GdkX11.X11Display):
            return

        self.x11 = xlib_display.Display(display.get_name())
        root = self.x11.screen().root
        session = root.get_full_property(self.x11.intern_atom("TDE_FULL_SESSION"), Xatom.STRING)
        if not (
            (session is not None and session.value == b"true") or
            os.environ.get("TDE_FULL_SESSION") == "true" or os.environ.get("QDSK_SESSION") == "trinity"
        ):
            self.x11.close()
            return

        schemas = Gio.SettingsSchemaSource.get_default()
        schema = schemas.lookup("com.rispeng.WinQ4", True) if schemas is not None else None
        self.classic_layout = False
        if schema is not None and schema.has_key("nautilus-classic-layout"):
            preferences = Gio.Settings.new_full(schema, None, None)
            self.classic_layout = preferences.get_boolean("nautilus-classic-layout")
        self.provider = Gtk.CssProvider()
        self.provider.load_from_string(APPEARANCE)
        Gtk.StyleContext.add_provider_for_display(display, self.provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.configuration = Path(os.environ.get("TDEHOME", Path.home() / ".trinity")) / "share/config"
        self.palette_update = 0
        self.monitor = Gio.File.new_for_path(str(self.configuration)).monitor_directory(
            Gio.FileMonitorFlags.WATCH_MOVES, None
        )
        self.monitor.connect("changed", self.palette_changed)
        self.reload_palette()

        self.extents = self.x11.intern_atom("_NET_FRAME_EXTENTS")
        self.wm_check = self.x11.intern_atom("_NET_SUPPORTING_WM_CHECK")
        self.windows = {}
        GLib.unix_fd_add_full(GLib.PRIORITY_DEFAULT, self.x11.fileno(), GLib.IOCondition.IN,
                              self.frame_changed)
        application = Gtk.Application.get_default()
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
        try:
            theme = subprocess.run([TRINITY_CONTROL, "--desktop-theme"], capture_output=True,
                                   text=True, check=True, timeout=2)
        except (OSError, subprocess.SubprocessError):
            return GLib.SOURCE_REMOVE
        variables = []
        for line in theme.stdout.splitlines():
            role, _, value = line.partition("=")
            if role in COLORS:
                variables.extend(f"--{name}: {value};" for name in COLORS[role])
        colors = ":root { " + " ".join(variables) + " }" if variables else ""
        self.provider.load_from_string(APPEARANCE + colors)
        return GLib.SOURCE_REMOVE

    def window_added(self, application, window):
        if window.__gtype__.name != "NautilusWindow":
            return
        if self.classic_layout:
            self.add_folder_controls(window)
        window.connect("map", self.request_native_frame)
        window.connect("unmap", self.release_native_frame)
        if window.get_mapped():
            self.request_native_frame(window)

    def add_folder_controls(self, window):
        # Nautilus has no layout extension point. Keep its existing toolbar, sidebar and views.
        widgets = {Gtk.Buildable.get_buildable_id(widget): widget for widget in window_widgets(window)}
        overlay = widgets.get("toast_overlay")
        split = widgets.get("split_view")
        if overlay is None or split is None or overlay.get_property("child") != split:
            return

        window.add_css_class("winq4-classic-layout")
        menus = Gio.Menu()
        for name, actions in MENUS:
            menu = Gio.Menu()
            for label, action in actions:
                menu.append(label, action)
            menus.append_submenu(name, menu)

        menu_bar = Gtk.PopoverMenuBar.new_from_model(menus)
        menu_bar.add_css_class("winq4-menu-bar")
        content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        overlay.set_property("child", None)
        content.append(menu_bar)
        content.append(split)
        split.set_vexpand(True)
        overlay.set_property("child", content)

        navigation = widgets.get("header_toolbar")
        if isinstance(navigation, Gtk.Box):
            up = Gtk.Button(icon_name="go-up-symbolic", tooltip_text="Up to Parent Folder", action_name="slot.up")
            navigation.prepend(up)

        places = widgets.get("places_sidebar")
        sidebar = split.get_property("sidebar")
        if (places is not None and sidebar is not None and sidebar.find_property("content") and
                sidebar.get_property("content") == places):
            tasks = Gtk.Expander(label="Folder Tasks", expanded=True)
            tasks.add_css_class("winq4-folder-tasks")
            actions = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
            for label, icon, action in (("New Folder", "folder-new-symbolic", "view.new-folder"),
                                        ("Folder Properties", "document-properties-symbolic", "view.current-directory-properties")):
                row = Gtk.Box(spacing=6)
                row.append(Gtk.Image.new_from_icon_name(icon))
                row.append(Gtk.Label(label=label))
                button = Gtk.Button(child=row, action_name=action)
                button.add_css_class("flat")
                actions.append(button)
            tasks.set_child(actions)

            section = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
            sidebar.set_property("content", None)
            section.append(tasks)
            section.append(places)
            sidebar.set_property("content", section)

        tab_bar = widgets.get("tab_bar")
        if (tab_bar is not None and tab_bar.find_property("start-action-widget") and
                tab_bar.get_property("start-action-widget") is None):
            new_tab = Gtk.Button(icon_name="tab-new-symbolic", tooltip_text="New Tab", action_name="win.new-tab")
            new_tab.add_css_class("flat")
            tab_bar.set_property("start-action-widget", new_tab)
            tab_bar.set_property("autohide", False)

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
        for widget in window_widgets(window):
            if isinstance(widget, Gtk.WindowControls) and widget not in layouts:
                layouts[widget] = widget.get_decoration_layout()
                widget.set_decoration_layout(":")
