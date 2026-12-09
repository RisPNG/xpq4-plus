namespace WinQ4 {
    public class TrinityWindowDragOperation : Operation {
        private const string READ_CONFIG = "/opt/trinity/bin/kreadconfig";
        private const string WRITE_CONFIG = "/opt/trinity/bin/kwriteconfig";
        private const string DCOP = "/opt/trinity/bin/dcop";
        private const string PYTHON = "/usr/bin/python3";
        private File helper = File.new_for_path (Path.build_filename (Environment.get_user_data_dir (),
            "winq4", "helpers", "window-drag.py"));
        private File autostart = File.new_for_path (Path.build_filename (Environment.get_user_config_dir (),
            "autostart", "com.rispeng.WinQ4.WindowDrag.desktop"));

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" ||
                (Environment.get_variable ("DISPLAY") ?? "") == "")
                return new Assessment (OptionState.UNAVAILABLE, "Open XPQ4+ from a Trinity X11 session to configure window dragging.");
            if (!FileUtils.test (READ_CONFIG, FileTest.IS_EXECUTABLE) || !FileUtils.test (WRITE_CONFIG, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test (DCOP, FileTest.IS_EXECUTABLE) ||
                !FileUtils.test ("/usr/lib/python3/dist-packages/Xlib/display.py", FileTest.IS_REGULAR))
                return new Assessment (OptionState.UNAVAILABLE, "Trinity and the XPQ4+ X11 dependencies are required.");
            return yield configure_window_drag (false, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            yield configure_window_drag (true, cancellable);
        }

        private async Assessment configure_window_drag (bool write, Cancellable? cancellable) throws Error {
            var mode = (yield run_process ({ READ_CONFIG, "--file", "twinrc", "--group", "Windows",
                "--key", "MoveMode" }, cancellable, true, false)).strip ();
            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/helpers/window-drag.py", ResourceLookupFlags.NONE);
            var entry = new KeyFile ();
            entry.set_string ("Desktop Entry", "Type", "Application");
            entry.set_string ("Desktop Entry", "Name", "XPQ4+ window dragging");
            var executable = helper.get_path ().replace ("\\", "\\\\").replace ("\"", "\\\"")
                .replace ("`", "\\`").replace ("$", "\\$").replace ("%", "%%");
            entry.set_string ("Desktop Entry", "Exec", PYTHON + " \"" + executable + "\"");
            entry.set_string_list ("Desktop Entry", "OnlyShowIn", { "TDE" });
            entry.set_integer ("Desktop Entry", "X-TDE-autostart-phase", 2);
            var startup = new Bytes (entry.to_data ().data);
            bool helper_matches = helper.query_exists (cancellable) && helper.load_bytes (cancellable).compare (payload) == 0;
            bool startup_matches = autostart.query_exists (cancellable) && autostart.load_bytes (cancellable).compare (startup) == 0;
            string[] check = { PYTHON, helper.get_path (), "--status" };
            bool running = helper_matches && (yield run_process (check, cancellable, true, false)).strip () == "running";
            const string matching = "Trinity moves windows while dragging and checks for missed mouse releases.";
            if (!write) {
                if (mode == "Opaque" && startup_matches && running)
                    return new Assessment (OptionState.MATCHING, matching);
                return new Assessment (OptionState.DIFFERENT, "Window drag release handling needs to be configured.");
            }

            if (!helper_matches) {
                DirUtils.create_with_parents (helper.get_parent ().get_path (), 0700);
                helper.replace_contents (payload.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
            }
            if (!startup_matches) {
                DirUtils.create_with_parents (autostart.get_parent ().get_path (), 0700);
                autostart.replace_contents (startup.get_data (), null, false,
                    FileCreateFlags.PRIVATE | FileCreateFlags.REPLACE_DESTINATION, null, cancellable);
            }
            if (mode != "Opaque") {
                var config = File.new_for_path (Path.build_filename (TrinityDesktop.config_directory (), "twinrc"));
                if (config.query_exists (cancellable))
                    TrinityDesktop.back_up_configuration ("desktop-window-drag", "twinrc",
                        config.load_bytes (cancellable).get_data (), cancellable);
                yield run_process ({ WRITE_CONFIG, "--file", "twinrc", "--group", "Windows",
                    "--key", "MoveMode", "Opaque" }, cancellable, true, false);
            }
            yield run_process (TrinityDesktop.WINDOW_MANAGER_RELOAD, cancellable, true, false);
            if (!running) {
                var watcher = new Subprocess.newv ({ PYTHON, helper.get_path () },
                    SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                for (int attempt = 0; attempt < 10; attempt++) {
                    Timeout.add (100, () => {
                        configure_window_drag.callback ();
                        return Source.REMOVE;
                    });
                    yield;
                    if ((yield run_process (check, cancellable, true, false)).strip () == "running")
                        return new Assessment (OptionState.MATCHING, matching);
                }
                watcher.force_exit ();
                throw new IOError.FAILED ("The window drag release check did not start.");
            }
            return new Assessment (OptionState.MATCHING, matching);
        }
    }
}
