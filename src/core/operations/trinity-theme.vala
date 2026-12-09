namespace WinQ4 {
    public class Xpq4PresetOperation : Operation {
        private const string TRINITY = "/opt/trinity";
        private const string LUNA = "30_WindowsXP_Luna";
        private const string LUNA_DEFINITION = TRINITY + "/share/apps/kthememanager/themes/" + LUNA + "/" + LUNA + ".xml";
        private const string INSTALLER = "/usr/bin/qsinst";
        private const string DPI_SETTER = "/usr/share/apps/q4os_system/bin/dpi_set.sh";
        private const string DPI = "96";
        private const string START_APPLET = "Applet_WinQ4Start";
        private const string START_CONFIG = "winq4_start_panelappletrc";
        private const string START_MODULE = "winq4_start_panelapplet.so";
        private const string START_DESKTOP = "winq4_start_panelapplet.desktop";
        private const string VIDEO_SAVER = "WinQ4Video.desktop";

        private struct Preference {
            public string file;
            public string group;
            public string key;
            public string value;
        }

        private Preference[] desktop_preferences = {
            { "kickerrc", "KMenu", "CustomIcon", "q4oslogo" },
            { "keuphoria.kssrc", "Settings", "Mode", "9" },
            { "kdesktoprc", "ScreenSaver", "Saver", "KEuphoria.desktop" },
            { "kdesktoprc", "ScreenSaver", "Enabled", "true" },
            { "kdesktoprc", "ScreenSaver", "Timeout", "1800" },
            { "kdesktoprc", "ScreenSaver", "Lock", "false" },
            { "kdesktoprc", "ScreenSaver", "DelaySaverStart", "true" },
            { "kdesktoprc", "ScreenSaver", "UseTDESAK", "false" },
            { "kdesktoprc", "ScreenSaver", "UseUnmanagedLockWindows", "false" },
            { "kdesktoprc", "ScreenSaver", "HideActiveWindowsFromSaver", "true" },
            { "kdesktoprc", "ScreenSaver", "HideCancelButton", "true" },
            { "ksplashrc", "KSplash", "Theme", "Redmond" }
        };

        private Preference[] scaling_preferences = {
            { "q4osrc", "Screen", "force_screen_dpi", DPI },
            { "kcmfonts", "General", "forceFontDPI", DPI },
            { "kcmfonts", "General", "forceFontDPIEnable", "true" }
        };

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (!FileUtils.test ("/etc/q4os/q4base.conf", FileTest.IS_REGULAR) || Posix.geteuid () == 0 ||
                Environment.get_variable ("DISPLAY") == null ||
                (Environment.get_variable ("QDSK_SESSION") != "trinity" && Environment.get_variable ("TDE_FULL_SESSION") != "true"))
                return new Assessment (OptionState.UNAVAILABLE, "Sign in to Q4OS Trinity as the desktop user to apply this preset.");

            if (!FileUtils.test (TRINITY + "/bin/ktheme_setter", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TRINITY + "/bin/kwriteconfig", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TRINITY + "/bin/kreadconfig", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TRINITY + "/bin/keuphoria.kss", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TRINITY + "/share/apps/ksplash/Themes/Redmond/Theme.rc", FileTest.IS_REGULAR) ||
                !FileUtils.test (DPI_SETTER, FileTest.IS_REGULAR))
                return new Assessment (OptionState.UNAVAILABLE, "The Q4OS Trinity theme, screen saver, splash, or scaling tools are missing.");

            if (!(yield xpq4_installed (cancellable))) {
                if (!FileUtils.test (INSTALLER, FileTest.IS_EXECUTABLE) || !FileUtils.test (Config.HELPER_PATH, FileTest.IS_EXECUTABLE))
                    return new Assessment (OptionState.UNAVAILABLE, "Q4OS Setup and XPQ4+'s administrator helper are required to install XPQ4.");
                return new Assessment (OptionState.DIFFERENT, "XPQ4 Windows XP Luna needs to be installed.",
                    "XPQ4+ installs the official XPQ4 package, then applies Luna to your Trinity session.");
            }

            if (!(yield luna_selected (cancellable)))
                return new Assessment (OptionState.PARTIAL, "XPQ4 is installed. Windows XP Luna is not selected.");

            if (!(yield reconcile_desktop_preferences (false, cancellable)))
                return new Assessment (OptionState.PARTIAL, "Windows XP Luna is selected. The desktop preferences need updating.");

            if (yield reconcile_start_button (false, cancellable))
                return new Assessment (OptionState.PARTIAL, "Windows XP Luna is selected. The Start button chevron needs to be hidden.");

            return new Assessment (OptionState.MATCHING, "Windows XP Luna and its desktop preferences are saved.");
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            bool install_theme = !(yield xpq4_installed (cancellable));
            Option[] preserved = {};
            if (install_theme || !(yield luna_selected (cancellable))) {
                var catalogue = new Catalogue ();
                for (uint index = 0; index < catalogue.options.get_n_items (); index++) {
                    var option = (Option) catalogue.options.get_item (index);
                    if (option.id != "appearance-desktop-fonts" && option.id != "desktop-battery-panel" &&
                        option.id != "appearance-trinity-progress" && option.id != "appearance-video-screensaver")
                        continue;
                    yield option.detect (cancellable);
                    if (option.state == OptionState.MATCHING)
                        preserved += option;
                }
            }

            if (install_theme) {
                yield run_administrator ("apply", "desktop-xpq4-luna", null);
                if (!(yield xpq4_installed (cancellable)))
                    throw new IOError.FAILED ("The XPQ4 installer did not provide Windows XP Luna.");
            }

            bool switched_theme = !(yield luna_selected (cancellable));
            if (switched_theme) {
                output ("Applying Windows XP Luna through Trinity Theme Manager...");
                yield run_process ({ "/usr/bin/env", "THQ_THNAME=" + LUNA, TRINITY + "/bin/ktheme_setter" }, null);
                if (!(yield luna_selected (cancellable)))
                    throw new IOError.FAILED ("Trinity Theme Manager did not select Windows XP Luna.");
            }

            yield reconcile_desktop_preferences (true, cancellable);
            var panel = new Xpq4PanelCleanupOperation ();
            bool panel_changed = yield reconcile_start_button (true, cancellable);
            if (switched_theme && (yield panel.clean_panel (true, cancellable)))
                panel_changed = true;
            if (panel_changed)
                yield panel.reload_panel (cancellable);
            foreach (var option in preserved) {
                ulong handler = option.output.connect ((text) => output (text));
                try {
                    yield option.perform (PlanAction.APPLY, cancellable);
                } finally {
                    option.disconnect (handler);
                }
            }
            output ("Sign out and sign back in to load the saved Trinity settings.");
        }

        private async bool xpq4_installed (Cancellable? cancellable) throws Error {
            if (!FileUtils.test (LUNA_DEFINITION, FileTest.IS_REGULAR))
                return false;
            var status = yield run_process ({ "/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}",
                "xpq4-trinity" }, cancellable, false, false);
            return status.strip () == "installed";
        }

        private async bool luna_selected (Cancellable? cancellable) throws Error {
            var theme = yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", "kcmthememanagerrc",
                "--group", "General", "--key", "CurrentTheme" }, cancellable, true, false);
            return theme.strip () == LUNA;
        }

        internal async bool reconcile_start_button (bool write, Cancellable? cancellable) throws Error {
            var panel_path = Path.build_filename (TrinityDesktop.config_directory (), "kickerrc");
            var applets = (yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", panel_path,
                "--group", "General", "--key", "Applets2" }, cancellable, true, false)).strip ();
            if (applets == "")
                throw new IOError.NOT_SUPPORTED ("Save the Trinity panel layout before configuring the Start button.");

            var home = TrinityDesktop.home_directory ();
            var paths = new string[] {
                Path.build_filename (home, "lib", "trinity", START_MODULE),
                Path.build_filename (home, "share", "apps", "kicker", "applets", START_DESKTOP)
            };
            bool changed = false;
            foreach (var path in paths) {
                var source = File.new_for_path (Path.build_filename (Config.LIBEXEC_DIR, Path.get_basename (path)));
                var payload = source.load_bytes (cancellable);
                var destination = File.new_for_path (path);
                if (destination.query_exists (cancellable) &&
                    destination.load_bytes (cancellable).compare (payload) == 0)
                    continue;
                if (!write)
                    return true;
                var directory = destination.get_parent ();
                if (!directory.query_exists (cancellable))
                    directory.make_directory_with_parents (cancellable);
                destination.replace_contents (payload.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
                changed = true;
            }

            var registered = (yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", panel_path,
                "--group", START_APPLET, "--key", "DesktopFile" }, cancellable, true, false)).strip ();
            var config = (yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", panel_path,
                "--group", START_APPLET, "--key", "ConfigFile" }, cancellable, true, false)).strip ();
            bool added = START_APPLET in applets.split (",");
            if (added && registered == START_DESKTOP && config == START_CONFIG)
                return changed;
            if (!write)
                return true;

            var panel = File.new_for_path (panel_path).load_bytes (cancellable);
            TrinityDesktop.back_up_configuration ("desktop-xpq4-luna", "kickerrc", panel.get_data (), cancellable);
            yield run_process ({ TRINITY + "/bin/kwriteconfig", "--file", panel_path,
                "--group", START_APPLET, "--key", "FreeSpace2", "1" }, cancellable);
            yield run_process ({ TRINITY + "/bin/kwriteconfig", "--file", panel_path,
                "--group", START_APPLET, "--key", "ConfigFile", START_CONFIG }, cancellable);
            yield run_process ({ TRINITY + "/bin/kwriteconfig", "--file", panel_path,
                "--group", START_APPLET, "--key", "DesktopFile", START_DESKTOP }, cancellable);
            if (!added)
                yield run_process ({ TRINITY + "/bin/kwriteconfig", "--file", panel_path,
                    "--group", "General", "--key", "Applets2", applets + "," + START_APPLET }, cancellable);
            return true;
        }

        private async bool reconcile_desktop_preferences (bool apply, Cancellable? cancellable) throws Error {
            foreach (var preference in desktop_preferences) {
                var current = yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", preference.file,
                    "--group", preference.group, "--key", preference.key }, cancellable, true, false);
                if (current.strip () == preference.value)
                    continue;
                if (preference.key == "Saver" && current.strip () == VIDEO_SAVER &&
                    FileUtils.test (Path.build_filename (TrinityDesktop.home_directory (), "share", "applnk",
                        "System", "ScreenSavers", VIDEO_SAVER), FileTest.IS_REGULAR))
                    continue;
                if (!apply)
                    return false;
                yield run_process ({ TRINITY + "/bin/kwriteconfig", "--file", preference.file, "--group", preference.group,
                    "--key", preference.key, preference.value }, cancellable);
            }

            foreach (var preference in scaling_preferences) {
                var current = yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", preference.file,
                    "--group", preference.group, "--key", preference.key }, cancellable, true, false);
                if (current.strip () == preference.value)
                    continue;
                if (!apply)
                    return false;
                yield run_process ({ "/usr/bin/dash", DPI_SETTER, DPI }, cancellable);
                break;
            }
            return true;
        }
    }

    public class TrinityProgressThemeOperation : Operation {
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string STYLE = "winq4-progress";
        private const string MODULE = "winq4_progress_style.so";

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Posix.geteuid () == 0 || (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                (Environment.get_variable ("TDE_FULL_SESSION") != "true" && Environment.get_variable ("QDSK_SESSION") != "trinity"))
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from your Trinity desktop to configure its progress bars.");
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (Path.build_filename (Config.LIBEXEC_DIR, MODULE), FileTest.IS_REGULAR))
                return new Assessment (OptionState.UNAVAILABLE, "Install XPQ4+'s Trinity progress style and the Trinity configuration tools.");
            return yield configure_style (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_style (true, cancellable);
        }

        private async Assessment configure_style (bool write, Cancellable? cancellable) throws Error {
            var source = File.new_for_path (Path.build_filename (Config.LIBEXEC_DIR, MODULE));
            var destination = File.new_for_path (Path.build_filename (TrinityDesktop.home_directory (),
                "lib", "trinity", "plugins", "styles", MODULE));
            var payload = source.load_bytes (cancellable);
            bool module_matches = destination.query_exists (cancellable) &&
                destination.load_bytes (cancellable).compare (payload) == 0;
            var selected = (yield run_process ({READ_CONFIG, "--file", "kdeglobals", "--group", "General",
                "--key", "widgetStyle"}, cancellable, true, false)).strip ();
            bool style_matches = selected.down () == STYLE;

            if (!write && (!module_matches || !style_matches))
                return new Assessment (OptionState.DIFFERENT, "The Trinity progress style is not active.");

            if (!module_matches) {
                var directory = destination.get_parent ();
                if (!directory.query_exists (cancellable))
                    directory.make_directory_with_parents (cancellable);
                destination.replace_contents (payload.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
            }
            if (!style_matches) {
                var globals = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kdeglobals"));
                if (globals.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("appearance-trinity-progress", "kdeglobals",
                        globals.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({WRITE_CONFIG, "--file", "kdeglobals", "--group", "General",
                    "--key", "WinQ4ProgressBase", selected}, cancellable, true, false);
                yield run_process ({WRITE_CONFIG, "--file", "kdeglobals", "--group", "General",
                    "--key", "widgetStyle", STYLE}, cancellable, true, false);
            }
            if (write && (!module_matches || !style_matches))
                output ("Restart open Trinity apps to hide progress-bar percentages.");
            return new Assessment (OptionState.MATCHING, "Trinity progress bars use the selected style without percentage labels.");
        }
    }

    public class Xpq4PanelCleanupOperation : Operation {
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string DCOP = "/opt/trinity/bin/dcop";
        private const string DESKTOP_ACCESS = "DesktopButton_1";
        private const string KONQUEROR = "ServiceButton_1";
        private const string KONQUEROR_STORAGE_ID = "tde-konqbrowser.desktop";
        private const string KONQUEROR_DESKTOP_FILE = "/opt/trinity/share/applications/tde/konqbrowser.desktop";

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Posix.geteuid () == 0 || (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                (Environment.get_variable ("TDE_FULL_SESSION") != "true" && Environment.get_variable ("QDSK_SESSION") != "trinity"))
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from your Trinity desktop to configure its panel.");
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Install Trinity's configuration tools to configure its panel.");
            if (yield clean_panel (false, cancellable))
                return new Assessment (OptionState.DIFFERENT, "The XPQ4 panel has a Desktop Access button or a Konqueror launcher.");
            return new Assessment (OptionState.MATCHING, "The XPQ4 Desktop Access and Konqueror buttons are absent.");
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            if (yield clean_panel (true, cancellable))
                yield reload_panel (cancellable);
        }

        internal async bool clean_panel (bool write, Cancellable? cancellable) throws Error {
            var path = Path.build_filename (TrinityDesktop.config_directory (), "kickerrc");
            if (!FileUtils.test (path, FileTest.IS_REGULAR))
                return false;

            var items = (yield run_process ({ READ_CONFIG, "--file", path, "--group", "General",
                "--key", "Applets2" }, cancellable, true, false)).strip ().split (",");
            bool remove_konqueror = false;
            if (KONQUEROR in items) {
                var storage_id = (yield run_process ({ READ_CONFIG, "--file", path, "--group", KONQUEROR,
                    "--key", "StorageId" }, cancellable, true, false)).strip ();
                var desktop_file = (yield run_process ({ READ_CONFIG, "--file", path, "--group", KONQUEROR,
                    "--key", "DesktopFile" }, cancellable, true, false)).strip ();
                remove_konqueror = (storage_id == "" || storage_id == KONQUEROR_STORAGE_ID) &&
                    (desktop_file == "" || desktop_file == KONQUEROR_DESKTOP_FILE) &&
                    (storage_id != "" || desktop_file != "");
            }
            if (!(DESKTOP_ACCESS in items) && !remove_konqueror)
                return false;
            if (!write)
                return true;

            string[] remaining = {};
            foreach (var item in items) {
                if (item != DESKTOP_ACCESS && (item != KONQUEROR || !remove_konqueror))
                    remaining += item;
            }
            var original = File.new_for_path (path).load_bytes (cancellable);
            TrinityDesktop.back_up_configuration ("desktop-xpq4-panel-cleanup", "kickerrc", original.get_data (), cancellable);
            yield run_process ({ WRITE_CONFIG, "--file", path, "--group", "General", "--key", "Applets2",
                string.joinv (",", remaining) }, cancellable);
            return true;
        }

        internal async void reload_panel (Cancellable? cancellable) throws Error {
            if (FileUtils.test (DCOP, FileTest.IS_EXECUTABLE)) {
                var panel = yield run_process ({ DCOP, "kicker", "kicker" }, cancellable, false, false);
                if ("void restart()" in panel.split ("\n")) {
                    yield run_process ({ DCOP, "kicker", "kicker", "restart" }, cancellable);
                    return;
                }
            }
            output ("The panel changes will load when Trinity's panel next starts.");
        }
    }
}
