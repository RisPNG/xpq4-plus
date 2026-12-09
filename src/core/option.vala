namespace WinQ4 {
    public enum OptionState {
        DIFFERENT,
        PARTIAL,
        MATCHING,
        UNAVAILABLE
    }

    public enum PlanAction {
        KEEP,
        APPLY,
        REMOVE
    }

    public enum RemovalState {
        BLOCKED,
        ABSENT,
        AVAILABLE
    }

    public class Assessment : Object {
        public OptionState state { get; construct; }
        public string current { get; construct; }
        public string details { get; construct; }
        public bool dependency_blocked { get; construct; }
        public RemovalState removal_state { get; construct; }
        public string removal_details { get; construct; }

        public Assessment (OptionState state, string current, string details = "", bool dependency_blocked = false,
                           RemovalState removal_state = RemovalState.BLOCKED, string removal_details = "") {
            Object (state: state, current: current, details: details, dependency_blocked: dependency_blocked,
                removal_state: removal_state, removal_details: removal_details);
        }
    }

    internal delegate void CommandOutput (string text);

    public abstract class Operation : Object {
        internal AdministratorSession? administrator { get; set; }
        public signal void output (string text);
        public abstract async Assessment inspect (Cancellable? cancellable) throws Error;
        public abstract async void apply (Cancellable? cancellable) throws Error;
        public virtual bool supports_removal { get { return false; } }

        public virtual async void remove (Cancellable? cancellable) throws Error {
            throw new IOError.NOT_SUPPORTED ("This option cannot be removed.");
        }

        protected static bool account_program_available (string program) {
            return Environment.find_program_in_path (program) != null ||
                Environment.find_program_in_path (Path.build_filename (Environment.get_home_dir (), ".local", "bin", program)) != null;
        }

        protected async string run_administrator (string action, string id, Cancellable? cancellable) throws Error {
            if (administrator != null)
                return yield administrator.request (action, id, cancellable);
            if (action == "remove") {
                var session = new AdministratorSession ({ "remove:" + id });
                session.output.connect ((text) => output (text));
                try {
                    return yield session.request (action, id, cancellable);
                } finally {
                    yield session.close ();
                }
            }
            if (Environment.find_program_in_path ("pkexec") == null)
                throw new IOError.NOT_SUPPORTED ("polkit's pkexec command is not available.");
            string[] arguments = action == "inspect" ?
                new string[] { "pkexec", "--disable-internal-agent", Config.HELPER_PATH, "--inspect", id } :
                new string[] { "pkexec", Config.HELPER_PATH, "--apply", id };
            return yield run_process (arguments, cancellable, true, action == "apply");
        }

        protected async string run_process (string[] argv, Cancellable? cancellable, bool require_success = true, bool report_output = true) throws Error {
            var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            string standard_output = "";
            string standard_error = "";
            Error? stream_error = null;
            uint remaining = 2;
            bool waiting = false;
            capture_process_output.begin (process.get_stdout_pipe (), (line) => {
                if (report_output)
                    output (line);
            }, cancellable, (object, result) => {
                try {
                    standard_output = capture_process_output.end (result);
                } catch (Error error) {
                    stream_error = error;
                    process.force_exit ();
                }
                remaining--;
                if (waiting && remaining == 0)
                    run_process.callback ();
            });
            capture_process_output.begin (process.get_stderr_pipe (), (line) => {
                if (report_output)
                    output (line);
            }, cancellable, (object, result) => {
                try {
                    standard_error = capture_process_output.end (result);
                } catch (Error error) {
                    stream_error = error;
                    process.force_exit ();
                }
                remaining--;
                if (waiting && remaining == 0)
                    run_process.callback ();
            });
            if (remaining > 0) {
                waiting = true;
                yield;
            }
            yield process.wait_async (null);
            if (stream_error != null)
                throw stream_error;
            if (require_success && !process.get_successful ()) {
                var diagnostic = standard_error.strip () != "" ? standard_error.strip () :
                    standard_output.strip () != "" ? standard_output.strip () : "No diagnostic output";
                throw new IOError.FAILED ("%s failed: %s", argv[0], diagnostic);
            }
            return standard_output;
        }

        internal static async string capture_process_output (InputStream stream, owned CommandOutput report, Cancellable? cancellable) throws Error {
            var captured = new StringBuilder ();
            var pending = new StringBuilder ();
            while (true) {
                var bytes = yield stream.read_bytes_async (8192, Priority.DEFAULT, cancellable);
                if (bytes.get_size () == 0)
                    break;
                captured.append_len ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
                if (captured.len > 65536)
                    captured.erase (0, (ssize_t) captured.len - 65536);
                pending.append_len ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
                int newline;
                while ((newline = pending.str.index_of_char ('\n')) >= 0) {
                    var line = pending.str.substring (0, newline).make_valid ().chomp ();
                    if (line != "")
                        report (line);
                    pending.erase (0, newline + 1);
                }
                if (pending.len >= 8192) {
                    report (pending.str.make_valid ((ssize_t) pending.len));
                    pending.truncate (0);
                }
            }
            if (pending.len > 0)
                report (pending.str.make_valid ((ssize_t) pending.len).chomp ());
            return captured.str.make_valid ((ssize_t) captured.len);
        }
    }

    public class Option : Object {
        public string id { get; private set; }
        public string title { get; private set; }
        public string description { get; private set; }
        public string category { get; private set; }
        public string scope { get; private set; }
        public string risk { get; private set; }
        public string current { get; private set; default = "Checking availability…"; }
        public string desired { get; private set; }
        public string details { get; private set; }
        public bool requires_admin { get; private set; }
        public string[] dependencies { get; private set; }
        public PlanAction action { get; set; default = PlanAction.KEEP; }
        public OptionState state { get; private set; default = OptionState.UNAVAILABLE; }
        public bool blocked_by_dependencies { get; private set; default = false; }
        public bool is_install { get; private set; }
        public string feature_name {
            owned get { return is_install && title.has_prefix ("Install ") ? title.substring (8) : title; }
        }
        public bool supports_removal { get { return operation.supports_removal; } }
        public bool can_remove { get { return supports_removal && removal_state == RemovalState.AVAILABLE; } }
        public bool can_apply { get { return state == OptionState.DIFFERENT || state == OptionState.PARTIAL; } }
        public string removal_details { get; private set; default = ""; }
        public signal void output (string text);

        internal Operation operation { get; private set; }
        internal RemovalState removal_state { get; private set; }
        private string explanation;

        public Option (Json.Object definition) throws Error {
            id = definition.get_string_member ("id");
            title = definition.get_string_member ("title");
            description = definition.get_string_member ("description");
            category = definition.get_string_member ("category");
            scope = definition.get_string_member ("scope");
            risk = definition.get_string_member ("risk");
            desired = definition.get_string_member ("desired");
            explanation = definition.get_string_member ("details");
            details = explanation;
            requires_admin = definition.get_boolean_member ("requires_admin");
            string[] requirements = {};
            foreach (var item in definition.get_array_member ("dependencies").get_elements ())
                requirements += item.get_string ();
            dependencies = requirements;

            var specification = definition.get_object_member ("operation");
            var kind = specification.get_string_member ("kind");
            is_install = kind == "apt" || kind == "flatpak" || title.has_prefix ("Install ");
            switch (kind) {
                case "settings":
                    operation = new SettingsOperation (specification);
                    break;
                case "xpq4-preset":
                    operation = new Xpq4PresetOperation ();
                    break;
                case "xpq4-panel-cleanup":
                    operation = new Xpq4PanelCleanupOperation ();
                    break;
                case "trinity-progress-theme":
                    operation = new TrinityProgressThemeOperation ();
                    break;
                case "trinity-super-menu":
                    operation = new TrinitySuperMenuOperation ();
                    break;
                case "trinity-shortcut":
                    operation = new TrinityShortcutOperation (specification);
                    break;
                case "trinity-clipboard":
                    operation = new TrinityClipboardOperation ();
                    break;
                case "trinity-smile":
                    operation = new TrinitySmileOperation (id, specification);
                    break;
                case "trinity-window-drag":
                    operation = new TrinityWindowDragOperation ();
                    break;
                case "trinity-window-placement":
                    operation = new TrinityWindowPlacementOperation (id, specification);
                    break;
                case "trinity-battery-panel":
                    operation = new TrinityBatteryPanelOperation ();
                    break;
                case "trinity-status-notifier":
                    operation = new TrinityStatusNotifierOperation (id, specification);
                    break;
                case "trinity-desktop-icons":
                    operation = new TrinityDesktopIconsOperation ();
                    break;
                case "menu-duplicates":
                    operation = new MenuDuplicatesOperation ();
                    break;
                case "configuration":
                    operation = new ConfigurationOperation (id, specification);
                    break;
                case "apt":
                case "flatpak":
                case "system":
                    operation = new PackageOperation (id, specification);
                    break;
                case "upstream":
                    operation = new UpstreamOperation (id, specification);
                    break;
                default:
                    throw new IOError.INVALID_DATA ("Unknown operation for %s", id);
            }
            Signal.connect_object (operation, "output", (Callback) relay_output, this, ConnectFlags.SWAPPED);
        }

        private static void relay_output (Option option, string text) {
            option.output (text);
        }

        public async void detect (Cancellable? cancellable = null) throws Error {
            Assessment observed;
            try {
                observed = yield operation.inspect (cancellable);
            } catch (IOError.CANCELLED error) {
                throw error;
            } catch (Error error) {
                if (operation.administrator != null)
                    throw error;
                observed = new Assessment (OptionState.UNAVAILABLE, error.message);
            }
            state = observed.state;
            current = observed.current;
            details = explanation + (observed.details == "" ? "" : "\n\n" + observed.details);
            blocked_by_dependencies = observed.dependency_blocked && dependencies.length > 0;
            removal_state = observed.removal_state;
            removal_details = observed.removal_details;
            if (state == OptionState.UNAVAILABLE && blocked_by_dependencies)
                state = OptionState.PARTIAL;
            if ((action == PlanAction.APPLY && state == OptionState.MATCHING) ||
                (action == PlanAction.REMOVE && removal_state == RemovalState.ABSENT))
                action = PlanAction.KEEP;
        }

        public async void perform (PlanAction requested, Cancellable? cancellable = null) throws Error {
            if (requested == PlanAction.KEEP)
                return;
            output (_("Checking %s").printf (feature_name));
            yield detect (cancellable);
            if (requested == PlanAction.REMOVE) {
                if (supports_removal && removal_state == RemovalState.ABSENT) {
                    output (_("Already absent from the managed installation: %s").printf (feature_name));
                    return;
                }
                if (!can_remove)
                    throw new IOError.NOT_SUPPORTED ("%s: %s", title, removal_details != "" ?
                        removal_details : "Removal is unavailable.");
                output (_("Removing %s").printf (feature_name));
                yield operation.remove (cancellable);
                output (_("Verifying removal of %s").printf (feature_name));
                yield detect (cancellable);
                if (removal_state != RemovalState.ABSENT)
                    throw new IOError.FAILED ("%s is still present in the managed installation.", title);
                return;
            }
            if (state == OptionState.UNAVAILABLE)
                throw new IOError.NOT_SUPPORTED ("%s: %s", title, current);
            if (state == OptionState.MATCHING) {
                output (_("Already matches: %s").printf (feature_name));
                return;
            }
            output (is_install ? _("Installing %s").printf (feature_name) : _("Applying %s").printf (feature_name));
            yield operation.apply (cancellable);
            output (_("Verifying %s").printf (feature_name));
            yield detect (cancellable);
            if (state != OptionState.MATCHING)
                throw new IOError.FAILED ("%s did not reach its desired state: %s", title, current);
        }
    }
}
