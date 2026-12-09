namespace WinQ4 {
    public class TrinityBatteryPanelOperation : Operation {
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string DCOP = "/opt/trinity/bin/dcop";
        private const string POWER_MANAGER = "/opt/trinity/bin/tdepowersave";
        private const string PYTHON = "/usr/bin/python3";
        private File helper = File.new_for_path (Path.build_filename (Environment.get_user_data_dir (),
            "winq4", "helpers", "tray-order.py"));
        private File autostart = File.new_for_path (Path.build_filename (Environment.get_user_config_dir (),
            "autostart", "com.rispeng.WinQ4.TrayOrder.desktop"));
        private struct ClockSetting {
            public string group;
            public string key;
            public string type;
            public string value;
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Posix.geteuid () == 0 || (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                (Environment.get_variable ("TDE_FULL_SESSION") != "true" && Environment.get_variable ("QDSK_SESSION") != "trinity"))
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from your Trinity desktop to configure its panel.");
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Install Trinity's configuration tools to configure its panel.");
            if (!FileUtils.test (POWER_MANAGER, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test ("/usr/lib/python3/dist-packages/Xlib/display.py", FileTest.IS_REGULAR))
                return new Assessment (OptionState.UNAVAILABLE, "Install Trinity Power Manager and the tray layout dependencies.", "", true);
            return yield configure_panel (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_panel (true, cancellable);
        }

        private async Assessment configure_panel (bool write, Cancellable? cancellable) throws Error {
            var applets = (yield run_process ({ READ_CONFIG, "--file", "kickerrc", "--group", "General",
                "--key", "Applets2" }, cancellable, true, false)).strip ().split (",");
            string tray_file = "";
            string[] applets_with_tray_clock = {};
            foreach (var applet in applets) {
                if (applet == "")
                    continue;
                var desktop_file = (yield run_process ({ READ_CONFIG, "--file", "kickerrc", "--group", applet,
                    "--key", "DesktopFile" }, cancellable, true, false)).strip ();
                if (Path.get_basename (desktop_file) == "systemtrayapplet.desktop" && tray_file == "") {
                    tray_file = (yield run_process ({ READ_CONFIG, "--file", "kickerrc", "--group", applet,
                        "--key", "ConfigFile" }, cancellable, true, false)).strip ();
                }
                if (Path.get_basename (desktop_file) != "clockapplet.desktop")
                    applets_with_tray_clock += applet;
            }
            if (tray_file == "" || tray_file == "." || tray_file == ".." || Path.get_basename (tray_file) != tray_file) {
                const string reason = "Add the System Tray applet to the main Trinity panel to configure the clock and status icons.";
                if (write)
                    throw new IOError.NOT_SUPPORTED (reason);
                return new Assessment (OptionState.UNAVAILABLE, reason);
            }

            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/tray-order.py", ResourceLookupFlags.NONE);
            var entry = new KeyFile ();
            entry.set_string ("Desktop Entry", "Type", "Application");
            entry.set_string ("Desktop Entry", "Name", "XPQ4+ tray icon order");
            var command = PYTHON + " \"" + helper.get_path ().replace ("\\", "\\\\").replace ("\"", "\\\"")
                .replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%") + "\" watch \"" +
                tray_file.replace ("\\", "\\\\").replace ("\"", "\\\"")
                .replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%") + "\"";
            entry.set_string ("Desktop Entry", "Exec", command);
            entry.set_string_list ("Desktop Entry", "OnlyShowIn", {"TDE"});
            entry.set_integer ("Desktop Entry", "X-TDE-autostart-phase", 2);
            var startup = new Bytes (entry.to_data ().data);
            bool helper_matches = helper.query_exists (cancellable) && helper.load_bytes (cancellable).compare (payload) == 0;
            bool startup_matches = autostart.query_exists (cancellable) && autostart.load_bytes (cancellable).compare (startup) == 0;

            var clock_foreground = (yield run_process ({ READ_CONFIG, "--file", tray_file, "--group", "Plain",
                "--key", "Foreground_Color" }, cancellable, true, false)).strip ();
            ClockSetting[] clock_settings = {
                {"System Tray", "ShowClockInTray", "bool", "true"},
                {"General", "Type", "string", "Plain"},
                {"Plain", "Show_Seconds", "bool", "true"},
                {"Plain", "Show_Date", "bool", "true"},
                {"Plain", "Show_DayOfWeek", "bool", "true"},
                {"Date", "Foreground_Color", "string", clock_foreground}
            };
            ClockSetting[] clock_changes = {};
            foreach (var setting in clock_settings) {
                var value = (yield run_process ({ READ_CONFIG, "--file", tray_file, "--group", setting.group,
                    "--key", setting.key }, cancellable, true, false)).strip ();
                if (value != setting.value)
                    clock_changes += setting;
            }

            var power_autostart = (yield run_process ({ READ_CONFIG, "--file", "tdepowersaverc", "--group", "General",
                "--key", "Autostart", "--default", "true" }, cancellable, true, false)).strip ();
            string[] layout = { "order", "stopped" };
            if (helper_matches) {
                layout = (yield run_process ({ PYTHON, helper.get_path (), "inspect", tray_file },
                    cancellable, true, false)).strip ().split ("\n");
            }
            bool panel_changed = applets_with_tray_clock.length != applets.length;
            bool tray_changed = layout[0] != "matching" || clock_changes.length > 0;
            bool can_reload = FileUtils.test (DCOP, FileTest.IS_EXECUTABLE);
            var applications = can_reload ? (yield run_process ({ DCOP }, cancellable, false, false)).split ("\n") :
                new string[0];
            bool running = "tdepowersave" in applications;
            const string matching = "The panel shows the clock, battery, sound, network, and CopyQ in the configured order.";
            if (!write) {
                if (panel_changed || tray_changed || !startup_matches || power_autostart != "true" ||
                    layout[1] != "running" || (can_reload && !running))
                    return new Assessment (OptionState.DIFFERENT, "The Trinity tray or clock differs from the preset.");
                return new Assessment (OptionState.MATCHING, matching);
            }

            if (!helper_matches) {
                DirUtils.create_with_parents (helper.get_parent ().get_path (), 0700);
                helper.replace_contents (payload.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
            }
            if (!startup_matches) {
                DirUtils.create_with_parents (this.autostart.get_parent ().get_path (), 0700);
                autostart.replace_contents (startup.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
            }
            if (panel_changed) {
                var config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kickerrc"));
                TrinityDesktop.back_up_configuration ("desktop-battery-panel", "kickerrc",
                    config.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", "kickerrc", "--group", "General", "--key", "Applets2",
                    string.joinv (",", applets_with_tray_clock) }, cancellable, true, false);
            }
            bool restart_panel = panel_changed || clock_changes.length > 0;
            if (tray_changed) {
                var tray_config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), tray_file));
                if (tray_config.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("desktop-battery-panel", tray_file,
                        tray_config.load_bytes (cancellable).get_data (), cancellable);
                foreach (var setting in clock_changes) {
                    yield run_process ({ WRITE_CONFIG, "--file", tray_file, "--group", setting.group, "--key", setting.key,
                        "--type", setting.type, setting.value }, cancellable, true, false);
                }
                var applied = (yield run_process ({ PYTHON, helper.get_path (), "apply", tray_file }, cancellable, true, false)).split ("\n");
                restart_panel = restart_panel || applied[0] == "hidden";
            }
            if ("kicker" in applications) {
                if (restart_panel)
                    yield run_process ({ DCOP, "kicker", "kicker", "restart" }, cancellable, true, false);
                else if (tray_changed)
                    yield run_process ({ DCOP, "kicker", "SystemTrayApplet", "iconSizeChanged" }, cancellable, false, false);
            }
            if (power_autostart != "true") {
                var config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "tdepowersaverc"));
                if (config.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("desktop-battery-panel", "tdepowersaverc",
                        config.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", "tdepowersaverc", "--group", "General",
                    "--key", "Autostart", "--type", "bool", "true" }, cancellable, true, false);
            }
            if (!running) {
                var manager = new Subprocess.newv ({ POWER_MANAGER }, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                yield manager.wait_check_async (cancellable);
                output ("Started Trinity Power Manager.");
            }
            if (!helper_matches || !startup_matches || layout[1] != "running") {
                var watcher = new Subprocess.newv ({ PYTHON, helper.get_path (), "watch", tray_file },
                    SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                for (int attempt = 0; attempt < 10; attempt++) {
                    Timeout.add (100, () => {
                        configure_panel.callback ();
                        return Source.REMOVE;
                    });
                    yield;
                    if ((yield run_process ({ PYTHON, helper.get_path (), "status", tray_file },
                            cancellable, true, false)).strip () == "running")
                        return new Assessment (OptionState.MATCHING, matching);
                }
                watcher.force_exit ();
                throw new IOError.FAILED ("The system tray layout watcher did not start.");
            }
            return new Assessment (OptionState.MATCHING, matching);
        }
    }

    public class TrinityStatusNotifierOperation : ConfigurationOperation {
        private const string WATCHER = "org.kde.StatusNotifierWatcher";
        private string bridge = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "winq4-status-notifier-host");

        public TrinityStatusNotifierOperation (string identity, Json.Object specification) {
            base (identity, specification);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Posix.geteuid () == 0 || (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                (Environment.get_variable ("TDE_FULL_SESSION") != "true" && Environment.get_variable ("QDSK_SESSION") != "trinity"))
                return new Assessment (OptionState.UNAVAILABLE, "Sign in to a Trinity X11 session to set up StatusNotifierItem.");

            var state = yield base.inspect (cancellable);
            if (state.state == OptionState.MATCHING && !(yield host_registered (cancellable)))
                return new Assessment (OptionState.PARTIAL, "The tray bridge is set to start at login. There is no active StatusNotifierItem host in this session.");
            return state;
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield base.apply (cancellable);
            if (yield host_registered (cancellable))
                return;

            var launch = new Subprocess.newv ({ bridge, "--fork" },
                SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
            yield launch.wait_check_async (cancellable);
            if (!(yield host_registered (cancellable)))
                throw new IOError.FAILED ("The session's StatusNotifierItem watcher has no active tray host.");
            output ("Started the StatusNotifierItem host for Trinity.");
        }

        private async bool host_registered (Cancellable? cancellable) throws Error {
            var bus = yield Bus.get (BusType.SESSION, cancellable);
            try {
                var result = yield bus.call (WATCHER, "/StatusNotifierWatcher", "org.freedesktop.DBus.Properties", "Get",
                    new Variant ("(ss)", WATCHER, "IsStatusNotifierHostRegistered"), new VariantType ("(v)"),
                    DBusCallFlags.NO_AUTO_START, 1000, cancellable);
                return result.get_child_value (0).get_variant ().get_boolean ();
            } catch (DBusError.SERVICE_UNKNOWN error) {
                return false;
            } catch (DBusError.NAME_HAS_NO_OWNER error) {
                return false;
            }
        }
    }

    public class TrinityDesktopIconsOperation : Operation {
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string TDE_CONFIG = "/opt/trinity/bin/tde-config";
        private const string DCOP = "/opt/trinity/bin/dcop";
        private const string DESKTOP_DATA = "/opt/trinity/share/apps/kdesktop/Desktop";
        private const string HIDDEN_SHORTCUT = "[Desktop Entry]\nHidden=true\n";
        private const string[] HIDDEN_BUILT_INS =
            { "media/builtin-mydocuments", "media/builtin-printers", "media/builtin-webbrowser" };
        private const string[] SHOWN_BUILT_INS =
            { "media/builtin-mycomputer", "media/builtin-mynetworkplaces", "media/builtin-trash" };

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Posix.geteuid () == 0 || (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                (Environment.get_variable ("TDE_FULL_SESSION") != "true" && Environment.get_variable ("QDSK_SESSION") != "trinity"))
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from your Trinity desktop to configure its icons.");
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TDE_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (DESKTOP_DATA, FileTest.IS_DIR))
                return new Assessment (OptionState.UNAVAILABLE, "Install Trinity's desktop components to configure its icons.");
            return yield configure_desktop_icons (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_desktop_icons (true, cancellable);
        }

        private async Assessment configure_desktop_icons (bool write, Cancellable? cancellable) throws Error {
            var desktop_path = (yield run_process ({ TDE_CONFIG, "--userpath", "desktop" }, cancellable, true, false)).strip ();
            var desktop = File.new_for_path (desktop_path);
            var system_shortcuts = File.new_for_path (DESKTOP_DATA).enumerate_children (
                FileAttribute.STANDARD_NAME + "," + FileAttribute.STANDARD_TYPE, FileQueryInfoFlags.NOFOLLOW_SYMLINKS, cancellable);
            File[] hidden_shortcuts = {};
            File[] copied_shortcuts = {};
            FileInfo? info;
            while ((info = system_shortcuts.next_file (cancellable)) != null) {
                var name = info.get_name ();
                if (info.get_file_type () != FileType.REGULAR || !name.has_suffix (".desktop"))
                    continue;
                var shortcut = desktop.get_child (name);
                var type = shortcut.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS, cancellable);
                if (type == FileType.UNKNOWN)
                    hidden_shortcuts += shortcut;
                if (type == FileType.REGULAR && shortcut.load_bytes (cancellable).compare (
                        system_shortcuts.get_child (info).load_bytes (cancellable)) == 0)
                    copied_shortcuts += shortcut;
            }
            system_shortcuts.close (cancellable);

            var desktop_enabled = (yield run_process ({ READ_CONFIG, "--file", "kdesktoprc", "--group", "General",
                "--key", "Enabled", "--default", "true" }, cancellable, true, false)).strip ();
            var media_enabled = (yield run_process ({ READ_CONFIG, "--file", "kdesktoprc", "--group", "Media",
                "--key", "enabled", "--default", "true" }, cancellable, true, false)).strip ();
            var excluded = (yield run_process ({ READ_CONFIG, "--file", "kdesktoprc", "--group", "Media",
                "--key", "exclude" }, cancellable, true, false)).strip ();
            string[] desired_exclusions = {};
            foreach (var mime in excluded.split (",")) {
                if (mime != "" && !(mime in SHOWN_BUILT_INS))
                    desired_exclusions += mime;
            }
            foreach (var mime in HIDDEN_BUILT_INS) {
                if (!(mime in desired_exclusions))
                    desired_exclusions += mime;
            }
            var desired_exclude = string.joinv (",", desired_exclusions);
            bool config_changed = desktop_enabled != "true" || media_enabled != "false" || excluded != desired_exclude;
            bool shortcuts_changed = hidden_shortcuts.length != 0 || copied_shortcuts.length != 0;
            const string matching = "The desktop preset shows My Computer, My Network Places, and Trash.";
            const string details = "This controls Trinity's system icons and installed desktop shortcuts. Personal desktop files are preserved.";
            if (!write) {
                if (config_changed || shortcuts_changed)
                    return new Assessment (OptionState.DIFFERENT, "The Trinity desktop icons differ from the preset.", details);
                return new Assessment (OptionState.MATCHING, matching, details);
            }

            if (config_changed) {
                var config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kdesktoprc"));
                if (config.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("desktop-icons", "kdesktoprc",
                        config.load_bytes (cancellable).get_data (), cancellable);
                if (desktop_enabled != "true")
                    yield run_process ({ WRITE_CONFIG, "--file", "kdesktoprc", "--group", "General",
                        "--key", "Enabled", "--type", "bool", "true" }, cancellable, true, false);
                if (media_enabled != "false")
                    yield run_process ({ WRITE_CONFIG, "--file", "kdesktoprc", "--group", "Media",
                        "--key", "enabled", "--type", "bool", "false" }, cancellable, true, false);
                if (excluded != desired_exclude)
                    yield run_process ({ WRITE_CONFIG, "--file", "kdesktoprc", "--group", "Media",
                        "--key", "exclude", desired_exclude }, cancellable, true, false);
            }
            if (hidden_shortcuts.length > 0 && !desktop.query_exists (cancellable))
                desktop.make_directory_with_parents (cancellable);
            foreach (var shortcut in hidden_shortcuts) {
                try {
                    var stub = shortcut.create (FileCreateFlags.PRIVATE, cancellable);
                    stub.write_all (HIDDEN_SHORTCUT.data, null, cancellable);
                    stub.close (cancellable);
                } catch (IOError.EXISTS error) {
                    continue;
                }
            }
            foreach (var shortcut in copied_shortcuts) {
                var name = shortcut.get_basename ();
                var contents = shortcut.load_bytes (cancellable);
                var installed = File.new_for_path (Path.build_filename (DESKTOP_DATA, name));
                if (contents.compare (installed.load_bytes (cancellable)) != 0)
                    continue;
                TrinityDesktop.back_up_configuration ("desktop-icons", name, contents.get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", shortcut.get_path (), "--group", "Desktop Entry",
                    "--key", "Hidden", "--type", "bool", "true" }, cancellable, true, false);
            }
            if ((config_changed || shortcuts_changed) && FileUtils.test (DCOP, FileTest.IS_EXECUTABLE)) {
                var methods = (yield run_process ({ DCOP, "kdesktop", "KDesktopIface" }, cancellable, false, false)).split ("\n");
                if (shortcuts_changed && "void setIconsEnabled(bool enable)" in methods) {
                    yield run_process ({ DCOP, "kdesktop", "KDesktopIface", "setIconsEnabled", "false" }, null, true, false);
                    yield run_process ({ DCOP, "kdesktop", "KDesktopIface", "setIconsEnabled", "true" }, null, true, false);
                } else if ("void configure()" in methods) {
                    yield run_process ({ DCOP, "kdesktop", "KDesktopIface", "configure" }, cancellable, true, false);
                }
            }
            return new Assessment (OptionState.MATCHING, matching, details);
        }
    }
}
