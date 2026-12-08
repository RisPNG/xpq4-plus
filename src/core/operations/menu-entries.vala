namespace WinQ4 {
    public class MenuDuplicatesOperation : Operation {
        private const string ENTRY = KeyFileDesktop.GROUP;
        private const string REBUILD = "/opt/trinity/bin/tdebuildsycoca";

        private class Launcher : Object {
            public string id;
            public DesktopAppInfo app;
            public File source;
            public DateTime modified;

            public Launcher (string id, DesktopAppInfo app, File source, DateTime modified) {
                this.id = id;
                this.app = app;
                this.source = source;
                this.modified = modified;
            }
        }

        private Launcher[] duplicate_launchers (Cancellable? cancellable) throws Error {
            var directory = Path.build_filename (Environment.get_user_data_dir (), "applications");
            var commands = new HashTable<string, Launcher> (str_hash, str_equal);
            Launcher[] duplicates = {};
            foreach (var info in AppInfo.get_all ()) {
                if (cancellable != null)
                    cancellable.set_error_if_cancelled ();
                var app = info as DesktopAppInfo;
                if (app == null || app.get_filename () == null)
                    continue;
                var id = app.get_id ();
                var local = Path.build_filename (directory, id);
                var filename = FileUtils.test (local, FileTest.IS_REGULAR) ? local : app.get_filename ();
                app = new DesktopAppInfo.from_filename (filename);
                if (app == null || app.get_nodisplay () || !(app.should_show () || app.get_show_in ("TDE")))
                    continue;
                var command = app.get_commandline ();
                if (command == null || app.get_boolean ("DBusActivatable"))
                    continue;

                string[] arguments;
                try {
                    Shell.parse_argv (command, out arguments);
                } catch (ShellError error) {
                    continue;
                }
                if (arguments.length == 0)
                    continue;
                if (!arguments[0].contains ("/"))
                    arguments[0] = Environment.find_program_in_path (arguments[0]) ?? arguments[0];
                var key = new StringBuilder (app.get_boolean ("Terminal") ? "terminal " : "application ");
                key.append (Shell.quote (app.get_string ("Path") ?? ""));
                foreach (var argument in arguments) {
                    key.append_c (' ');
                    key.append (Shell.quote (argument));
                }

                var source = File.new_for_path (filename);
                FileInfo metadata;
                try {
                    metadata = source.query_info ("time::modified,time::modified-usec", FileQueryInfoFlags.NONE, cancellable);
                } catch (IOError.NOT_FOUND error) {
                    continue;
                }
                var launcher = new Launcher (id, app, source, metadata.get_modification_date_time ());
                var latest = commands.lookup (key.str);
                if (latest == null) {
                    commands.insert (key.str, launcher);
                } else if (launcher.modified.compare (latest.modified) > 0 ||
                           (launcher.modified.equal (latest.modified) && strcmp (id, latest.id) < 0)) {
                    duplicates += latest;
                    commands.insert (key.str, launcher);
                } else {
                    duplicates += launcher;
                }
            }
            return duplicates;
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            var duplicates = duplicate_launchers (cancellable);
            if (duplicates.length == 0)
                return new Assessment (OptionState.MATCHING, "No duplicate application commands are visible.");
            string[] names = {};
            foreach (var launcher in duplicates)
                names += launcher.app.get_display_name ();
            return new Assessment (OptionState.DIFFERENT, "%u older launchers can be hidden.".printf (duplicates.length),
                string.joinv ("\n", names));
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var directory = File.new_for_path (Path.build_filename (Environment.get_user_data_dir (), "applications"));
            try {
                directory.make_directory_with_parents (cancellable);
            } catch (IOError.EXISTS error) {
            }
            foreach (var launcher in duplicate_launchers (cancellable)) {
                uint8[] contents;
                string? etag;
                launcher.source.load_contents (cancellable, out contents, out etag);
                var keyfile = new KeyFile ();
                keyfile.load_from_data ((string) contents, contents.length,
                    KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
                keyfile.set_boolean (ENTRY, "NoDisplay", true);
                var target = launcher.source;
                if (directory.get_relative_path (launcher.source) == null) {
                    target = directory.get_child (launcher.id);
                    etag = null;
                } else {
                    TrinityDesktop.back_up_configuration ("menu-duplicates", launcher.source.get_basename (), contents, cancellable);
                }
                target.replace_contents (keyfile.to_data ().data, etag, false, FileCreateFlags.NONE, null, cancellable);
                output ("Hid %s from the application menu.".printf (launcher.app.get_display_name ()));
            }
            if (Environment.get_variable ("TDE_FULL_SESSION") == "true" && FileUtils.test (REBUILD, FileTest.IS_EXECUTABLE))
                yield run_process ({ REBUILD }, cancellable, true, false);
        }
    }
}
