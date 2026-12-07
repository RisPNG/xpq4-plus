namespace WinQ4 {
    [GtkTemplate (ui = "/com/rispeng/WinQ4/ui/review-page.ui")]
    public class ReviewPage : Gtk.Box {
        [GtkChild] private unowned Gtk.Label heading;
        [GtkChild] private unowned Gtk.Label summary_label;
        [GtkChild] private unowned Gtk.Label approval_label;
        [GtkChild] private unowned Gtk.Box changes_group;
        [GtkChild] private unowned Gtk.Frame results_frame;
        [GtkChild] private unowned Gtk.Box results_group;
        [GtkChild] private unowned Gtk.ScrolledWindow results_scroller;
        [GtkChild] private unowned Gtk.ScrolledWindow scroller;
        [GtkChild] private unowned Gtk.Box progress_box;
        [GtkChild] private unowned Gtk.Label current_label;
        [GtkChild] private unowned Gtk.Label progress_label;
        [GtkChild] private unowned Gtk.Stack progress_display;
        [GtkChild] private unowned Gtk.ProgressBar progress_bar;
        [GtkChild] private unowned Gtk.Label stop_label;
        [GtkChild] private unowned Gtk.ScrolledWindow output_scroller;
        [GtkChild] private unowned Gtk.TextView output_view;
        [GtkChild] private unowned Gtk.Button back_button;
        [GtkChild] private unowned Gtk.Button retry_button;
        [GtkChild] private unowned Gtk.Button stop_button;
        [GtkChild] private unowned Gtk.Button apply_button;
        [GtkChild] private unowned Gtk.Button close_button;

        public Catalogue catalogue { get; construct; }
        public bool running { get { return session.running; } }
        public signal void back_requested ();
        public signal void close_requested ();
        public signal void finished ();

        private SetupSession session;
        private ChangePlan? plan;
        private HashTable<string, Gtk.Label> result_rows =
            new HashTable<string, Gtk.Label> (str_hash, str_equal);
        private HashTable<string, bool> finished_options =
            new HashTable<string, bool> (str_hash, str_equal);
        private uint completed_count;
        private uint failure_count;
        private bool has_started;
        private double output_scroll_end;
        private uint output_scroll_idle;
        private Gtk.Socket? trinity_socket;
        private Subprocess? trinity_progress;
        private uint trinity_progress_timeout;

        public ReviewPage (Catalogue catalogue) {
            Object (catalogue: catalogue);
            session = new SetupSession ();
            output_view.get_accessible ().set_name (_("Operation output"));
            output_scroller.get_vadjustment ().changed.connect (() => {
                var scrollbar = output_scroller.get_vadjustment ();
                follow_output ();
                output_scroll_end = scrollbar.upper - scrollbar.page_size;
            });
            destroy.connect (() => {
                close_trinity_progress ();
                if (output_scroll_idle != 0)
                    Source.remove (output_scroll_idle);
            });
            back_button.clicked.connect (() => {
                close_trinity_progress ();
                back_requested ();
            });
            apply_button.clicked.connect (() => apply_plan.begin ());
            stop_button.clicked.connect (() => request_stop ());
            close_button.clicked.connect (() => close_requested ());
            map.connect (() => {
                if (apply_button.visible && apply_button.sensitive)
                    apply_button.grab_default ();
            });
            retry_button.clicked.connect (() => {
                try {
                    review_plan (new ChangePlan (this.catalogue));
                } catch (Error error) {
                    summary_label.label = error.message;
                }
            });
            session.notify["running"].connect (() => notify_property ("running"));
            session.progress.connect ((step, text) => {
                current_label.label = step.title;
                result_rows.lookup (step.option.id).label = _("In progress");
                record_output (text);
            });
            session.administrator_output.connect ((text) => record_output (text));
            session.completed.connect ((step, success, text) => {
                completed_count++;
                finished_options.insert (step.option.id, true);
                if (!success)
                    failure_count++;
                result_rows.lookup (step.option.id).label = text;
                update_progress ();
                if (success)
                    record_output (text);
            });
        }

        public void review_plan (ChangePlan next_plan) {
            if (running)
                return;
            close_trinity_progress ();
            plan = next_plan;
            has_started = false;
            completed_count = 0;
            failure_count = 0;
            foreach (var row in changes_group.get_children ())
                changes_group.remove (row);
            foreach (var row in results_group.get_children ())
                results_group.remove (row);
            result_rows.remove_all ();
            finished_options.remove_all ();
            output_scroll_end = 0;
            output_scroller.get_vadjustment ().value = 0;
            output_view.buffer.text = "";
            heading.label = _("Review changes");
            summary_label.label = plan.summary;
            approval_label.visible = plan.requires_admin;
            scroller.visible = true;
            results_frame.visible = false;
            progress_box.visible = false;
            stop_label.visible = false;
            update_progress ();
            back_button.sensitive = true;
            retry_button.visible = false;
            stop_button.visible = false;
            apply_button.visible = true;
            apply_button.sensitive = plan.steps.get_n_items () > 0;
            close_button.label = _("_Cancel");
            close_button.visible = true;
            if (get_mapped () && apply_button.sensitive)
                apply_button.grab_default ();
            scroller.get_vadjustment ().value = 0;
            for (uint i = 0; i < plan.steps.get_n_items (); i++) {
                var step = (PlanStep) plan.steps.get_item (i);
                var option = step.option;
                var row = new Gtk.Expander (null);
                var title = new Gtk.Label (step.title);
                title.xalign = 0;
                title.wrap = true;
                title.wrap_mode = Pango.WrapMode.WORD_CHAR;
                row.label_widget = title;
                string scope = option.requires_admin
                    ? _("%s · Administrator approval").printf (option.scope) : option.scope;
                if (step.prerequisite)
                    scope = _("Required dependency (%s)").printf (scope);
                row.expanded = true;
                var details = new Gtk.Label (step.action == PlanAction.REMOVE
                    ? "%s\n\n%s".printf (scope, step.removal_details)
                    : _("%s\nDesired: %s\n\n%s\n\n%s").printf (scope, option.desired, option.details, option.risk));
                details.xalign = 0;
                details.wrap = true;
                details.wrap_mode = Pango.WrapMode.WORD_CHAR;
                details.selectable = true;
                details.margin_start = 16;
                details.margin_end = 8;
                details.margin_bottom = 8;
                row.add (details);
                changes_group.pack_start (row, false, true);
                row.show_all ();
            }
        }

        public void request_stop () {
            session.stop_requested = true;
            stop_label.visible = true;
            stop_button.sensitive = false;
        }

        private async void apply_plan () {
            if (plan == null || running || has_started)
                return;
            has_started = true;
            scroller.visible = false;
            progress_box.visible = true;
            open_trinity_progress ();
            approval_label.visible = false;
            heading.label = _("Applying changes");
            summary_label.label = _("Please wait while WinQ4 applies your changes.");
            current_label.label = _("Preparing setup…");
            var window = get_toplevel () as Gtk.Window;
            if (window != null)
                window.set_default (null);
            back_button.sensitive = false;
            apply_button.visible = false;
            close_button.visible = false;
            stop_button.visible = true;
            stop_button.sensitive = true;
            for (uint i = 0; i < plan.steps.get_n_items (); i++) {
                var step = (PlanStep) plan.steps.get_item (i);
                var row = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                var title = new Gtk.Label (step.title);
                title.xalign = 0;
                title.wrap = true;
                title.wrap_mode = Pango.WrapMode.WORD_CHAR;
                row.pack_start (title, false, true);
                var result = new Gtk.Label (_("Waiting"));
                result.xalign = 0;
                result.wrap = true;
                result.wrap_mode = Pango.WrapMode.WORD_CHAR;
                result.selectable = true;
                result.margin_start = 8;
                row.pack_start (result, false, true);
                results_group.pack_start (row, false, true);
                row.show_all ();
                result_rows.insert (step.option.id, result);
            }
            try {
                yield session.execute (plan);
                if (session.stop_requested && completed_count < plan.steps.get_n_items ()) {
                    heading.label = _("Stopped");
                    summary_label.label = _("The current change finished. Remaining changes are still selected.");
                } else if (failure_count > 0) {
                    heading.label = _("Some changes need attention");
                    summary_label.label = _("Successful changes were verified. Review the remaining choices to try again.");
                } else {
                    heading.label = _("Changes complete");
                    summary_label.label = _("WinQ4 completed and verified every change in this plan.");
                }
            } catch (Error error) {
                heading.label = failure_count > 0
                    ? _("Some changes need attention") : _("Could not apply changes");
                summary_label.label = error.message;
                record_output (error.message);
            }
            for (uint i = 0; i < plan.steps.get_n_items (); i++) {
                var step = (PlanStep) plan.steps.get_item (i);
                if (!finished_options.contains (step.option.id))
                    result_rows.lookup (step.option.id).label = _("Not run");
            }
            results_frame.visible = true;
            results_scroller.get_vadjustment ().value = 0;
            current_label.label = _("%u changes finished; %u failed.").printf (
                completed_count, failure_count);
            back_button.sensitive = true;
            stop_button.visible = false;
            stop_label.visible = false;
            uint remaining = 0;
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                if (option.action != PlanAction.KEEP)
                    remaining++;
            }
            retry_button.visible = remaining > 0;
            close_button.label = _("_Finish");
            close_button.visible = true;
            if (get_mapped ())
                close_button.grab_default ();
            finished ();
        }

        private void open_trinity_progress () {
            if (Environment.get_variable ("TDE_FULL_SESSION") != "true" ||
                !(get_display () is Gdk.X11.Display) || !progress_display.get_mapped ())
                return;
            string executable = Path.build_filename (Config.LIBEXEC_DIR, "winq4-trinity-progress");
            if (!FileUtils.test (executable, FileTest.IS_EXECUTABLE))
                return;

            var socket = new Gtk.Socket ();
            trinity_socket = socket;
            socket.can_focus = false;
            socket.plug_added.connect (() => {
                if (trinity_progress_timeout != 0) {
                    Source.remove (trinity_progress_timeout);
                    trinity_progress_timeout = 0;
                }
                if (trinity_socket != null)
                    progress_display.visible_child = trinity_socket;
            });
            socket.plug_removed.connect (() => {
                trinity_socket = null;
                progress_display.visible_child = progress_bar;
                close_trinity_progress ();
                return false;
            });
            progress_display.add (socket);
            socket.show ();
            try {
                ulong id = (ulong) socket.get_id ();
                trinity_progress = new Subprocess.newv ({ executable, id.to_string () },
                    SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                trinity_progress_timeout = Timeout.add_seconds (5, () => {
                    trinity_progress_timeout = 0;
                    close_trinity_progress ();
                    return Source.REMOVE;
                });
            } catch (Error error) {
                close_trinity_progress ();
            }
        }

        private void close_trinity_progress () {
            if (trinity_progress_timeout != 0) {
                Source.remove (trinity_progress_timeout);
                trinity_progress_timeout = 0;
            }
            trinity_progress?.force_exit ();
            trinity_progress = null;
            var socket = trinity_socket;
            trinity_socket = null;
            if (socket != null) {
                progress_display.visible_child = progress_bar;
                socket.destroy ();
            }
        }

        private void update_progress () {
            uint total = plan.steps.get_n_items ();
            progress_bar.fraction = total == 0 ? 0 : (double) completed_count / total;
            progress_label.label = _("%u of %u finished").printf (completed_count, total);
            if (trinity_progress == null || total == 0)
                return;

            var input = (PollableOutputStream) trinity_progress.get_stdin_pipe ();
            string percentage = "%u\n".printf (100 * completed_count / total);
            try {
                input.write_nonblocking (percentage.data, null);
            } catch (Error error) {
                close_trinity_progress ();
            }
        }

        private void record_output (string text) {
            follow_output ();
            var buffer = output_view.buffer;
            Gtk.TextIter end;
            buffer.get_end_iter (out end);
            buffer.insert (ref end, text.has_suffix ("\n") ? text : text + "\n", -1);
            if (buffer.get_char_count () > 200000) {
                Gtk.TextIter start;
                Gtk.TextIter cutoff;
                buffer.get_start_iter (out start);
                buffer.get_iter_at_offset (out cutoff, buffer.get_char_count () - 200000);
                buffer.delete (ref start, ref cutoff);
            }
        }

        private void follow_output () {
            if (output_scroll_idle != 0 || output_scroller.get_vadjustment ().value < output_scroll_end - 1)
                return;
            output_scroll_idle = Idle.add (() => {
                output_scroll_idle = 0;
                var scrollbar = output_scroller.get_vadjustment ();
                scrollbar.value = scrollbar.upper - scrollbar.page_size;
                return Source.REMOVE;
            });
        }
    }
}
