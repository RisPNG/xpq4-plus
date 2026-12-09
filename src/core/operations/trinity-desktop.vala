namespace WinQ4 {
    internal class TrinityDesktop {
        internal const string INPUT_ACTION_TRIGGER = "^(Data(?:_[0-9]+)+)Triggers[0-9]+$";
        internal const string CONTROL_HELPER = Config.LIBEXEC_DIR + "/winq4-trinity-control";
        internal const string[] PANEL_RESTART = { "/opt/trinity/bin/dcop", "--no-user-time", "kicker", "kicker", "restart" };
        internal const string[] WINDOW_MANAGER_RELOAD = {
            "/opt/trinity/bin/dcop", "--no-user-time", "twin", "KWinInterface", "reconfigure"
        };

        internal static string home_directory () {
            return Environment.get_variable ("TDEHOME") ?? Path.build_filename (Environment.get_home_dir (), ".trinity");
        }

        internal static string config_directory () {
            return Path.build_filename (home_directory (), "share", "config");
        }

        internal static void back_up_configuration (string feature, string filename, uint8[] contents,
                                                    Cancellable? cancellable) throws Error {
            var timestamp = new DateTime.now_utc ().format ("%Y%m%dT%H%M%S%fZ");
            var backup = File.new_for_path (Path.build_filename (Environment.get_user_state_dir (), "winq4", "backups",
                feature, timestamp, filename));
            backup.get_parent ().make_directory_with_parents (cancellable);
            backup.replace_contents (contents, null, false, FileCreateFlags.PRIVATE, null, cancellable);
        }

        internal static KeyFile parse_configuration (string contents, out HashTable<string, string> deletions) throws Error {
            var settings = new KeyFile ();
            deletions = new HashTable<string, string> (str_hash, str_equal);
            if (contents == "")
                return settings;

            // Trinity writes deleted keys as bare entries. Preserve their positions through KeyFile edits.
            var deletion = new Regex ("""^[ \t]*[^ \t#;=\[\]\r\n][^=\[\]\r\n]*(?:\[[^=\[\]$\r\n]+\])?\[\$d\][ \t]*\r?$""");
            var prefix = "winq4-deletion-";
            while (contents.contains (prefix))
                prefix = "_" + prefix;
            var lines = contents.split ("\n");
            for (int index = 0; index < lines.length; index++) {
                if (!deletion.match (lines[index]))
                    continue;
                var placeholder = "%s%d=".printf (prefix, index);
                deletions.insert (placeholder, lines[index]);
                lines[index] = placeholder;
            }
            var compatible = string.joinv ("\n", lines);
            settings.load_from_data (compatible, compatible.length, KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
            return settings;
        }

        internal static string serialize_configuration (KeyFile settings, HashTable<string, string> deletions) {
            var contents = settings.to_data ();
            if (deletions.size () == 0)
                return contents;
            var restored = contents.split ("\n");
            for (int index = 0; index < restored.length; index++) {
                var line = deletions.lookup (restored[index]);
                if (line != null)
                    restored[index] = line;
            }
            return string.joinv ("\n", restored);
        }

        internal static string merge_window_rule (string existing, string desired, bool remove = false) throws Error {
            HashTable<string, string> deletions;
            var current = parse_configuration (existing, out deletions);
            var rule = new KeyFile ();
            rule.load_from_data (desired, desired.length, KeyFileFlags.NONE);
            var description = rule.get_string ("1", "Description");
            var count = current.has_group ("General") && current.has_key ("General", "count")
                ? current.get_integer ("General", "count") : 0;
            int managed_index = 0;
            for (int index = 1; index <= count; index++) {
                var group = index.to_string ();
                if (current.has_group (group) && current.has_key (group, "Description") &&
                    current.get_string (group, "Description") == description) {
                    managed_index = index;
                    break;
                }
            }
            if (remove && managed_index == 0)
                return existing;
            var managed_group = managed_index == 0 ? "1" : managed_index.to_string ();
            if (!remove && managed_index != 0) {
                // TWin owns the learned values for Remember rules that have no preset value.
                foreach (var key in rule.get_keys ("1")) {
                    if (!key.has_suffix ("rule") || rule.get_string ("1", key) != "4")
                        continue;
                    var remembered = key.substring (0, key.length - "rule".length);
                    if (!rule.has_key ("1", remembered) && current.has_key (managed_group, remembered))
                        rule.set_value ("1", remembered, current.get_value (managed_group, remembered));
                }
            }
            var rule_keys = rule.get_keys ("1");
            if (!remove && managed_index != 0 && current.get_keys (managed_group).length == rule_keys.length) {
                bool matches = true;
                foreach (var key in rule_keys)
                    matches = matches && current.has_key (managed_group, key) && current.get_value (managed_group, key) == rule.get_value ("1", key);
                if (matches)
                    return existing;
            }

            var updated = new KeyFile ();
            foreach (var group in current.get_groups ()) {
                var destination = group;
                int index;
                if (int.try_parse (group, out index) && index > 0 && group == index.to_string ()) {
                    if (index == managed_index)
                        continue;
                    if (managed_index == 0)
                        destination = (index + 1).to_string ();
                    else if (remove && index > managed_index && index <= count)
                        destination = (index - 1).to_string ();
                }
                foreach (var key in current.get_keys (group)) {
                    updated.set_value (destination, key, current.get_value (group, key));
                    updated.set_comment (destination, key, current.get_comment (group, key));
                }
                if (updated.has_group (destination))
                    updated.set_comment (destination, null, current.get_comment (group, null));
            }
            if (!remove) {
                foreach (var key in rule_keys)
                    updated.set_value (managed_group, key, rule.get_value ("1", key));
            }
            updated.set_integer ("General", "count", remove ? count - 1 : managed_index == 0 ? count + 1 : count);
            updated.set_comment (null, null, current.get_comment (null, null));
            return serialize_configuration (updated, deletions);
        }

        internal static bool input_action_enabled (KeyFile bindings, string action) throws Error {
            for (var group = action; group.last_index_of_char ('_') >= 0;
                 group = group.substring (0, group.last_index_of_char ('_'))) {
                if (bindings.has_key (group, "Enabled") && !bindings.get_boolean (group, "Enabled"))
                    return false;
            }
            return true;
        }

        internal static HashTable<string, string> global_shortcuts () throws Error {
            var shortcuts_by_key = new HashTable<string, string> (str_hash, str_equal);
            var path = Path.build_filename (config_directory (), "kdeglobals");
            if (!FileUtils.test (path, FileTest.EXISTS))
                return shortcuts_by_key;
            string raw;
            FileUtils.get_contents (path, out raw);
            bool in_shortcuts = false;
            foreach (var line in raw.split ("\n")) {
                if (line.has_prefix ("[")) {
                    in_shortcuts = line.chomp () == "[Global Shortcuts]";
                } else if (in_shortcuts && !line.has_prefix ("#")) {
                    var parts = line.split ("=", 2);
                    if (parts.length == 2) {
                        foreach (var shortcut in parts[1].split (";"))
                            shortcuts_by_key.insert (shortcut.strip (), parts[0].strip ());
                    }
                }
            }
            return shortcuts_by_key;
        }
    }

    public class TrinitySuperMenuOperation : Operation {
        private const string CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string GROUP = "Global Shortcuts";
        private const string MENU = "Popup Launch Menu";
        private const string SUPER_KEY = "Super_L";
        private const string LEGACY_HELPER_SHA256 = "85e683bcb2097c843389918cc9dc79db09c8bfc20cd04921e85a10a4bbe85976";
        private File helper = File.new_for_path (Path.build_filename (Environment.get_user_data_dir (),
            "winq4", "helpers", "super-menu"));
        private File autostart = File.new_for_path (Path.build_filename (Environment.get_user_config_dir (),
            "autostart", "com.rispeng.WinQ4.SuperMenu.desktop"));

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" ||
                (Environment.get_variable ("DISPLAY") ?? "") == "")
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from a Trinity X11 session to configure the Super key.");
            if (!FileUtils.test ("/opt/trinity/bin/dcop", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (CONFIG, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (TrinityDesktop.CONTROL_HELPER, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Install XPQ4+ with its Trinity helper to configure the Super key.");
            return yield configure_super_menu (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_super_menu (true, cancellable);
        }

        private async bool super_menu_running (Cancellable? cancellable) throws Error {
            var status = yield run_process ({helper.get_path (), "--status"}, cancellable, true, false);
            return status.strip () == "running";
        }

        public async bool managed_helper_needs_update (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" ||
                (Environment.get_variable ("DISPLAY") ?? "") == "" ||
                !FileUtils.test (TrinityDesktop.CONTROL_HELPER, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (helper.get_path (), FileTest.IS_EXECUTABLE) || !autostart.query_exists ())
                return false;
            bool legacy;
            try {
                var installed = helper.load_bytes (cancellable);
                var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/super-menu", ResourceLookupFlags.NONE);
                legacy = Checksum.compute_for_bytes (ChecksumType.SHA256, installed) == LEGACY_HELPER_SHA256;
                if (!legacy && installed.compare (payload) != 0)
                    return false;
                var entry = new KeyFile ();
                entry.load_from_file (autostart.get_path (), KeyFileFlags.NONE);
                var executable = helper.get_path ().replace ("\\", "\\\\").replace ("\"", "\\\"")
                    .replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%");
                if (!entry.has_key ("Desktop Entry", "Exec") || entry.get_string ("Desktop Entry", "Exec") != "\"" + executable + "\"" ||
                    (entry.has_key ("Desktop Entry", "Hidden") && entry.get_boolean ("Desktop Entry", "Hidden")))
                    return false;
            } catch (IOError.CANCELLED error) {
                throw error;
            } catch (Error error) {
                return false;
            }
            return legacy || !(yield super_menu_running (cancellable));
        }

        private async Assessment configure_super_menu (bool write, Cancellable? cancellable) throws Error {
            string[] read_menu = {CONFIG, "--file", "kdeglobals", "--group", GROUP, "--key", MENU};
            var current = (yield run_process (read_menu, cancellable, true, false)).strip ();
            string[] shortcuts = {};
            bool menu_uses_super = false;
            foreach (var value in current.split (";")) {
                var key = value.strip ();
                if (key.has_prefix ("default(") && key.has_suffix (")"))
                    key = key.substring (8, key.length - 9);
                if (key == SUPER_KEY)
                    menu_uses_super = true;
                else if (key != "" && key != "none")
                    shortcuts += key;
            }
            var global_keys = TrinityDesktop.global_shortcuts ();
            var super_owner = global_keys.lookup (SUPER_KEY) ?? global_keys.lookup ("default(" + SUPER_KEY + ")");
            if (super_owner != null && super_owner != MENU)
                throw new IOError.BUSY ("Left Super is already assigned to %s in Trinity's global shortcuts.", super_owner);
            var input_actions = Path.build_filename (TrinityDesktop.config_directory (), "khotkeysrc");
            if (FileUtils.test (input_actions, FileTest.EXISTS)) {
                string contents;
                FileUtils.get_contents (input_actions, out contents);
                var bindings = TrinityDesktop.parse_configuration (contents, null);
                var triggers = new Regex (TrinityDesktop.INPUT_ACTION_TRIGGER);
                foreach (var group in bindings.get_groups ()) {
                    MatchInfo trigger;
                    if (!triggers.match (group, 0, out trigger) || !bindings.has_key (group, "Key"))
                        continue;
                    var keys = bindings.get_value (group, "Key").split (";");
                    if (SUPER_KEY in keys &&
                        TrinityDesktop.input_action_enabled (bindings, trigger.fetch (1)))
                        throw new IOError.BUSY ("Left Super is already assigned in Trinity's Input Actions.");
                }
            }
            var desired = menu_uses_super ? (shortcuts.length == 0 ? "none" : string.joinv (";", shortcuts)) : current;
            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/super-menu", ResourceLookupFlags.NONE);
            var entry = new KeyFile ();
            entry.set_string ("Desktop Entry", "Type", "Application");
            entry.set_string ("Desktop Entry", "Name", "XPQ4+ Super key");
            var executable = helper.get_path ().replace ("\\", "\\\\").replace ("\"", "\\\"")
                .replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%");
            entry.set_string ("Desktop Entry", "Exec", "\"" + executable + "\"");
            entry.set_string_list ("Desktop Entry", "OnlyShowIn", {"TDE"});
            entry.set_integer ("Desktop Entry", "X-TDE-autostart-phase", 2);
            var startup = new Bytes (entry.to_data ().data);

            bool helper_matches = FileUtils.test (helper.get_path (), FileTest.IS_EXECUTABLE) &&
                helper.load_bytes (cancellable).compare (payload) == 0;
            bool startup_matches = false;
            try {
                startup_matches = autostart.load_bytes (cancellable).compare (startup) == 0;
            } catch (IOError.NOT_FOUND error) {
            }
            if (!write) {
                if (current == desired && helper_matches && startup_matches) {
                    if (yield super_menu_running (cancellable))
                        return new Assessment (OptionState.MATCHING, "Left Super opens the menu on a solo tap.");
                    return new Assessment (OptionState.PARTIAL, "The Super key menu helper is configured but is not running.");
                }
                return new Assessment (OptionState.DIFFERENT, "Set up the menu to open only when Left Super is tapped by itself.");
            }

            if (!helper_matches) {
                DirUtils.create_with_parents (helper.get_parent ().get_path (), 0700);
                helper.replace_contents (payload.get_data (), null, false, FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION,
                    null, cancellable);
                helper.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700, FileQueryInfoFlags.NONE, cancellable);
            }
            if (!startup_matches) {
                DirUtils.create_with_parents (autostart.get_parent ().get_path (), 0700);
                autostart.replace_contents (startup.get_data (), null, false, FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION,
                    null, cancellable);
            }
            bool menu_changed = current != desired;
            if (menu_changed) {
                var globals = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kdeglobals"));
                if (globals.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("desktop-super-menu", "kdeglobals",
                        globals.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({"/opt/trinity/bin/kwriteconfig", "--file", "kdeglobals", "--group", GROUP,
                    "--key", MENU, desired}, cancellable);
            }
            Subprocess? activation = null;
            try {
                if (menu_changed)
                    yield run_process ({TrinityDesktop.CONTROL_HELPER, "--reload-shortcuts"}, cancellable);
                activation = new Subprocess.newv ({helper.get_path ()}, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                for (int attempt = 0; attempt < 10; attempt++) {
                    Timeout.add (100, () => {
                        configure_super_menu.callback ();
                        return Source.REMOVE;
                    });
                    yield;
                    if (yield super_menu_running (cancellable))
                        return new Assessment (OptionState.MATCHING, "Left Super opens the menu on a solo tap.");
                }
                throw new IOError.FAILED ("The Super key menu helper did not start.");
            } catch (Error error) {
                activation?.force_exit ();
                if (menu_changed && (yield run_process (read_menu, null, true, false)).strip () == desired) {
                    yield run_process ({"/opt/trinity/bin/kwriteconfig", "--file", "kdeglobals", "--group", GROUP,
                        "--key", MENU, current}, null, true, false);
                    yield run_process ({TrinityDesktop.CONTROL_HELPER, "--reload-shortcuts"}, null, true, false);
                }
                throw error;
            }
        }
    }

    public class TrinityClipboardOperation : Operation {
        internal const string COPYQ = "/usr/bin/copyq";
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string DCOP = "/opt/trinity/bin/dcop";

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" ||
                (Environment.get_variable ("DISPLAY") ?? "") == "")
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from a Trinity desktop session to change clipboard managers.");
            if (!FileUtils.test (COPYQ, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Install CopyQ first.", "", true);
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (DCOP, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Install Trinity's configuration and session tools to change clipboard managers.");
            return yield configure_clipboard_manager (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_clipboard_manager (true, cancellable);
        }

        internal static async void configure_copyq (string[] preferences, Cancellable? cancellable) throws Error {
            string[] command = { COPYQ, "--start-server", "config" };
            foreach (var value in preferences)
                command += value;
            var process = new Subprocess.newv (command, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
            yield process.wait_check_async (cancellable);
        }

        private async Assessment configure_clipboard_manager (bool write, Cancellable? cancellable) throws Error {
            var startup = File.new_for_path (Path.build_filename (Environment.get_user_config_dir (), "autostart"));
            var legacy = startup.get_child ("com.github.hluk.copyq.desktop");
            bool legacy_exists = legacy.query_exists (cancellable);
            var native_path = startup.get_child ("copyq.desktop").get_path ();
            var native_launcher = new DesktopAppInfo.from_filename (native_path);
            bool native_enabled = native_launcher != null && !native_launcher.get_is_hidden ();
            var klipper_autostart = (yield run_process ({ READ_CONFIG, "--file", "klipperrc", "--group", "General",
                "--key", "AutoStart", "--default", "true" }, cancellable, true, false)).strip ();
            var panel_config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kickerrc"));
            string[] remaining_applets = {};
            bool klipper_applet = false;
            if (panel_config.query_exists (cancellable)) {
                var applets = (yield run_process ({ READ_CONFIG, "--file", panel_config.get_path (), "--group", "General",
                    "--key", "Applets2" }, cancellable, true, false)).strip ().split (",");
                foreach (var applet in applets) {
                    if (applet.has_prefix ("Applet_")) {
                        var desktop_file = (yield run_process ({ READ_CONFIG, "--file", panel_config.get_path (),
                            "--group", applet, "--key", "DesktopFile" }, cancellable, true, false)).strip ();
                        if (Path.get_basename (desktop_file) == "klipper.desktop") {
                            klipper_applet = true;
                            continue;
                        }
                    }
                    remaining_applets += applet;
                }
            }
            var applications = (yield run_process ({ DCOP }, cancellable, true, false)).split ("\n");
            bool klipper_running = "klipper" in applications;
            var preferences = (yield run_process ({ COPYQ, "eval", "config('autostart') + ' ' + config('disable_tray')" },
                cancellable, false, false)).strip ();
            const string matching = "CopyQ is running in the tray and will start at sign-in.";
            if (!write) {
                if (legacy_exists || !native_enabled || klipper_applet || klipper_autostart != "false" ||
                    klipper_running || preferences != "true false")
                    return new Assessment (OptionState.DIFFERENT, "CopyQ is not yet set up as the session’s clipboard manager.");
                return new Assessment (OptionState.MATCHING, matching);
            }

            if (!native_enabled || preferences != "true false") {
                if (!native_enabled && preferences.has_prefix ("true "))
                    yield run_process ({ COPYQ, "config", "autostart", "false" }, cancellable, true, false);
                yield configure_copyq ({ "autostart", "true", "disable_tray", "false" }, cancellable);
            }
            native_launcher = new DesktopAppInfo.from_filename (native_path);
            if (native_launcher == null || native_launcher.get_is_hidden ())
                throw new IOError.FAILED ("CopyQ did not enable its sign-in launcher.");
            if (legacy_exists) {
                TrinityDesktop.back_up_configuration ("clipboard-manager", legacy.get_basename (),
                    legacy.load_bytes (cancellable).get_data (), cancellable);
                legacy.delete (cancellable);
            }
            if (klipper_autostart != "false") {
                var config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "klipperrc"));
                if (config.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("clipboard-manager", "klipperrc",
                        config.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", "klipperrc", "--group", "General",
                    "--key", "AutoStart", "--type", "bool", "false" }, cancellable, true, false);
            }
            if (klipper_applet) {
                TrinityDesktop.back_up_configuration ("clipboard-manager", "kickerrc",
                    panel_config.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", panel_config.get_path (), "--group", "General",
                    "--key", "Applets2", string.joinv (",", remaining_applets) }, cancellable, true, false);
                if ("kicker" in applications)
                    yield run_process (TrinityDesktop.PANEL_RESTART, cancellable, true, false);
            } else if (klipper_running) {
                yield run_process ({ DCOP, "--no-user-time", "klipper", "klipper", "quitProcess" }, cancellable, false, false);
            }
            output (matching);
            return new Assessment (OptionState.MATCHING, matching);
        }
    }

    public class TrinitySmileOperation : Operation {
        private const string APPLICATION = "it.mijorus.smile";
        private const string[] PREFERENCES = { "load-hidden-on-startup", "iconify-on-esc", "auto-paste" };
        private ConfigurationOperation startup;

        public TrinitySmileOperation (string id, Json.Object specification) {
            startup = new ConfigurationOperation (id, specification);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            return yield configure_smile (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_smile (true, cancellable);
        }

        private async Assessment configure_smile (bool write, Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" || (Environment.get_variable ("DISPLAY") ?? "") == "")
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from a Trinity X11 session to configure Smile.");
            if (!FileUtils.test ("/usr/bin/flatpak", FileTest.IS_EXECUTABLE) ||
                (yield run_process ({ "/usr/bin/flatpak", "info", "--show-ref", APPLICATION }, cancellable, false, false)).strip () == "")
                return new Assessment (OptionState.UNAVAILABLE, "Install Smile before configuring its preferences.", "", true);

            var login = yield startup.inspect (cancellable);
            if (login.state == OptionState.UNAVAILABLE)
                return login;
            uint matching = login.state == OptionState.MATCHING ? 1 : 0;
            foreach (var key in PREFERENCES) {
                var current = (yield run_process ({ "/usr/bin/flatpak", "run", "--command=gsettings", APPLICATION,
                    "get", APPLICATION, key }, cancellable, false, false)).strip ();
                if (current == "true")
                    matching++;
                else if (write)
                    yield run_process ({ "/usr/bin/flatpak", "run", "--command=gsettings", APPLICATION,
                        "set", APPLICATION, key, "true" }, cancellable);
            }
            if (write && login.state != OptionState.MATCHING)
                yield startup.apply (cancellable);

            return new Assessment (matching == PREFERENCES.length + 1 ? OptionState.MATCHING :
                matching == 0 ? OptionState.DIFFERENT : OptionState.PARTIAL,
                "%u of %d Smile preferences and login entries match.".printf (matching, PREFERENCES.length + 1));
        }
    }

    private class TrinityShortcut : Object {
        public string name;
        public string key;
        public string command;

        public TrinityShortcut (string name, string key, string command) {
            this.name = name;
            this.key = key;
            this.command = command;
        }
    }

    public class TrinityShortcutOperation : Operation {
        private const string PRINT = "Print";
        private string action;
        private TrinityShortcut[] shortcuts;
        private string? required_program;
        private string? helper_path;
        private string? native_binding;
        private File? pending_activation;

        public TrinityShortcutOperation (Json.Object specification) throws Error {
            action = specification.get_string_member ("action");
            if (action == "system")
                helper_path = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "winq4-nautilus");
            else if (action == "show-desktop")
                helper_path = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "winq4-trinity-control");
            else if (action == "browser" || action == "terminal" || action == "monitor" || action == "smile")
                helper_path = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "trinity-shortcut-helper");

            switch (action) {
                case "copyq":
                    required_program = TrinityClipboardOperation.COPYQ;
                    shortcuts = { new TrinityShortcut ("Clipboard history", "Win+V",
                        TrinityClipboardOperation.COPYQ + " --start-server show") };
                    break;
                case "smile":
                    required_program = "/usr/bin/flatpak";
                    shortcuts = { new TrinityShortcut ("Emoji picker", "Win+Period",
                        "/usr/bin/python3 " + Shell.quote (helper_path) + " smile") };
                    break;
                case "browser":
                    required_program = "/opt/trinity/bin/kreadconfig";
                    shortcuts = { new TrinityShortcut ("Default browser", "Win+B",
                        "/usr/bin/python3 " + Shell.quote (helper_path) + " browser") };
                    break;
                case "system":
                    required_program = "/usr/bin/nautilus";
                    shortcuts = { new TrinityShortcut ("System folders", "Win+E",
                        "/usr/bin/python3 " + Shell.quote (helper_path) + " computer:///") };
                    break;
                case "terminal":
                    required_program = "/opt/trinity/bin/kreadconfig";
                    shortcuts = { new TrinityShortcut ("Default terminal", "Win+T",
                        "/usr/bin/python3 " + Shell.quote (helper_path) + " terminal") };
                    break;
                case "lock":
                    required_program = "/opt/trinity/bin/dcop";
                    shortcuts = { new TrinityShortcut ("Lock screen", "Win+L",
                        required_program + " kdesktop KScreensaverIface lock") };
                    break;
                case "show-desktop":
                    required_program = TrinityDesktop.CONTROL_HELPER;
                    native_binding = "Toggle Showing Desktop";
                    shortcuts = { new TrinityShortcut ("Show desktop on the current monitor", "Win+D",
                        "/usr/bin/env " + Shell.quote (helper_path) + " --show-monitor-desktop") };
                    break;
                case "monitor":
                    required_program = "/usr/bin/ddcutil";
                    shortcuts = {
                        new TrinityShortcut ("Black out external monitors", "Win+Minus",
                            "/usr/bin/python3 " + Shell.quote (helper_path) + " brightness 0"),
                        new TrinityShortcut ("Restore external monitors", "Win+Equal",
                            "/usr/bin/python3 " + Shell.quote (helper_path) + " brightness 100")
                    };
                    break;
                case "shotcake":
                    required_program = "/usr/bin/shotcake";
                    native_binding = "Desktop Screenshot";
                    shortcuts = { new TrinityShortcut ("Shotcake", PRINT, required_program + " show") };
                    break;
                case "process-manager":
                    required_program = "/opt/trinity/bin/ksysguard";
                    shortcuts = { new TrinityShortcut ("Process manager", "Ctrl+Shift+Escape", "/opt/trinity/bin/ksysguard") };
                    break;
                default:
                    throw new IOError.INVALID_DATA ("Unknown Trinity shortcut action: %s", action);
            }
            if (native_binding != null)
                pending_activation = File.new_for_path (Path.build_filename (Environment.get_user_state_dir (),
                    "winq4", "shortcuts", action == "shotcake" ? "print-screen.pending" : "show-desktop.pending"));
        }

        private uint configure_shortcuts (KeyFile bindings, HashTable<string, string> global_keys) throws Error {
            var triggers = new Regex (TrinityDesktop.INPUT_ACTION_TRIGGER);
            int count = bindings.has_group ("Data") && bindings.has_key ("Data", "DataCount") ?
                bindings.get_integer ("Data", "DataCount") : 0;
            uint matching = 0;
            foreach (var shortcut in shortcuts) {
                if (global_keys.contains (shortcut.key))
                    throw new IOError.BUSY ("%s is already assigned to %s in Trinity's global shortcuts.", shortcut.key,
                        global_keys.lookup (shortcut.key));

                string? managed = null;
                bool equivalent = false;
                string marker = "WinQ4: " + shortcut.name;
                foreach (var group in bindings.get_groups ()) {
                    MatchInfo match;
                    if (!triggers.match (group, 0, out match) || !bindings.has_key (group, "Key"))
                        continue;
                    var entry = match.fetch (1);
                    if (bindings.has_key (entry, "Comment")) {
                        var comment = bindings.get_string (entry, "Comment");
                        if (comment == marker || (action == "shotcake" && comment == "WinQ4: Interactive screenshot")) {
                            managed = entry;
                            continue;
                        }
                    }
                    var keys = bindings.get_value (group, "Key").split (";");
                    if (!(shortcut.key in keys))
                        continue;
                    if (!TrinityDesktop.input_action_enabled (bindings, entry))
                        continue;

                    var commands = entry + "Actions0";
                    var name = bindings.has_key (entry, "Name") ? bindings.get_string (entry, "Name") : entry;
                    var command = bindings.has_key (commands, "CommandURL") ? bindings.get_string (commands, "CommandURL") : "";
                    if (command == shortcut.command || (action == "shotcake" && command == "shotcake show")) {
                        equivalent = true;
                        continue;
                    }
                    if (action == "shotcake" && name == "PrintScreen" &&
                        (command == "ksnapshot" || command == "/opt/trinity/bin/ksnapshot") &&
                        bindings.get_integer (entry + "Actions", "ActionsCount") == 1) {
                        if (keys.length == 1 && bindings.get_integer (entry + "Triggers", "TriggersCount") == 1) {
                            bindings.set_boolean (entry, "Enabled", false);
                        } else {
                            string[] retained = {};
                            foreach (var key in keys) {
                                if (key != PRINT)
                                    retained += key;
                            }
                            bindings.set_value (group, "Key", string.joinv (";", retained));
                        }
                        continue;
                    }

                    throw new IOError.BUSY ("%s is already assigned to %s in Trinity's Input Actions.", shortcut.key, name);
                }

                if (equivalent && managed == null) {
                    matching++;
                    continue;
                }
                if (managed == null)
                    managed = "Data_%d".printf (++count);

                var before = bindings.to_data ();
                bindings.set_string (managed, "Comment", marker);
                bindings.set_boolean (managed, "Enabled", true);
                bindings.set_string (managed, "Name", shortcut.name);
                bindings.set_string (managed, "Type", "COMMAND_URL_SHORTCUT_ACTION_DATA");
                bindings.set_integer (managed + "Actions", "ActionsCount", 1);
                bindings.set_string (managed + "Actions0", "CommandURL", shortcut.command);
                bindings.set_string (managed + "Actions0", "Type", "COMMAND_URL");
                bindings.set_integer (managed + "Conditions", "ConditionsCount", 0);
                bindings.set_integer (managed + "Triggers", "TriggersCount", 1);
                bindings.set_string (managed + "Triggers0", "Key", shortcut.key);
                bindings.set_string (managed + "Triggers0", "Type", "SHORTCUT");
                if (before == bindings.to_data ())
                    matching++;
            }

            bindings.set_integer ("Data", "DataCount", count);
            bindings.set_integer ("Main", "Version", 2);
            bindings.set_boolean ("Main", "Autostart", true);
            bindings.set_boolean ("Main", "Disabled", false);
            return matching;
        }

        private async string? release_native_binding (HashTable<string, string> global_keys, Cancellable? cancellable) throws Error {
            var key = shortcuts[0].key;
            var default_key = "default(%s)".printf (key);
            foreach (var spelling in new string[] { key, default_key }) {
                var owner = global_keys.lookup (spelling);
                if (owner != null && owner != native_binding)
                    throw new IOError.BUSY ("%s is already assigned to %s in Trinity's global shortcuts.", key, owner);
            }
            var current = (yield run_process ({"/opt/trinity/bin/kreadconfig", "--file", "kdeglobals",
                "--group", "Global Shortcuts", "--key", native_binding}, cancellable, true, false)).strip ();
            var keys = current.split (";");
            if (!(key in keys) && !(default_key in keys))
                return null;
            global_keys.remove (key);
            global_keys.remove (default_key);
            string[] retained = {};
            foreach (var binding in keys) {
                if (binding != key && binding != default_key && binding != "")
                    retained += binding;
            }
            return retained.length == 0 ? "none" : string.joinv (";", retained);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true")
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from a Trinity desktop session to configure shortcuts.");
            if (!FileUtils.test (required_program, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Required program is not installed: " + required_program, "", true);
            if (action == "smile" && (yield run_process ({ "/usr/bin/flatpak", "info", "it.mijorus.smile" }, cancellable, false)).strip () == "")
                return new Assessment (OptionState.UNAVAILABLE, "Install Smile before setting its shortcut.", "", true);

            var path = Path.build_filename (TrinityDesktop.config_directory (), "khotkeysrc");
            string contents = "";
            if (FileUtils.test (path, FileTest.EXISTS))
                FileUtils.get_contents (path, out contents);
            var bindings = TrinityDesktop.parse_configuration (contents, null);
            var before = bindings.to_data ();
            var global_keys = TrinityDesktop.global_shortcuts ();
            string? native_replacement = null;
            if (native_binding != null)
                native_replacement = yield release_native_binding (global_keys, cancellable);
            uint matching = configure_shortcuts (bindings, global_keys);
            bool helper_matches = true;
            if (helper_path != null) {
                var payload = action == "show-desktop" ? File.new_for_path (required_program).load_bytes (cancellable) :
                    resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/" +
                    Path.get_basename (helper_path), ResourceLookupFlags.NONE);
                helper_matches = FileUtils.test (helper_path, FileTest.IS_EXECUTABLE) &&
                    File.new_for_path (helper_path).load_bytes (cancellable).compare (payload) == 0;
            }
            if (action == "copyq" && (yield run_process ({ required_program, "config", "close_on_unfocus" },
                cancellable, false, false)).strip () != "false")
                return new Assessment (OptionState.DIFFERENT, "Configure CopyQ to stay open while another window has focus.");
            if (native_replacement != null)
                return new Assessment (OptionState.DIFFERENT, "%s currently uses Trinity’s %s action.".printf (
                    shortcuts[0].key, native_binding));
            if (matching == shortcuts.length && before == bindings.to_data () && helper_matches) {
                if (pending_activation != null && pending_activation.query_exists (cancellable))
                    return new Assessment (OptionState.PARTIAL, "The shortcut is saved and needs to be activated.");
                return new Assessment (OptionState.MATCHING, "Trinity shortcuts match.");
            }
            return new Assessment (matching == 0 ? OptionState.DIFFERENT : OptionState.PARTIAL,
                "%u of %d shortcut commands match.".printf (matching, shortcuts.length));
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var destination = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "khotkeysrc"));
            uint8[] original = {};
            string? etag = null;
            if (destination.query_exists (cancellable))
                destination.load_contents (cancellable, out original, out etag);
            HashTable<string, string> deletions;
            var bindings = TrinityDesktop.parse_configuration (original.length == 0 ? "" : (string) original, out deletions);
            var before = bindings.to_data ();
            var global_keys = TrinityDesktop.global_shortcuts ();
            string? native_replacement = null;
            if (native_binding != null)
                native_replacement = yield release_native_binding (global_keys, cancellable);
            configure_shortcuts (bindings, global_keys);

            if (pending_activation != null && !pending_activation.query_exists (cancellable)) {
                var directory = pending_activation.get_parent ();
                if (!directory.query_exists (cancellable))
                    directory.make_directory_with_parents (cancellable);
                pending_activation.replace_contents ("".data, null, false, FileCreateFlags.PRIVATE, null, cancellable);
            }

            if (action == "copyq")
                yield TrinityClipboardOperation.configure_copyq ({ "close_on_unfocus", "false" }, cancellable);
            if (helper_path != null) {
                var helper = File.new_for_path (helper_path);
                if (!helper.get_parent ().query_exists (cancellable))
                    helper.get_parent ().make_directory_with_parents (cancellable);
                var payload = action == "show-desktop" ? File.new_for_path (required_program).load_bytes (cancellable) :
                    resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/" +
                    Path.get_basename (helper_path), ResourceLookupFlags.NONE);
                if (!FileUtils.test (helper_path, FileTest.IS_EXECUTABLE) ||
                    helper.load_bytes (cancellable).compare (payload) != 0) {
                    helper.replace_contents (payload.get_data (), null, false, FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION,
                        null, cancellable);
                    helper.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700, FileQueryInfoFlags.NONE, cancellable);
                }
            }

            if (before != bindings.to_data ()) {
                if (!destination.get_parent ().query_exists (cancellable))
                    destination.get_parent ().make_directory_with_parents (cancellable);
                if (etag != null)
                    TrinityDesktop.back_up_configuration ("shortcut-" + action, "khotkeysrc", original, cancellable);
                var desired = TrinityDesktop.serialize_configuration (bindings, deletions);
                destination.replace_contents (desired.data, etag, false, FileCreateFlags.PRIVATE, null, cancellable);
            }

            if (native_replacement != null) {
                var globals = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "kdeglobals"));
                if (globals.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("shortcut-" + action, "kdeglobals",
                        globals.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({"/opt/trinity/bin/kwriteconfig", "--file", "kdeglobals", "--group",
                    "Global Shortcuts", "--key", native_binding, native_replacement}, cancellable);
            }
            if (pending_activation != null)
                yield run_process ({TrinityDesktop.CONTROL_HELPER, "--reload-shortcuts"}, cancellable);

            var dcop = "/opt/trinity/bin/dcop";
            var service = "kded";
            var object = "khotkeysd";
            var modules = yield run_process ({ dcop, "kded", "kded", "loadedModules" }, cancellable);
            if (!("khotkeysd" in modules.split ("\n"))) {
                var applications = yield run_process ({ dcop }, cancellable);
                if ("khotkeys" in applications.split ("\n")) {
                    service = "khotkeys";
                    object = "khotkeys";
                } else {
                    yield run_process ({ dcop, "kded", "kded", "loadModule", "khotkeysd" }, cancellable);
                }
            }
            yield run_process ({ dcop, service, object, "reread_configuration" }, cancellable);
            if (pending_activation != null)
                pending_activation.delete (null);
        }
    }
}
