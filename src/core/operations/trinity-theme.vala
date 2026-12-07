namespace WinQ4 {
    public class Xpq4PresetOperation : Operation {
        private const string TRINITY = "/opt/trinity";
        private const string LUNA = "30_WindowsXP_Luna";
        private const string LUNA_DEFINITION = TRINITY + "/share/apps/kthememanager/themes/" + LUNA + "/" + LUNA + ".xml";
        private const string INSTALLER = "/usr/bin/qsinst";
        private const string DPI_SETTER = "/usr/share/apps/q4os_system/bin/dpi_set.sh";
        private const string DPI = "96";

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
                    return new Assessment (OptionState.UNAVAILABLE, "Q4OS Setup and WinQ4's administrator helper are required to install XPQ4.");
                return new Assessment (OptionState.DIFFERENT, "XPQ4 Windows XP Luna needs to be installed.",
                    "WinQ4 installs the official XPQ4 package, then applies Luna to your Trinity session.");
            }

            if (!(yield luna_selected (cancellable)))
                return new Assessment (OptionState.PARTIAL, "XPQ4 is installed. Windows XP Luna is not selected.");

            if (!(yield reconcile_desktop_preferences (false, cancellable)))
                return new Assessment (OptionState.PARTIAL, "Windows XP Luna is selected. The desktop preferences need updating.");

            return new Assessment (OptionState.MATCHING, "Windows XP Luna and its desktop preferences are saved.");
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            if (!(yield xpq4_installed (cancellable))) {
                yield run_administrator ("apply", "desktop-xpq4-luna", null);
                if (!(yield xpq4_installed (cancellable)))
                    throw new IOError.FAILED ("The XPQ4 installer did not provide Windows XP Luna.");
            }

            if (!(yield luna_selected (cancellable))) {
                output ("Applying Windows XP Luna through Trinity Theme Manager...");
                yield run_process ({ "/usr/bin/env", "THQ_THNAME=" + LUNA, TRINITY + "/bin/ktheme_setter" }, null);
                if (!(yield luna_selected (cancellable)))
                    throw new IOError.FAILED ("Trinity Theme Manager did not select Windows XP Luna.");
            }

            yield reconcile_desktop_preferences (true, cancellable);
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

        private async bool reconcile_desktop_preferences (bool apply, Cancellable? cancellable) throws Error {
            foreach (var preference in desktop_preferences) {
                var current = yield run_process ({ TRINITY + "/bin/kreadconfig", "--file", preference.file,
                    "--group", preference.group, "--key", preference.key }, cancellable, true, false);
                if (current.strip () == preference.value)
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
}
