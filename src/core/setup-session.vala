namespace WinQ4 {
    public class AdministratorSession : Object {
        private string[] approved_changes;
        private Subprocess? process;
        private DataInputStream? replies;
        private string diagnostic = "";
        private bool diagnostics_finished;
        private SourceFunc? diagnostics_drained;
        private bool closed;

        public signal void output (string text);

        public AdministratorSession (string[] approved_changes) {
            this.approved_changes = approved_changes;
        }

        public async string request (string action, string id, Cancellable? cancellable = null) throws Error {
            if (closed)
                throw new IOError.CLOSED ("The administrator session has ended.");
            if (process == null) {
                if (Environment.find_program_in_path ("pkexec") == null)
                    throw new IOError.NOT_SUPPORTED ("polkit's pkexec command is not available.");
                string[] arguments = { "pkexec", Config.HELPER_PATH, "--apply", "--session" };
                foreach (var change in approved_changes)
                    arguments += change;
                process = new Subprocess.newv (arguments,
                    SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
                replies = new DataInputStream (process.get_stdout_pipe ());
                Operation.capture_process_output.begin (process.get_stderr_pipe (), (line) => output (line),
                    null, (object, result) => {
                    try {
                        diagnostic = Operation.capture_process_output.end (result).strip ();
                    } catch (Error error) {
                        diagnostic = error.message;
                    }
                    diagnostics_finished = true;
                    if (diagnostics_drained != null)
                        diagnostics_drained ();
                });
                yield read_reply (cancellable);
            }

            var instruction = "%s %s\n".printf (action, id);
            size_t written;
            yield process.get_stdin_pipe ().write_all_async (instruction.data, Priority.DEFAULT, cancellable, out written);
            var reply = yield read_reply (cancellable);
            var result = reply.get_member ("result");
            return result != null ? Json.to_string (result, false) : "";
        }

        private async Json.Object read_reply (Cancellable? cancellable) throws Error {
            size_t length;
            var line = yield replies.read_line_async (Priority.DEFAULT, cancellable, out length);
            if (line == null) {
                yield close ();
                if (process.get_if_exited () && process.get_exit_status () == 126)
                    throw new IOError.CANCELLED ("Administrator authorization was canceled.");
                throw new IOError.FAILED ("%s", diagnostic != "" ? diagnostic : "The administrator helper closed unexpectedly.");
            }

            var parser = new Json.Parser ();
            parser.load_from_data (line, (ssize_t) length);
            var node = parser.get_root ();
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT)
                throw new IOError.INVALID_DATA ("The administrator helper returned an invalid reply.");
            var reply = node.get_object ();
            var ok = reply.get_member ("ok");
            if (ok == null || ok.get_value_type () != typeof (bool))
                throw new IOError.INVALID_DATA ("The administrator helper returned an invalid status.");
            if (!ok.get_boolean ())
                throw new IOError.FAILED ("%s", reply.get_string_member_with_default ("error", "The administrator change failed."));
            return reply;
        }

        public async void close () {
            if (closed)
                return;
            closed = true;
            if (process == null)
                return;
            try {
                yield process.get_stdin_pipe ().close_async (Priority.DEFAULT, null);
                yield process.wait_async (null);
            } catch (Error error) {
                warning ("Could not close the administrator helper: %s", error.message);
            }
            if (!diagnostics_finished) {
                diagnostics_drained = close.callback;
                yield;
                diagnostics_drained = null;
            }
        }
    }

    public class SetupSession : Object {
        public bool running { get; private set; }
        public bool stop_requested { get; set; }

        public signal void progress (PlanStep step, string text);
        public signal void administrator_output (string text);
        public signal void completed (PlanStep step, bool success, string text);

        public async void execute (ChangePlan plan) throws Error {
            if (running) {
                throw new SetupError.BUSY ("A setup session is already running.");
            }
            running = true;
            stop_requested = false;
            string[] administrator_changes = {};
            for (uint i = 0; i < plan.steps.get_n_items (); i++) {
                var step = (PlanStep) plan.steps.get_item (i);
                if (step.option.requires_admin)
                    administrator_changes += step.action == PlanAction.REMOVE ? "remove:" + step.option.id : step.option.id;
            }
            var administrator = new AdministratorSession (administrator_changes);
            administrator.output.connect ((text) => administrator_output (text));
            try {
                for (uint i = 0; i < plan.steps.get_n_items (); i++) {
                    if (stop_requested) {
                        break;
                    }
                    var step = (PlanStep) plan.steps.get_item (i);
                    var option = step.option;
                    bool removing = step.action == PlanAction.REMOVE;
                    ulong output_handler = option.output.connect ((text) => progress (step, text));
                    option.operation.administrator = option.requires_admin ? administrator : null;
                    try {
                        yield option.perform (step.action);
                        if (option.action == step.action)
                            option.action = PlanAction.KEEP;
                        completed (step, true, removing ? _("Removed and verified.") : _("Applied and verified."));
                    } catch (Error error) {
                        completed (step, false, error.message);
                        throw error;
                    } finally {
                        option.disconnect (output_handler);
                        option.operation.administrator = null;
                    }
                }
            } finally {
                yield administrator.close ();
                running = false;
            }
        }
    }
}
