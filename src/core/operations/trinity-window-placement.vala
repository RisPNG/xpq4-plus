namespace WinQ4 {
    public class TrinityWindowPlacementOperation : ConfigurationOperation {
        private const string PYTHON = "/usr/bin/python3";
        private const string PAYLOAD = "/com/rispeng/WinQ4/payloads/helpers/window-positions.py";
        private string helper = Path.build_filename (Environment.get_user_data_dir (), "winq4", "helpers", "window-positions.py");
        private bool active_session {
            get { return Environment.get_variable ("TDE_FULL_SESSION") == "true" &&
                         (Environment.get_variable ("DISPLAY") ?? "") != ""; }
        }

        public TrinityWindowPlacementOperation (string identity, Json.Object specification) {
            base (identity, specification);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            var state = yield base.inspect (cancellable);
            if (state.state == OptionState.MATCHING && active_session &&
                (yield run_process ({ PYTHON, helper, "--status" }, cancellable, true, false)).strip () != "running")
                return new Assessment (OptionState.PARTIAL, "Window positions are configured, but tracking is stopped.");
            return state;
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var script = resources_lookup_data (PAYLOAD, ResourceLookupFlags.NONE);
            var source = ((string) script.get_data ()).substring (0, (int) script.get_size ());
            yield run_process ({ PYTHON, "-c", source, "--migrate-software-centre" }, cancellable);
            yield base.apply (cancellable);
            if (!active_session ||
                (yield run_process ({ PYTHON, helper, "--status" }, cancellable, true, false)).strip () == "running")
                return;

            var watcher = new Subprocess.newv ({ PYTHON, helper }, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
            for (int attempt = 0; attempt < 10; attempt++) {
                Timeout.add (100, () => {
                    apply.callback ();
                    return Source.REMOVE;
                });
                yield;
                if ((yield run_process ({ PYTHON, helper, "--status" }, cancellable, true, false)).strip () == "running")
                    return;
            }
            watcher.force_exit ();
            throw new IOError.FAILED ("Window position tracking did not start.");
        }
    }
}
