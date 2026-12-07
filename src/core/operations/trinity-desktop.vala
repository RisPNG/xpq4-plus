namespace WinQ4 {
    internal class TrinityDesktop {
        internal static string config_directory () {
            return Path.build_filename (Environment.get_variable ("TDEHOME") ??
                Path.build_filename (Environment.get_home_dir (), ".trinity"), "share", "config");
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
        private string action;
        private TrinityShortcut[] shortcuts;
        private string? required_program;
        private string? helper_path;

        public TrinityShortcutOperation (Json.Object specification) throws Error {
            action = specification.get_string_member ("action");
            if (action == "terminal" || action == "monitor")
                helper_path = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "trinity-shortcut-helper");

            switch (action) {
                case "copyq":
                    required_program = "/usr/bin/copyq";
                    shortcuts = { new TrinityShortcut ("Clipboard history", "Win+V", "/usr/bin/copyq toggle") };
                    break;
                case "smile":
                    required_program = "/usr/bin/flatpak";
                    shortcuts = { new TrinityShortcut ("Emoji picker", "Win+Period", "/usr/bin/flatpak run it.mijorus.smile") };
                    break;
                case "browser":
                    required_program = "/opt/trinity/bin/kfmclient";
                    shortcuts = { new TrinityShortcut ("Default browser", "Win+B", "/opt/trinity/bin/kfmclient openBrowser") };
                    break;
                case "system":
                    required_program = "/opt/trinity/bin/kfmclient";
                    shortcuts = { new TrinityShortcut ("System folders", "Win+E", "/opt/trinity/bin/kfmclient openURL system:/") };
                    break;
                case "terminal":
                    required_program = "/opt/trinity/bin/kreadconfig";
                    shortcuts = { new TrinityShortcut ("Default terminal", "Win+T", Shell.quote (helper_path) + " terminal") };
                    break;
                case "monitor":
                    required_program = "/usr/bin/ddcutil";
                    shortcuts = {
                        new TrinityShortcut ("Black out external monitors", "Win+Minus", Shell.quote (helper_path) + " brightness 0"),
                        new TrinityShortcut ("Restore external monitors", "Win+Plus", Shell.quote (helper_path) + " brightness 100")
                    };
                    break;
                default:
                    throw new IOError.INVALID_DATA ("Unknown Trinity shortcut action: %s", action);
            }
        }

        private uint configure_shortcuts (KeyFile bindings, HashTable<string, string> global_keys) throws Error {
            var triggers = new Regex ("^(Data(?:_[0-9]+)+)Triggers[0-9]+$");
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
                    if (bindings.has_key (entry, "Comment") && bindings.get_string (entry, "Comment") == marker) {
                        managed = entry;
                        continue;
                    }
                    if (!(shortcut.key in bindings.get_value (group, "Key").split (";")))
                        continue;
                    bool enabled = true;
                    for (var parent = entry; parent.last_index_of_char ('_') >= 0;
                         parent = parent.substring (0, parent.last_index_of_char ('_'))) {
                        if (bindings.has_key (parent, "Enabled") && !bindings.get_boolean (parent, "Enabled"))
                            enabled = false;
                    }
                    if (!enabled)
                        continue;

                    var commands = entry + "Actions0";
                    if (bindings.has_key (commands, "CommandURL") &&
                        bindings.get_string (commands, "CommandURL") == shortcut.command) {
                        equivalent = true;
                        continue;
                    }

                    string name = bindings.has_key (entry, "Name") ? bindings.get_string (entry, "Name") : entry;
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

        private HashTable<string, string> global_shortcuts () throws Error {
            var shortcuts_by_key = new HashTable<string, string> (str_hash, str_equal);
            var path = Path.build_filename (TrinityDesktop.config_directory (), "kdeglobals");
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

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true")
                return new Assessment (OptionState.UNAVAILABLE, "Open WinQ4 from a Trinity desktop session to configure shortcuts.");
            if (!FileUtils.test (required_program, FileTest.IS_EXECUTABLE))
                return new Assessment (OptionState.UNAVAILABLE, "Required program is not installed: " + required_program, "", true);
            if (action == "smile" && (yield run_process ({ "/usr/bin/flatpak", "info", "it.mijorus.smile" }, cancellable, false)).strip () == "")
                return new Assessment (OptionState.UNAVAILABLE, "Install Smile before setting its shortcut.", "", true);

            var destination = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "khotkeysrc"));
            var bindings = new KeyFile ();
            if (destination.query_exists (cancellable))
                bindings.load_from_file (destination.get_path (), KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
            var before = bindings.to_data ();
            uint matching = configure_shortcuts (bindings, global_shortcuts ());
            bool helper_matches = true;
            if (helper_path != null) {
                var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/trinity-shortcut-helper", ResourceLookupFlags.NONE);
                helper_matches = FileUtils.test (helper_path, FileTest.IS_EXECUTABLE) &&
                    File.new_for_path (helper_path).load_bytes (cancellable).compare (payload) == 0;
            }
            if (matching == shortcuts.length && before == bindings.to_data () && helper_matches)
                return new Assessment (OptionState.MATCHING, "Trinity shortcuts match.");
            return new Assessment (matching == 0 ? OptionState.DIFFERENT : OptionState.PARTIAL,
                "%u of %d shortcut commands match.".printf (matching, shortcuts.length));
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var destination = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "khotkeysrc"));
            var bindings = new KeyFile ();
            uint8[] original = {};
            string? etag = null;
            if (destination.query_exists (cancellable)) {
                destination.load_contents (cancellable, out original, out etag);
                bindings.load_from_data ((string) original, original.length, KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
            }
            var before = bindings.to_data ();
            configure_shortcuts (bindings, global_shortcuts ());
            var desired = bindings.to_data ();

            if (helper_path != null) {
                var helper = File.new_for_path (helper_path);
                if (!helper.get_parent ().query_exists (cancellable))
                    helper.get_parent ().make_directory_with_parents (cancellable);
                var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/trinity-shortcut-helper", ResourceLookupFlags.NONE);
                if (!FileUtils.test (helper_path, FileTest.IS_EXECUTABLE) ||
                    helper.load_bytes (cancellable).compare (payload) != 0) {
                    helper.replace_contents (payload.get_data (), null, false, FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION,
                        null, cancellable);
                    helper.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700, FileQueryInfoFlags.NONE, cancellable);
                }
            }

            if (before != desired) {
                if (!destination.get_parent ().query_exists (cancellable))
                    destination.get_parent ().make_directory_with_parents (cancellable);
                if (etag != null) {
                    var timestamp = new DateTime.now_utc ().format ("%Y%m%dT%H%M%S%fZ");
                    var backup = File.new_for_path (Path.build_filename (Environment.get_user_state_dir (), "winq4", "backups",
                        "shortcut-" + action, timestamp, "khotkeysrc"));
                    backup.get_parent ().make_directory_with_parents (cancellable);
                    backup.replace_contents (original, null, false, FileCreateFlags.PRIVATE, null, cancellable);
                }
                destination.replace_contents (desired.data, etag, false, FileCreateFlags.PRIVATE, null, cancellable);
            }

            var dcop = "/opt/trinity/bin/dcop";
            var modules = yield run_process ({ dcop, "kded", "kded", "loadedModules" }, cancellable);
            if (!("khotkeysd" in modules.split ("\n"))) {
                var applications = yield run_process ({ dcop }, cancellable);
                if ("khotkeys" in applications.split ("\n")) {
                    yield run_process ({ dcop, "khotkeys", "khotkeys", "reread_configuration" }, cancellable);
                    return;
                }
                yield run_process ({ dcop, "kded", "kded", "loadModule", "khotkeysd" }, cancellable);
            }
            yield run_process ({ dcop, "kded", "khotkeysd", "reread_configuration" }, cancellable);
        }
    }
}
