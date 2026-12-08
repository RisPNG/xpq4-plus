namespace WinQ4 {
    internal class TrinityControl : Gtk.Socket {
        private const string HELPER = Config.LIBEXEC_DIR + "/winq4-trinity-control";
        private string? mode;
        private bool rtl;
        private Subprocess? process;
        private Cancellable? replies;
        private uint startup_timeout;

        public bool embedded { get; private set; }
        public signal void reply (string line);
        public signal void lost ();

        public TrinityControl (string? mode = null, bool rtl = false) {
            this.mode = mode;
            this.rtl = rtl;
            can_focus = false;
            plug_added.connect (() => {
                if (startup_timeout != 0) {
                    Source.remove (startup_timeout);
                    startup_timeout = 0;
                }
                embedded = true;
            });
            plug_removed.connect (() => {
                if (process != null)
                    disconnect_control ();
                return true;
            });
            destroy.connect (stop);
        }

        public static bool available (Gtk.Widget widget) {
            return Environment.get_variable ("TDE_FULL_SESSION") == "true" &&
                widget.get_display () is Gdk.X11.Display && FileUtils.test (HELPER, FileTest.IS_EXECUTABLE);
        }

        public void start () {
            try {
                ulong id = (ulong) get_id ();
                string[] arguments = { HELPER, id.to_string () };
                var flags = SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDERR_SILENCE;
                if (mode != null) {
                    arguments += mode;
                    if (rtl)
                        arguments += "rtl";
                    flags |= SubprocessFlags.STDOUT_PIPE;
                } else {
                    flags |= SubprocessFlags.STDOUT_SILENCE;
                }
                process = new Subprocess.newv (arguments, flags);
                startup_timeout = Timeout.add_seconds (5, () => {
                    startup_timeout = 0;
                    disconnect_control ();
                    return Source.REMOVE;
                });
                if (mode != null) {
                    replies = new Cancellable ();
                    read_replies.begin (new DataInputStream (process.get_stdout_pipe ()), replies);
                }
            } catch (Error error) {
                disconnect_control ();
            }
        }

        public bool send (string line) {
            if (process == null)
                return false;
            try {
                var input = (PollableOutputStream) process.get_stdin_pipe ();
                if (input.write_nonblocking (line.data, null) == line.length)
                    return true;
            } catch (Error error) {
            }
            disconnect_control ();
            return false;
        }

        private async void read_replies (DataInputStream stream, Cancellable cancellable) {
            try {
                string? line;
                size_t length;
                while ((line = yield stream.read_line_async (Priority.DEFAULT, cancellable, out length)) != null)
                    reply (line);
            } catch (Error error) {
            }
            if (!cancellable.is_cancelled ())
                disconnect_control ();
        }

        private void disconnect_control () {
            stop ();
            lost ();
        }

        private void stop () {
            if (startup_timeout != 0) {
                Source.remove (startup_timeout);
                startup_timeout = 0;
            }
            replies?.cancel ();
            replies = null;
            process?.force_exit ();
            process = null;
            embedded = false;
        }
    }
}
