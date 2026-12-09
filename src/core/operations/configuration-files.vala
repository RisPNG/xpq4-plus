namespace WinQ4 {
    private class FirefoxProfileLock : Object {
        private int descriptor = -1;

        public FirefoxProfileLock (string directory, bool acquire) throws Error {
            var path = Path.build_filename (directory, ".parentlock");
            descriptor = Posix.open (path, acquire ? Posix.O_RDWR | Posix.O_CREAT | Posix.O_CLOEXEC : Posix.O_RDONLY | Posix.O_CLOEXEC, 0600);
            if (descriptor < 0 && (acquire || Posix.errno != Posix.ENOENT))
                throw new IOError.NOT_SUPPORTED ("Firefox's native profile lock cannot be inspected: %s", Posix.strerror (Posix.errno));
            bool kernel_checked = descriptor >= 0;
            if (kernel_checked) {
                var native_lock = Posix.Flock () { l_type = Posix.F_WRLCK, l_whence = Posix.SEEK_SET, l_start = 0, l_len = 0 };
                if (Posix.fcntl (descriptor, Posix.F_GETLK, &native_lock) < 0)
                    throw new IOError.NOT_SUPPORTED ("This filesystem does not support Firefox's native profile lock.");
                if (native_lock.l_type != Posix.F_UNLCK)
                    throw new IOError.BUSY ("Close Firefox before changing its profile preferences.");
                if (acquire) {
                    native_lock.l_type = Posix.F_WRLCK;
                    if (Posix.fcntl (descriptor, Posix.F_SETLK, &native_lock) < 0) {
                        if (Posix.errno == Posix.EAGAIN || Posix.errno == Posix.EACCES)
                            throw new IOError.BUSY ("Close Firefox before changing its profile preferences.");
                        throw new IOError.NOT_SUPPORTED ("This filesystem does not support Firefox's native profile lock.");
                    }
                }
            }
            var legacy = Path.build_filename (directory, "lock");
            if (FileUtils.test (legacy, FileTest.IS_SYMLINK)) {
                var signature = new Regex ("^([^:]+):(\\+?)([0-9]+)$");
                MatchInfo match;
                if (!signature.match (FileUtils.read_link (legacy), 0, out match))
                    throw new IOError.NOT_SUPPORTED ("Firefox's legacy profile lock cannot be verified.");
                if (match.fetch (2) == "+" && kernel_checked)
                    return;
                var address = new InetAddress.from_string (match.fetch (1));
                int process = 0;
                if (address == null || !address.is_loopback || !int.try_parse (match.fetch (3), out process) || process <= 0)
                    throw new IOError.NOT_SUPPORTED ("Firefox's legacy profile lock is remote or cannot be verified.");
                if (Posix.kill (process, 0) == 0 || Posix.errno != Posix.ESRCH)
                    throw new IOError.BUSY ("Close Firefox before changing its profile preferences.");
            }
        }

        ~FirefoxProfileLock () {
            if (descriptor >= 0)
                Posix.close (descriptor);
        }
    }

    public class ConfigurationOperation : Operation {
        private string identity;
        private Json.Object specification;
        private bool preserve_json_arrays;

        public ConfigurationOperation (string identity, Json.Object specification) {
            this.identity = identity;
            this.specification = specification;
            preserve_json_arrays = specification.has_member ("preserve_arrays") && specification.get_boolean_member ("preserve_arrays");
        }

        private string profile_directory (bool create = false) throws Error {
            var directory = Path.build_filename (Environment.get_home_dir (), ".mozilla", "firefox");
            var profiles = new KeyFile ();
            var index = Path.build_filename (directory, "profiles.ini");
            if (!FileUtils.test (index, FileTest.EXISTS)) {
                if (!create)
                    throw new IOError.NOT_FOUND ("A clean Firefox profile will be created when applying this option.");
                DirUtils.create_with_parents (Path.build_filename (directory, "winq4.default"), 0700);
                profiles.set_string ("Profile0", "Name", Config.APP_NAME);
                profiles.set_integer ("Profile0", "IsRelative", 1);
                profiles.set_string ("Profile0", "Path", "winq4.default");
                profiles.set_integer ("Profile0", "Default", 1);
                File.new_for_path (index).replace_contents (profiles.to_data ().data, null, false, FileCreateFlags.NONE, null, null);
                return Path.build_filename (directory, "winq4.default");
            }
            profiles.load_from_file (index, KeyFileFlags.NONE);
            foreach (var group in profiles.get_groups ()) {
                if (group.has_prefix ("Install") && profiles.has_key (group, "Default")) {
                    var default_path = profiles.get_string (group, "Default");
                    return Path.is_absolute (default_path) ? default_path : Path.build_filename (directory, default_path);
                }
            }
            string? fallback = null;
            foreach (var group in profiles.get_groups ()) {
                if (!group.has_prefix ("Profile"))
                    continue;
                var path = profiles.get_string (group, "Path");
                if (profiles.get_integer (group, "IsRelative") == 1)
                    path = Path.build_filename (directory, path);
                fallback = path;
                if (profiles.has_key (group, "Default") && profiles.get_integer (group, "Default") == 1)
                    return path;
            }
            if (fallback == null)
                throw new IOError.NOT_SUPPORTED ("Start Firefox once to create a profile, then close it before applying preferences.");
            return fallback;
        }

        private bool configuration_matches (Json.Node existing, Json.Node desired) {
            if (desired.get_node_type () != existing.get_node_type ())
                return false;
            if (desired.get_node_type () == Json.NodeType.OBJECT) {
                var current = existing.get_object ();
                var target = desired.get_object ();
                foreach (var name in target.get_members ()) {
                    if (!current.has_member (name) || !configuration_matches (current.get_member (name), target.get_member (name)))
                        return false;
                }
                return true;
            }
            if (desired.get_node_type () == Json.NodeType.ARRAY) {
                var current = existing.get_array ();
                var target = desired.get_array ();
                if (preserve_json_arrays && target.get_length () > 0) {
                    bool named_entries = true;
                    bool text_entries = true;
                    foreach (var item in target.get_elements ()) {
                        named_entries = named_entries && item.get_node_type () == Json.NodeType.OBJECT && item.get_object ().has_member ("id");
                        text_entries = text_entries && item.get_node_type () == Json.NodeType.VALUE && item.get_value_type () == typeof (string);
                    }
                    if (named_entries) {
                        foreach (var item in target.get_elements ()) {
                            bool found = false;
                            foreach (var candidate in current.get_elements ()) {
                                if (candidate.get_node_type () == Json.NodeType.OBJECT && candidate.get_object ().has_member ("id") &&
                                    configuration_matches (candidate.get_object ().get_member ("id"), item.get_object ().get_member ("id")))
                                    found = found || configuration_matches (candidate, item);
                            }
                            if (!found)
                                return false;
                        }
                        return true;
                    }
                    if (text_entries) {
                        if (current.get_length () < target.get_length ())
                            return false;
                        for (uint index = 0; index < target.get_length (); index++) {
                            if (!configuration_matches (current.get_element (index), target.get_element (index)))
                                return false;
                        }
                        return true;
                    }
                }
                if (current.get_length () != target.get_length ())
                    return false;
                for (uint index = 0; index < target.get_length (); index++) {
                    if (!configuration_matches (current.get_element (index), target.get_element (index)))
                        return false;
                }
                return true;
            }
            return Json.to_string (existing, false) == Json.to_string (desired, false);
        }

        private void merge_configuration (Json.Object current, Json.Object desired) {
            foreach (var name in desired.get_members ()) {
                var value = desired.get_member (name);
                if (value.get_node_type () == Json.NodeType.OBJECT && current.has_member (name) &&
                    current.get_member (name).get_node_type () == Json.NodeType.OBJECT)
                    merge_configuration (current.get_object_member (name), value.get_object ());
                else if (preserve_json_arrays && value.get_node_type () == Json.NodeType.ARRAY && current.has_member (name) &&
                    current.get_member (name).get_node_type () == Json.NodeType.ARRAY) {
                    var expected = value.get_array ();
                    var previous = current.get_array_member (name);
                    bool named_entries = true;
                    bool text_entries = true;
                    foreach (var item in expected.get_elements ()) {
                        named_entries = named_entries && item.get_node_type () == Json.NodeType.OBJECT && item.get_object ().has_member ("id");
                        text_entries = text_entries && item.get_node_type () == Json.NodeType.VALUE && item.get_value_type () == typeof (string);
                    }
                    if (expected.get_length () == 0 || (!named_entries && !text_entries)) {
                        current.set_member (name, value.copy ());
                        continue;
                    }
                    var merged = new Json.Array ();
                    foreach (var item in expected.get_elements ()) {
                        var replacement = item.copy ();
                        if (named_entries) {
                            foreach (var old in previous.get_elements ()) {
                                if (old.get_node_type () == Json.NodeType.OBJECT && old.get_object ().has_member ("id") &&
                                    configuration_matches (old.get_object ().get_member ("id"), item.get_object ().get_member ("id"))) {
                                    replacement = old.copy ();
                                    merge_configuration (replacement.get_object (), item.get_object ());
                                    break;
                                }
                            }
                        }
                        merged.add_element (replacement);
                    }
                    foreach (var old in previous.get_elements ()) {
                        bool managed = false;
                        foreach (var item in expected.get_elements ()) {
                            if (named_entries && old.get_node_type () == Json.NodeType.OBJECT && old.get_object ().has_member ("id"))
                                managed = managed || configuration_matches (old.get_object ().get_member ("id"), item.get_object ().get_member ("id"));
                            else if (text_entries)
                                managed = managed || configuration_matches (old, item);
                        }
                        if (!managed)
                            merged.add_element (old.copy ());
                    }
                    current.set_array_member (name, merged);
                }
                else
                    current.set_member (name, value.copy ());
            }
        }

        private bool reconcile_retired_json_entries (Json.Object current, Json.Object retired, bool remove) {
            foreach (var name in retired.get_members ()) {
                var node = current.get_member (name);
                if (node == null || node.get_node_type () != Json.NodeType.ARRAY)
                    continue;
                var array = node.get_array ();
                var ids = retired.get_array_member (name);
                for (uint index = array.get_length (); index > 0; index--) {
                    var item = array.get_element (index - 1);
                    if (item.get_node_type () != Json.NodeType.OBJECT)
                        continue;
                    var object = item.get_object ();
                    var id = object.get_string_member_with_default ("id", "");
                    bool retired_entry = false;
                    foreach (var identity in ids.get_elements ())
                        retired_entry = retired_entry || id == identity.get_string ();
                    if (retired_entry) {
                        if (!remove)
                            return true;
                        array.remove_element (index - 1);
                    } else if (reconcile_retired_json_entries (object, retired, remove)) {
                        return true;
                    }
                }
            }
            return false;
        }

        private async string configure_vivaldi_profile (string action, string profile, string? stage, Cancellable? cancellable) throws Error {
            var resource = resources_lookup_data ("/com/rispeng/WinQ4/payloads/vivaldi/profile.py", ResourceLookupFlags.NONE);
            var script = ((string) resource.get_data ()).substring (0, (int) resource.get_size ());
            string[] command = { "python3", "-c", script, action, profile };
            if (stage != null)
                command += stage;
            return (yield run_process (command, cancellable, true, false)).strip ();
        }

        private async bool browser_theme_is_installed (Json.Object entry, string path, Cancellable? cancellable) throws Error {
            try {
                var manifest = yield run_process ({ "python3", "-c",
                    "import sys,zipfile; sys.stdout.buffer.write(zipfile.ZipFile(sys.argv[1]).read('manifest.json'))", path }, cancellable);
                var parser = new Json.Parser ();
                parser.load_from_data (manifest);
                if (parser.get_root ().get_node_type () != Json.NodeType.OBJECT)
                    return false;
                var addon = parser.get_root ().get_object ();
                var metadata_key = addon.has_member ("browser_specific_settings") ? "browser_specific_settings" : "applications";
                if (!addon.has_member ("theme") || !addon.has_member (metadata_key) ||
                    addon.get_member (metadata_key).get_node_type () != Json.NodeType.OBJECT)
                    return false;
                var metadata = addon.get_object_member (metadata_key);
                if (!metadata.has_member ("gecko") || metadata.get_member ("gecko").get_node_type () != Json.NodeType.OBJECT)
                    return false;
                var gecko = metadata.get_object_member ("gecko");
                return gecko.has_member ("id") && gecko.get_member ("id").get_value_type () == typeof (string) &&
                    gecko.get_string_member ("id") == entry.get_string_member ("extension_id");
            } catch (IOError.CANCELLED error) {
                throw error;
            } catch (Error error) {
                return false;
            }
        }

        private async Bytes download_browser_theme (Json.Object entry, Cancellable? cancellable) throws Error {
            FileIOStream temporary_stream;
            var temporary = File.new_tmp ("winq4-addon-XXXXXX", out temporary_stream);
            temporary_stream.close ();
            try {
                yield run_process ({ "curl", "--fail", "--location", "--proto", "=https", "--tlsv1.2", "--output", temporary.get_path (), entry.get_string_member ("url") }, cancellable);
                var bytes = temporary.load_bytes (cancellable);
                if (Checksum.compute_for_bytes (ChecksumType.SHA256, bytes) != entry.get_string_member ("sha256"))
                    throw new IOError.INVALID_DATA ("The downloaded browser theme failed its SHA-256 verification.");
                return bytes;
            } finally {
                try {
                    temporary.delete ();
                } catch (Error cleanup_error) {
                    output ("Could not remove temporary download: " + cleanup_error.message);
                }
            }
        }

        private async bool configure_trinity_preferences (Json.Object entry, string path, bool write, Cancellable? cancellable) throws Error {
            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
            var target = new KeyFile ();
            target.load_from_data ((string) payload.get_data (), payload.get_size (), KeyFileFlags.NONE);
            var destination = File.new_for_path (path);
            var filename = destination.get_basename ();
            if (entry.has_member ("bourbon_browser")) {
                var browser = entry.get_string_member ("bourbon_browser");
                var installer = "q4os-swcentre.desktop";
                var visible = (yield run_process ({ "/opt/trinity/bin/kreadconfig", "--file", filename,
                    "--group", "General", "--key", "BourbonShowSysViewApps", "--default", "true" }, cancellable)).strip ().down ();
                var custom = (yield run_process ({ "/opt/trinity/bin/kreadconfig", "--file", filename,
                    "--group", "General", "--key", "BourbonSysViewCustomItems" }, cancellable)).strip ();
                string[] stock_items = {};
                if (!(visible in new string[] { "0", "false", "off", "no" }))
                    stock_items = target.get_string ("General", "BourbonSysViewCustomItems").split (",");
                string[] items = {};
                foreach (var item in custom.split (",")) {
                    var desktop_file = item.strip ();
                    if (desktop_file != "" && desktop_file != browser && !(desktop_file in stock_items) && !(desktop_file in items))
                        items += desktop_file;
                }
                foreach (var item in stock_items)
                    items += item;
                string[] arranged = {};
                if (!(installer in items))
                    arranged += browser;
                foreach (var item in items) {
                    arranged += item;
                    if (item == installer)
                        arranged += browser;
                }
                target.set_string ("General", "BourbonSysViewCustomItems", string.joinv (",", arranged));
            }
            string? staged_home = null;
            File? staged = null;
            string? etag = null;
            bool matching = true;
            try {
                if (write) {
                    staged_home = DirUtils.make_tmp ("winq4-trinity-config-XXXXXX");
                    var configuration = File.new_for_path (Path.build_filename (staged_home, "share", "config"));
                    configuration.make_directory_with_parents (cancellable);
                    staged = configuration.get_child (filename);
                    var stream = staged.create (FileCreateFlags.PRIVATE, cancellable);
                    if (destination.query_exists (cancellable)) {
                        uint8[] original;
                        destination.load_contents (cancellable, out original, out etag);
                        if (original.length > 0)
                            stream.write_all (original, null, cancellable);
                    }
                    stream.close (cancellable);
                }
                foreach (var group in target.get_groups ()) {
                    foreach (var key in target.get_keys (group)) {
                        var desired = target.get_string (group, key);
                        if (staged_home != null) {
                            yield run_process ({ "/usr/bin/env", "TDEHOME=" + staged_home,
                                "/opt/trinity/bin/kwriteconfig", "--file", filename,
                                "--group", group, "--key", key, desired }, cancellable);
                        } else {
                            var existing = yield run_process ({ "/opt/trinity/bin/kreadconfig", "--file", filename,
                                "--group", group, "--key", key }, cancellable);
                            matching = matching && existing.chomp () == desired;
                        }
                    }
                }
                if (staged != null) {
                    var contents = staged.load_bytes (cancellable);
                    destination.replace_contents (contents.get_size () == 0 ? "".data : contents.get_data (), etag, false,
                        FileCreateFlags.PRIVATE, null, cancellable);
                }
            } finally {
                if (staged_home != null) {
                    try {
                        yield run_process ({ "rm", "-rf", "--", staged_home }, null);
                    } catch (Error error) {
                        warning ("Could not remove temporary Trinity configuration: %s", error.message);
                    }
                }
            }
            return matching;
        }

        private string[] flatpak_export_directories () {
            return {
                Path.build_filename (Environment.get_user_data_dir (), "flatpak", "exports", "share"),
                "/var/lib/flatpak/exports/share"
            };
        }

        private DesktopAppInfo? find_desktop_application (string application) {
            var info = new DesktopAppInfo.from_filename (Path.build_filename (Environment.get_user_data_dir (), "applications", application));
            if (info != null)
                return info;
            info = new DesktopAppInfo (application);
            if (info != null)
                return info;
            foreach (var directory in flatpak_export_directories ()) {
                info = new DesktopAppInfo.from_filename (Path.build_filename (directory, "applications", application));
                if (info != null)
                    return info;
            }
            return null;
        }

        private string select_mime_application (KeyFile defaults, string type, HashTable<string, DesktopAppInfo> applications) throws Error {
            foreach (var application in defaults.get_string_list ("Default Applications", type)) {
                if (applications.contains (application))
                    return application;
                var info = find_desktop_application (application);
                if (info != null) {
                    applications.insert (application, info);
                    return application;
                }
            }
            throw new IOError.NOT_FOUND ("No selected application is available for %s.", type);
        }

        private bool configure_trinity_mime_launchers (Json.Object entry, string? timestamp, Cancellable? cancellable) throws Error {
            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
            var defaults = new KeyFile ();
            defaults.load_from_data ((string) payload.get_data (), payload.get_size (), KeyFileFlags.NONE);
            var selected_applications = new HashTable<string, DesktopAppInfo> (str_hash, str_equal);
            var updates = new HashTable<string, KeyFile> (str_hash, str_equal);
            foreach (var type in defaults.get_keys ("Default Applications")) {
                if (cancellable != null)
                    cancellable.set_error_if_cancelled ();
                if (type.has_suffix ("/*"))
                    continue;
                var application = select_mime_application (defaults, type, selected_applications);
                var launcher = updates.lookup (application);
                if (launcher == null) {
                    launcher = new KeyFile ();
                    launcher.load_from_file (selected_applications.lookup (application).get_filename (),
                        KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
                }
                string[] types = {};
                if (launcher.has_key ("Desktop Entry", "MimeType"))
                    types = launcher.get_string_list ("Desktop Entry", "MimeType");
                if (type in types)
                    continue;
                if (timestamp == null)
                    return false;
                types += type;
                launcher.set_string_list ("Desktop Entry", "MimeType", types);
                updates.insert (application, launcher);
            }

            foreach (var application in updates.get_keys ()) {
                var folder = Path.build_filename (Environment.get_user_data_dir (), "applications");
                var destination = File.new_for_path (Path.build_filename (folder, application));
                if (!FileUtils.test (folder, FileTest.IS_DIR))
                    destination.get_parent ().make_directory_with_parents (cancellable);
                if (destination.query_exists (cancellable)) {
                    var backup = File.new_for_path (Path.build_filename (Environment.get_user_state_dir (), "winq4", "backups",
                        identity, timestamp, application));
                    if (!backup.get_parent ().query_exists (cancellable))
                        backup.get_parent ().make_directory_with_parents (cancellable);
                    destination.copy (backup, FileCopyFlags.NOFOLLOW_SYMLINKS, cancellable);
                }
                destination.replace_contents (updates.lookup (application).to_data ().data, null, false,
                    FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
                output ("Updated MIME declarations in " + destination.get_path ());
            }
            return true;
        }

        private void expand_mime_families (KeyFile defaults) throws Error {
            var types = ContentType.list_registered ();
            types.sort ((left, right) => strcmp (left, right));
            foreach (var family in defaults.get_keys ("Default Applications")) {
                if (!family.has_suffix ("/*"))
                    continue;
                var application = defaults.get_value ("Default Applications", family);
                defaults.remove_key ("Default Applications", family);
                foreach (var type in types) {
                    var mime = ContentType.get_mime_type (type);
                    bool media_type = mime.has_prefix ("audio/") || mime.has_prefix ("video/") || mime.has_prefix ("image/");
                    if (mime.has_prefix (family.substring (0, family.length - 1)) ||
                        (!media_type && ContentType.is_a (type, family)))
                        defaults.set_value ("Default Applications", mime, application);
                }
            }
        }

        private void rank_trinity_mime_application (KeyFile profile, string type, string selected) throws Error {
            int competing_rank = 0;
            int selected_rank = 0;
            string? selected_group = null;
            foreach (var group in profile.get_groups ()) {
                if (!profile.has_key (group, "ServiceType") || profile.get_string (group, "ServiceType") != type ||
                    !profile.has_key (group, "GenericServiceType") || profile.get_string (group, "GenericServiceType") != "Application" ||
                    !profile.has_key (group, "Application"))
                    continue;
                int rank = profile.has_key (group, "Preference") ? profile.get_integer (group, "Preference") : 0;
                if (profile.get_string (group, "Application") != selected) {
                    competing_rank = int.max (competing_rank, rank);
                } else if (selected_group == null || rank > selected_rank) {
                    selected_group = group;
                    selected_rank = rank;
                }
            }

            if (selected_group == null) {
                int index = 1;
                do {
                    selected_group = "%s - %d".printf (type, index++);
                } while (profile.has_group (selected_group));
            }
            profile.set_string (selected_group, "ServiceType", type);
            profile.set_string (selected_group, "GenericServiceType", "Application");
            profile.set_string (selected_group, "Application", selected);
            profile.set_boolean (selected_group, "AllowAsDefault", true);
            profile.set_integer (selected_group, "Preference", int.max (selected_rank, competing_rank + 1));
        }

        private string configured_content (Json.Object entry, string existing) throws Error {
            var kind = entry.get_string_member ("format");
            var source = entry.has_member ("payload") ? entry.get_string_member ("payload") : "";
            string desired = "";
            if (source != "") {
                var bytes = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + source, ResourceLookupFlags.NONE);
                if (bytes.get_size () > 0)
                    desired = ((string) bytes.get_data ()).substring (0, (int) bytes.get_size ());
                desired = (desired).replace ("$HOME", Environment.get_home_dir ())
                    .replace ("$CONFIG", Environment.get_user_config_dir ())
                    .replace ("$DATA", Environment.get_user_data_dir ())
                    .replace ("$STATE", Environment.get_user_state_dir ())
                    .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
            }
            if (kind == "copy")
                return desired;
            if (kind == "gtk-bookmarks") {
                var bookmarks = new GenericSet<string> (str_hash, str_equal);
                foreach (var line in existing.split ("\n")) {
                    if (line == "")
                        continue;
                    var uri = line.split (" ", 2)[0];
                    if (Uri.parse_scheme (uri) != null)
                        bookmarks.add (File.new_for_uri (uri).get_uri ());
                }
                string[] additions = {};
                var home = File.new_for_path (Environment.get_home_dir ()).get_uri ();
                foreach (var directory in new UserDirectory[] {UserDirectory.DOCUMENTS, UserDirectory.DOWNLOAD,
                    UserDirectory.MUSIC, UserDirectory.PICTURES, UserDirectory.VIDEOS}) {
                    var location = Environment.get_user_special_dir (directory);
                    if (location == null || !FileUtils.test (location, FileTest.IS_DIR))
                        continue;
                    var uri = File.new_for_path (location).get_uri ();
                    if (uri != home && bookmarks.add (uri))
                        additions += uri;
                }
                if (bookmarks.add ("computer:///"))
                    additions += "computer:/// Computer";
                if (additions.length == 0)
                    return existing;
                return existing + (existing == "" || existing.has_suffix ("\n") ? "" : "\n") +
                    string.joinv ("\n", additions) + "\n";
            }
            if (kind == "trinity-window-rule")
                return TrinityDesktop.merge_window_rule (existing, desired, entry.get_boolean_member_with_default ("remove", false));
            if (kind == "json" || kind == "vivaldi-profile") {
                var target = new Json.Parser ();
                target.load_from_data (desired);
                var current = new Json.Parser ();
                current.load_from_data (existing.strip () == "" ? "{}" : existing);
                if (current.get_root ().get_node_type () != Json.NodeType.OBJECT)
                    throw new IOError.INVALID_DATA ("The selected JSON configuration must contain an object.");
                merge_configuration (current.get_root ().get_object (), target.get_root ().get_object ());
                if (entry.has_member ("retired_array_ids"))
                    reconcile_retired_json_entries (current.get_root ().get_object (), entry.get_object_member ("retired_array_ids"), true);
                return Json.to_string (current.get_root (), true) + "\n";
            }
            if (kind == "ini" || kind == "desktop" || kind == "gearlever" || kind == "mimeapps" || kind == "trinity-mimeapps") {
                if (kind == "gearlever")
                    desired = desired.replace ("$QVIEW_ID", Checksum.compute_for_string (ChecksumType.MD5,
                        Path.build_filename (Environment.get_home_dir (), "AppImages", "qview.appimage")));
                var current = new KeyFile ();
                var flags = KeyFileFlags.KEEP_COMMENTS;
                if (kind == "desktop")
                    flags |= KeyFileFlags.KEEP_TRANSLATIONS;
                if (existing != "")
                    current.load_from_data (existing, existing.length, flags);
                else if (kind == "desktop" && entry.has_member ("base_path"))
                    current.load_from_file ((entry.get_string_member ("base_path")).replace ("$HOME", Environment.get_home_dir ())
                        .replace ("$CONFIG", Environment.get_user_config_dir ())
                        .replace ("$DATA", Environment.get_user_data_dir ())
                        .replace ("$STATE", Environment.get_user_state_dir ())
                        .replace ("$LIBEXEC", Config.LIBEXEC_DIR), flags);
                var target = new KeyFile ();
                target.load_from_data (desired, desired.length, KeyFileFlags.NONE);
                if (kind == "desktop" && entry.get_boolean_member_with_default ("unquote_simple_exec", false)) {
                    var shell_safe_executable = new Regex ("^\"(/[a-zA-Z0-9_./+-]+)\"(?=\\s|$)");
                    var command = target.get_string (KeyFileDesktop.GROUP, "Exec");
                    target.set_string (KeyFileDesktop.GROUP, "Exec", shell_safe_executable.replace (command, -1, 0, "\\1"));
                }
                if (kind == "mimeapps" || kind == "trinity-mimeapps")
                    expand_mime_families (target);
                if (kind == "trinity-mimeapps") {
                    var applications = new HashTable<string, DesktopAppInfo> (str_hash, str_equal);
                    foreach (var type in target.get_keys ("Default Applications"))
                        rank_trinity_mime_application (current, type, select_mime_application (target, type, applications));
                    return current.to_data ();
                }
                if (kind == "mimeapps") {
                    foreach (var type in target.get_keys ("Default Applications")) {
                        var applications = target.get_string_list ("Default Applications", type);
                        string[] associated = applications;
                        if (current.has_group ("Added Associations") && current.has_key ("Added Associations", type)) {
                            foreach (var application in current.get_string_list ("Added Associations", type)) {
                                if (!(application in associated))
                                    associated += application;
                            }
                        }
                        current.set_string_list ("Added Associations", type, associated);
                        if (current.has_group ("Removed Associations") && current.has_key ("Removed Associations", type)) {
                            string[] removed = {};
                            foreach (var application in current.get_string_list ("Removed Associations", type)) {
                                if (!(application in applications))
                                    removed += application;
                            }
                            if (removed.length == 0)
                                current.remove_key ("Removed Associations", type);
                            else
                                current.set_string_list ("Removed Associations", type, removed);
                        }
                    }
                }
                if (kind == "desktop" && current.has_group (KeyFileDesktop.GROUP) && current.has_key (KeyFileDesktop.GROUP, "Exec")) {
                    var command = current.get_string (KeyFileDesktop.GROUP, "Exec");
                    var interpreter = "/usr/bin/python3 ";
                    var packaged_helper = "\"" + Config.LIBEXEC_DIR + "/trinity-shortcut-helper\" browser-tab ";
                    var helper = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "trinity-shortcut-helper")
                        .replace ("\\", "\\\\").replace ("\"", "\\\"").replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%");
                    var account_helper = "\"" + helper + "\" browser-tab ";
                    foreach (var prefix in new string[] { interpreter + account_helper, account_helper,
                             interpreter + packaged_helper, packaged_helper }) {
                        if (!command.has_prefix (prefix))
                            continue;
                        var separator = new Regex ("\\s--(?=\\s%[uUfF](?:\\s|$))");
                        command = separator.replace (command.substring (prefix.length), -1, 0, "");
                        current.set_string (KeyFileDesktop.GROUP, "Exec", command);
                        break;
                    }
                }
                foreach (var group in target.get_groups ()) {
                    foreach (var key in target.get_keys (group)) {
                        if (kind == "desktop" && key == "Exec" && entry.has_member ("launch_flags")) {
                            var command = current.has_group (group) && current.has_key (group, key) ?
                                current.get_string (group, key) : target.get_string (group, key);
                            foreach (var item in entry.get_array_member ("launch_flags").get_elements ()) {
                                var argument = item.get_string ();
                                var separator = argument.index_of ("=");
                                var name = argument.substring (0, separator);
                                var expression = new Regex ("(^|\\s)" + Regex.escape_string (name) + "=([^\\s]+)");
                                MatchInfo match;
                                if (expression.match (command, 0, out match)) {
                                    var value = argument.substring (separator + 1);
                                    if (name == "--enable-features") {
                                        var existing_features = match.fetch (2).replace ("\"", "");
                                        if (!(value in existing_features.split (",")))
                                            value = existing_features + "," + value;
                                        else
                                            value = existing_features;
                                    }
                                    int begin;
                                    int end;
                                    match.fetch_pos (0, out begin, out end);
                                    command = command.substring (0, begin) + match.fetch (1) + name + "=" + value + command.substring (end);
                                } else {
                                    var field_code = new Regex ("\\s%[uUfF](?:\\s|$)");
                                    if (field_code.match (command, 0, out match)) {
                                        int begin;
                                        int end;
                                        match.fetch_pos (0, out begin, out end);
                                        command = command.substring (0, begin) + " " + argument + command.substring (begin);
                                    } else
                                        command += " " + argument;
                                }
                            }
                            current.set_string (group, key, command);
                        } else
                            current.set_value (group, key, target.get_value (group, key));
                    }
                }
                return current.to_data ();
            }
            if (kind == "text-keys") {
                var keys = new HashTable<string, string> (str_hash, str_equal);
                bool replace_only = entry.get_boolean_member_with_default ("replace_only", false);
                string[] repeatable = {};
                if (entry.has_member ("repeatable_keys")) {
                    foreach (var key in entry.get_array_member ("repeatable_keys").get_elements ())
                        repeatable += key.get_string ();
                }
                foreach (var line in desired.split ("\n")) {
                    int separator = line.index_of ("=");
                    if (separator > 0)
                        keys.insert (line.substring (0, separator).strip (), line);
                }
                var merged = new StringBuilder ();
                foreach (var line in existing.split ("\n")) {
                    int separator = line.index_of ("=");
                    if (separator > 0) {
                        var key = line.substring (0, separator).strip ();
                        if (keys.contains (key) && (!(key in repeatable) || line.strip () == keys.lookup (key).strip ())) {
                            if (replace_only)
                                merged.append (keys.lookup (key) + "\n");
                            continue;
                        }
                    }
                    if (line != "" || merged.len > 0)
                        merged.append (line + "\n");
                }
                return replace_only ? merged.str.chomp () + "\n" : merged.str.strip () + "\n" + desired;
            }
            if (kind == "terminal-list") {
                var merged = new StringBuilder (desired);
                foreach (var line in existing.split ("\n")) {
                    if (line.strip () != "" && line.strip () != desired.strip ())
                        merged.append (line + "\n");
                }
                return merged.str;
            }
            if (kind == "block" || kind == "firefox" || kind == "css") {
                string remaining = existing;
                string prefix = kind == "css" ? "/*" : kind == "firefox" ? "//" : "#";
                string suffix = kind == "css" ? " */" : "";
                var start = "%s BEGIN WinQ4 %s%s".printf (prefix, identity, suffix);
                var finish = "%s END WinQ4 %s%s".printf (prefix, identity, suffix);
                var beginning = new Regex ("^" + Regex.escape_string (start) + "\\r?$", RegexCompileFlags.MULTILINE);
                MatchInfo start_match;
                if (beginning.match (remaining, 0, out start_match)) {
                    int begin;
                    int content_begin;
                    start_match.fetch_pos (0, out begin, out content_begin);
                    var ending = new Regex ("^" + Regex.escape_string (finish) + "\\r?$", RegexCompileFlags.MULTILINE);
                    MatchInfo end_match;
                    if (!ending.match_full (remaining, -1, content_begin, 0, out end_match))
                        throw new IOError.INVALID_DATA ("The existing XPQ4+ configuration block is incomplete.");
                    int content_end;
                    int end;
                    end_match.fetch_pos (0, out content_end, out end);
                    remaining = remaining.substring (0, begin) + remaining.substring (end);
                }
                var separator = remaining.has_suffix ("\n") ? "\n" : "\n\n";
                if (kind == "css") {
                    remaining = remaining.chomp ();
                    separator = remaining == "" ? "" : "\n\n";
                    desired = desired.chomp ();
                }
                return remaining + separator + start + "\n" + desired + "\n" + finish + "\n";
            }
            throw new IOError.INVALID_DATA ("Unknown configuration format %s", kind);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (specification.has_member ("required_paths")) {
                foreach (var node in specification.get_array_member ("required_paths").get_elements ()) {
                    var path = (node.get_string ()).replace ("$HOME", Environment.get_home_dir ())
                        .replace ("$CONFIG", Environment.get_user_config_dir ())
                        .replace ("$DATA", Environment.get_user_data_dir ())
                        .replace ("$STATE", Environment.get_user_state_dir ())
                        .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                    if (!FileUtils.test (path, FileTest.EXISTS))
                        return new Assessment (OptionState.UNAVAILABLE, "Required file is not installed: " + path);
                }
            }
            if (specification.has_member ("required_programs")) {
                foreach (var node in specification.get_array_member ("required_programs").get_elements ()) {
                    if (!account_program_available (node.get_string ()))
                        return new Assessment (OptionState.UNAVAILABLE, "Install %s before applying this setup.".printf (node.get_string ()), "", true);
                }
            }
            if (specification.has_member ("required_applications")) {
                foreach (var node in specification.get_array_member ("required_applications").get_elements ()) {
                    if (find_desktop_application (node.get_string ()) == null)
                        return new Assessment (OptionState.UNAVAILABLE, "Install the selected application before applying its file associations.", "", true);
                }
            }
            uint matches = 0;
            uint applicable_files = 0;
            string[] observed = {};
            var files = specification.get_array_member ("files");
            bool replace_symlinks = specification.get_boolean_member_with_default ("replace_symlinks", false);
            foreach (var node in files.get_elements ()) {
                if (cancellable != null)
                    cancellable.set_error_if_cancelled ();
                var entry = node.get_object ();
                var format = entry.get_string_member ("format");
                string path;
                if (entry.get_string_member ("path").has_prefix ("$FIREFOX")) {
                    try {
                        var directory = profile_directory ();
                        new FirefoxProfileLock (directory, false);
                        path = entry.get_string_member ("path").replace ("$FIREFOX", directory);
                    } catch (IOError.NOT_FOUND error) {
                        return new Assessment (OptionState.DIFFERENT, error.message);
                    } catch (Error error) {
                        return new Assessment (OptionState.UNAVAILABLE, error.message);
                    }
                } else
                    path = (entry.get_string_member ("path")).replace ("$TDE_CONFIG", TrinityDesktop.config_directory ())
                        .replace ("$TDE_HOME", TrinityDesktop.home_directory ())
                        .replace ("$HOME", Environment.get_home_dir ())
                        .replace ("$CONFIG", Environment.get_user_config_dir ())
                        .replace ("$DATA", Environment.get_user_data_dir ())
                        .replace ("$STATE", Environment.get_user_state_dir ())
                        .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                if ((entry.get_boolean_member_with_default ("if_present", false) && !FileUtils.test (path, FileTest.EXISTS)) ||
                    (entry.has_member ("if_path_exists") && !FileUtils.test (entry.get_string_member ("if_path_exists"), FileTest.EXISTS)))
                    continue;
                applicable_files++;
                if (path.contains ("/vivaldi/") && FileUtils.test (Path.build_filename (Environment.get_user_config_dir (), "vivaldi", "SingletonLock"), FileTest.IS_SYMLINK))
                    return new Assessment (OptionState.UNAVAILABLE, "Close Vivaldi before changing its profile preferences.");
                bool match = false;
                if (format == "trinity-ini") {
                    match = FileUtils.test (path, FileTest.EXISTS) &&
                        (yield configure_trinity_preferences (entry, path, false, cancellable));
                } else if (format == "absent") {
                    match = !FileUtils.test (path, FileTest.EXISTS) && !FileUtils.test (path, FileTest.IS_SYMLINK);
                } else if (format == "link") {
                    var target = (entry.get_string_member ("target")).replace ("$HOME", Environment.get_home_dir ())
                        .replace ("$CONFIG", Environment.get_user_config_dir ())
                        .replace ("$DATA", Environment.get_user_data_dir ())
                        .replace ("$STATE", Environment.get_user_state_dir ())
                        .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                    if (!FileUtils.test (target, FileTest.EXISTS) && entry.has_member ("alternatives")) {
                        foreach (var alternative in entry.get_array_member ("alternatives").get_elements ()) {
                            var candidate = (alternative.get_string ()).replace ("$HOME", Environment.get_home_dir ())
                                .replace ("$CONFIG", Environment.get_user_config_dir ())
                                .replace ("$DATA", Environment.get_user_data_dir ())
                                .replace ("$STATE", Environment.get_user_state_dir ())
                                .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                            if (FileUtils.test (candidate, FileTest.EXISTS)) {
                                target = candidate;
                                break;
                            }
                        }
                    }
                    if (!FileUtils.test (target, FileTest.EXISTS))
                        return new Assessment (OptionState.UNAVAILABLE, "Install the selected theme before applying its links.", "", true);
                    if (FileUtils.test (path, FileTest.IS_SYMLINK))
                        match = FileUtils.read_link (path) == target;
                } else if (format == "vivaldi-data") {
                    match = FileUtils.test (path, FileTest.IS_REGULAR);
                } else if (format == "binary") {
                    if (FileUtils.test (path, FileTest.EXISTS)) {
                        if (entry.has_member ("extension_id")) {
                            if (Environment.find_program_in_path ("python3") == null)
                                return new Assessment (OptionState.UNAVAILABLE, "Install Python support to inspect the existing browser theme.", "", true);
                            match = yield browser_theme_is_installed (entry, path, cancellable);
                            if (!match)
                                return new Assessment (OptionState.UNAVAILABLE, "The existing theme extension cannot be verified and will be retained.");
                        } else {
                            var existing = File.new_for_path (path).load_bytes (cancellable);
                            if (entry.has_member ("sha256"))
                                match = Checksum.compute_for_bytes (ChecksumType.SHA256, existing) == entry.get_string_member ("sha256");
                            else {
                                var desired = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
                                match = existing.compare (desired) == 0;
                            }
                            if (entry.get_boolean_member_with_default ("executable", false))
                                match = match && FileUtils.test (path, FileTest.IS_EXECUTABLE);
                        }
                    }
                } else {
                    string existing = "";
                    if (FileUtils.test (path, FileTest.EXISTS))
                        FileUtils.get_contents (path, out existing);
                    if (format == "block" || format == "firefox") {
                        var bytes = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
                        var desired = (((string) bytes.get_data ()).substring (0, (int) bytes.get_size ())).replace ("$HOME", Environment.get_home_dir ())
                            .replace ("$CONFIG", Environment.get_user_config_dir ())
                            .replace ("$DATA", Environment.get_user_data_dir ())
                            .replace ("$STATE", Environment.get_user_state_dir ())
                            .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                        match = existing.contains (desired);
                    } else if (format == "json" || format == "vivaldi-profile") {
                        var bytes = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
                        var desired = new Json.Parser ();
                        desired.load_from_data ((((string) bytes.get_data ()).substring (0, (int) bytes.get_size ())).replace ("$HOME", Environment.get_home_dir ())
                            .replace ("$CONFIG", Environment.get_user_config_dir ())
                            .replace ("$DATA", Environment.get_user_data_dir ())
                            .replace ("$STATE", Environment.get_user_state_dir ())
                            .replace ("$LIBEXEC", Config.LIBEXEC_DIR));
                        var current = new Json.Parser ();
                        if (existing.strip () != "") {
                            current.load_from_data (existing);
                            if (current.get_root ().get_node_type () != Json.NodeType.OBJECT)
                                throw new IOError.INVALID_DATA ("The selected JSON configuration must contain an object.");
                            match = configuration_matches (current.get_root (), desired.get_root ());
                            if (match && entry.has_member ("retired_array_ids"))
                                match = !reconcile_retired_json_entries (current.get_root ().get_object (),
                                    entry.get_object_member ("retired_array_ids"), false);
                        }
                        if (format == "vivaldi-profile") {
                            try {
                                match = (yield configure_vivaldi_profile ("inspect", Path.get_dirname (path), null, cancellable)) == "matching" && match;
                            } catch (Error error) {
                                return new Assessment (OptionState.UNAVAILABLE, error.message);
                            }
                        }
                    } else if (format == "trinity-mimeapps" || FileUtils.test (path, FileTest.EXISTS)) {
                        match = configured_content (entry, existing).strip () == existing.strip ();
                        if (match && format == "trinity-mimeapps")
                            match = configure_trinity_mime_launchers (entry, null, cancellable);
                    }
                }
                bool replace_symlink = entry.get_boolean_member_with_default ("replace_symlinks", replace_symlinks) &&
                    FileUtils.test (path, FileTest.IS_SYMLINK);
                if (match && !replace_symlink)
                    matches++;
                else if (format != "link" && format != "absent" && (replace_symlink || FileUtils.test (path, FileTest.EXISTS))) {
                    var file = File.new_for_path (path);
                    var writable = replace_symlink ? file.get_parent () : file;
                    if (!writable.query_info (FileAttribute.ACCESS_CAN_WRITE, FileQueryInfoFlags.NONE, cancellable)
                        .get_attribute_boolean (FileAttribute.ACCESS_CAN_WRITE))
                        return new Assessment (OptionState.UNAVAILABLE, "The selected configuration file is read-only: " + path);
                }
                observed += path;
            }
            return new Assessment (matches == applicable_files ? OptionState.MATCHING :
                matches == 0 ? OptionState.DIFFERENT : OptionState.PARTIAL,
                "%u of %u files match".printf (matches, applicable_files), string.joinv ("\n", observed));
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var timestamp = new DateTime.now_utc ().format ("%Y%m%dT%H%M%S%fZ");
            FirefoxProfileLock? profile_lock = null;
            string? profile = null;
            string? vivaldi_stage = null;
            var applications_directory = Path.build_filename (Environment.get_user_data_dir (), "applications");
            bool refresh_trinity_applications = false;
            bool refresh_trinity_preferences = false;
            bool refresh_trinity_panel = false;
            bool refresh_trinity_window_manager = specification.get_boolean_member_with_default ("refresh_trinity_window_manager", false);
            bool replace_symlinks = specification.get_boolean_member_with_default ("replace_symlinks", false);
            try {
                foreach (var node in specification.get_array_member ("files").get_elements ()) {
                    if (cancellable != null)
                        cancellable.set_error_if_cancelled ();
                    var entry = node.get_object ();
                    var path = entry.get_string_member ("path");
                    if (path.has_prefix ("$FIREFOX")) {
                        if (profile_lock == null) {
                            profile = profile_directory (true);
                            profile_lock = new FirefoxProfileLock (profile, true);
                        }
                        path = path.replace ("$FIREFOX", profile);
                    } else
                        path = path.replace ("$TDE_CONFIG", TrinityDesktop.config_directory ())
                        .replace ("$TDE_HOME", TrinityDesktop.home_directory ())
                        .replace ("$HOME", Environment.get_home_dir ())
                        .replace ("$CONFIG", Environment.get_user_config_dir ())
                        .replace ("$DATA", Environment.get_user_data_dir ())
                        .replace ("$STATE", Environment.get_user_state_dir ())
                        .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                    if ((entry.get_boolean_member_with_default ("if_present", false) && !FileUtils.test (path, FileTest.EXISTS)) ||
                        (entry.has_member ("if_path_exists") && !FileUtils.test (entry.get_string_member ("if_path_exists"), FileTest.EXISTS)))
                        continue;
                    var destination = File.new_for_path (path);
                    var format = entry.get_string_member ("format");
                    bool replace_symlink = entry.get_boolean_member_with_default ("replace_symlinks", replace_symlinks) &&
                        FileUtils.test (path, FileTest.IS_SYMLINK);
                    if (path.contains ("/vivaldi/") && FileUtils.test (Path.build_filename (Environment.get_user_config_dir (), "vivaldi", "SingletonLock"), FileTest.IS_SYMLINK))
                        throw new IOError.BUSY ("Close Vivaldi before changing its profile preferences.");
                    if (format == "vivaldi-profile") {
                        var directory = Path.get_dirname (path);
                        if (DirUtils.create_with_parents (directory, 0700) != 0)
                            throw new IOError.FAILED ("Could not prepare the Vivaldi profile directory.");
                        vivaldi_stage = DirUtils.mkdtemp (Path.build_filename (directory, ".winq4-XXXXXX"));
                        if (vivaldi_stage == null)
                            throw new IOError.FAILED ("Could not stage Vivaldi's preferences.");
                        output ("Preparing Vivaldi's search defaults and Start Page.");
                        yield configure_vivaldi_profile ("apply", Path.get_dirname (path), vivaldi_stage, cancellable);
                        if (FileUtils.test (Path.build_filename (Environment.get_user_config_dir (), "vivaldi", "SingletonLock"), FileTest.IS_SYMLINK))
                            throw new IOError.BUSY ("Close Vivaldi before changing its profile preferences.");
                    }
                    if (format == "trinity-mimeapps")
                        configure_trinity_mime_launchers (entry, timestamp, cancellable);
                    if (format == "absent" && !destination.query_exists () && !FileUtils.test (path, FileTest.IS_SYMLINK))
                        continue;
                    if (entry.get_string_member ("format") == "binary" && entry.has_member ("extension_id") && destination.query_exists ()) {
                        if (!(yield browser_theme_is_installed (entry, path, cancellable)))
                            throw new IOError.NOT_SUPPORTED ("The existing theme extension cannot be verified and will be retained.");
                        output ("Retained the existing Firefox theme extension.");
                        continue;
                    }
                    var parent = destination.get_parent ();
                    if (!parent.query_exists ())
                        parent.make_directory_with_parents (cancellable);
                    if (destination.query_exists () || FileUtils.test (path, FileTest.IS_SYMLINK)) {
                        var backup_directory = File.new_for_path (Path.build_filename (Environment.get_user_state_dir (),
                            "winq4", "backups", identity, timestamp));
                        if (!backup_directory.query_exists ())
                            backup_directory.make_directory_with_parents (cancellable);
                        var basename = destination.get_basename ();
                        var backup = backup_directory.get_child (basename);
                        if (backup.query_exists (cancellable)) {
                            var directory_name = parent.get_basename ();
                            backup = backup_directory.get_child (directory_name + "-" + basename);
                            int index = 2;
                            while (backup.query_exists (cancellable))
                                backup = backup_directory.get_child ("%s-%d-%s".printf (directory_name, index++, basename));
                        }
                        var flags = format == "link" || replace_symlink
                            ? FileCopyFlags.NOFOLLOW_SYMLINKS | FileCopyFlags.OVERWRITE : FileCopyFlags.OVERWRITE;
                        if (format == "absent" || destination.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS, cancellable) == FileType.DIRECTORY)
                            destination.move (backup, FileCopyFlags.OVERWRITE, cancellable);
                        else
                            destination.copy (backup, flags, cancellable);
                    }
                    if (format == "absent") {
                        output ("Backed up " + path);
                        continue;
                    }
                    if (format == "trinity-ini") {
                        yield configure_trinity_preferences (entry, path, true, cancellable);
                    } else if (format == "link") {
                        var target = (entry.get_string_member ("target")).replace ("$HOME", Environment.get_home_dir ())
                            .replace ("$CONFIG", Environment.get_user_config_dir ())
                            .replace ("$DATA", Environment.get_user_data_dir ())
                            .replace ("$STATE", Environment.get_user_state_dir ())
                            .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                        if (!FileUtils.test (target, FileTest.EXISTS) && entry.has_member ("alternatives")) {
                            foreach (var alternative in entry.get_array_member ("alternatives").get_elements ()) {
                                var candidate = (alternative.get_string ()).replace ("$HOME", Environment.get_home_dir ())
                                    .replace ("$CONFIG", Environment.get_user_config_dir ())
                                    .replace ("$DATA", Environment.get_user_data_dir ())
                                    .replace ("$STATE", Environment.get_user_state_dir ())
                                    .replace ("$LIBEXEC", Config.LIBEXEC_DIR);
                                if (FileUtils.test (candidate, FileTest.EXISTS)) {
                                    target = candidate;
                                    break;
                                }
                            }
                        }
                        if (!FileUtils.test (target, FileTest.EXISTS))
                            throw new IOError.NOT_FOUND ("Theme file is not installed: %s", target);
                        if (destination.query_exists () || FileUtils.test (path, FileTest.IS_SYMLINK))
                            destination.delete (cancellable);
                        destination.make_symbolic_link (target, cancellable);
                    } else if (format == "vivaldi-data") {
                        var staged = File.new_for_path (Path.build_filename (vivaldi_stage, "Default", Path.get_basename (path)));
                        staged.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0600, FileQueryInfoFlags.NONE, cancellable);
                        staged.move (destination, FileCopyFlags.OVERWRITE | FileCopyFlags.NOFOLLOW_SYMLINKS, cancellable);
                    } else if (format == "binary") {
                        Bytes bytes;
                        if (entry.has_member ("url"))
                            bytes = yield download_browser_theme (entry, cancellable);
                        else
                            bytes = resources_lookup_data ("/com/rispeng/WinQ4/payloads/" + entry.get_string_member ("payload"), ResourceLookupFlags.NONE);
                        destination.replace_contents (bytes.get_data (), null, false, FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
                        if (entry.get_boolean_member_with_default ("executable", false))
                            destination.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700, FileQueryInfoFlags.NONE, cancellable);
                    } else {
                        string existing = "";
                        string? etag = null;
                        if (destination.query_exists ()) {
                            if (format == "trinity-window-rule") {
                                uint8[] content;
                                destination.load_contents (cancellable, out content, out etag);
                                existing = (string) content;
                            } else
                                FileUtils.get_contents (path, out existing);
                        }
                        var merged = configured_content (entry, existing);
                        if (format == "vivaldi-profile") {
                            var configured = new Json.Parser ();
                            configured.load_from_data (merged);
                            var staged = new Json.Parser ();
                            staged.load_from_file (Path.build_filename (vivaldi_stage, "Default", "Preferences"));
                            var preferences = configured.get_root ().get_object ();
                            var staged_preferences = staged.get_root ().get_object ();
                            foreach (var key in new string[] { "default_search_provider", "default_search_provider_data" })
                                preferences.set_member (key, staged_preferences.get_member (key).copy ());
                            var vivaldi = preferences.get_object_member ("vivaldi");
                            if (!vivaldi.has_member ("bookmarks"))
                                vivaldi.set_object_member ("bookmarks", new Json.Object ());
                            var bookmark_settings = vivaldi.get_object_member ("bookmarks");
                            var staged_vivaldi = staged_preferences.get_object_member ("vivaldi");
                            var staged_bookmarks = staged_vivaldi.get_object_member ("bookmarks");
                            foreach (var key in new string[] { "language", "version" })
                                bookmark_settings.set_member (key, staged_bookmarks.get_member (key).copy ());
                            var panels = vivaldi.get_object_member ("panels");
                            if (!panels.has_member ("web"))
                                panels.set_object_member ("web", new Json.Object ());
                            var web_panels = panels.get_object_member ("web");
                            var staged_web_panels = staged_vivaldi.get_object_member ("panels").get_object_member ("web");
                            foreach (var key in new string[] { "elements", "removed_elements" })
                                web_panels.set_member (key, staged_web_panels.get_member (key).copy ());
                            var removed_panels = new GenericSet<string> (str_hash, str_equal);
                            foreach (var item in web_panels.get_array_member ("removed_elements").get_elements ())
                                removed_panels.add (item.get_object ().get_string_member ("id"));
                            var toolbar = vivaldi.get_object_member ("toolbars").get_array_member ("panel");
                            for (uint index = toolbar.get_length (); index > 0; index--) {
                                if (removed_panels.contains (toolbar.get_string_element (index - 1)))
                                    toolbar.remove_element (index - 1);
                            }
                            merged = Json.to_string (configured.get_root (), true) + "\n";
                        }
                        destination.replace_contents (merged.data, etag, false,
                            replace_symlink ? FileCreateFlags.REPLACE_DESTINATION : FileCreateFlags.NONE, null, cancellable);
                    }
                    output ("Updated " + path);
                    refresh_trinity_applications = refresh_trinity_applications || format == "trinity-mimeapps" ||
                        (path.has_suffix (".desktop") && Path.get_dirname (path) == applications_directory);
                    refresh_trinity_preferences = refresh_trinity_preferences || format == "trinity-ini";
                    refresh_trinity_panel = refresh_trinity_panel || entry.has_member ("bourbon_browser");
                    refresh_trinity_window_manager = refresh_trinity_window_manager || format == "trinity-window-rule";
                }
                if (Environment.get_variable ("TDE_FULL_SESSION") == "true") {
                    if (refresh_trinity_applications) {
                        string[] search_directories = Environment.get_system_data_dirs ();
                        foreach (var directory in flatpak_export_directories ()) {
                            if (!(directory in search_directories))
                                search_directories += directory;
                        }
                        yield run_process ({ "/usr/bin/env", "XDG_DATA_DIRS=" + string.joinv (Path.SEARCHPATH_SEPARATOR_S, search_directories),
                            "/opt/trinity/bin/tdebuildsycoca" }, cancellable);
                    }
                    if (refresh_trinity_preferences)
                        yield run_process ({ "/opt/trinity/bin/dcop", "tdelauncher", "tdelauncher", "reparseConfiguration" }, cancellable);
                    if (refresh_trinity_panel)
                        yield run_process (TrinityDesktop.PANEL_RESTART, cancellable, true, false);
                    if (specification.get_boolean_member_with_default ("refresh_trinity_screensaver", false))
                        yield run_process ({ "/opt/trinity/bin/dcop", "--no-user-time", "kdesktop", "KScreensaverIface", "configure" }, cancellable);
                    if (refresh_trinity_window_manager)
                        yield run_process (TrinityDesktop.WINDOW_MANAGER_RELOAD, cancellable, true, false);
                    if (specification.get_boolean_member_with_default ("refresh_trinity_fonts", false) &&
                        FileUtils.test (TrinityDesktop.CONTROL_HELPER, FileTest.IS_EXECUTABLE))
                        yield run_process ({ TrinityDesktop.CONTROL_HELPER, "--reload-fonts" }, cancellable);
                    if (specification.get_boolean_member_with_default ("refresh_trinity_desktop_behavior", false))
                        yield run_process ({ TrinityDesktop.CONTROL_HELPER, "--reload-desktop-behavior" }, cancellable);
                }
            } finally {
                profile_lock = null;
                if (vivaldi_stage != null) {
                    try {
                        yield run_process ({ "rm", "-rf", "--", vivaldi_stage }, null);
                    } catch (Error error) {
                        warning ("Could not remove Vivaldi's staging directory: %s", error.message);
                    }
                }
            }
        }
    }
}
