namespace WinQ4 {
    internal class TrinityScrollbars : Object {
        private unowned Gtk.ScrolledWindow? scroller;
        private Scrollbar? horizontal;
        private Scrollbar? vertical;
        private uint update_idle;

        public TrinityScrollbars (Gtk.Grid pane, Gtk.ScrolledWindow scroller) {
            scroller.vscrollbar_policy = Gtk.PolicyType.ALWAYS;
            if (!TrinityControl.available (pane))
                return;
            this.scroller = scroller;
            if (scroller.hscrollbar_policy == Gtk.PolicyType.AUTOMATIC || scroller.hscrollbar_policy == Gtk.PolicyType.ALWAYS)
                horizontal = embed_scrollbar (pane, scroller, Gtk.Orientation.HORIZONTAL);
            vertical = embed_scrollbar (pane, scroller, Gtk.Orientation.VERTICAL);

            scroller.map.connect (queue_update);
            scroller.destroy.connect (clear);
            queue_update ();
        }

        private Scrollbar embed_scrollbar (Gtk.Grid pane, Gtk.ScrolledWindow scroller, Gtk.Orientation orientation) {
            var scrollbar = new Scrollbar (pane, scroller, orientation);
            scrollbar.adjustment.changed.connect (queue_update);
            scrollbar.adjustment.value_changed.connect (queue_update);
            scrollbar.control.notify["embedded"].connect (update_policy);
            scrollbar.control.lost.connect (restore_gtk_scrollbars);
            return scrollbar;
        }

        private void update_policy () {
            if (scroller == null)
                return;
            if (horizontal != null)
                scroller.hscrollbar_policy = horizontal.control.embedded ? Gtk.PolicyType.EXTERNAL : horizontal.policy;
            if (vertical != null)
                scroller.vscrollbar_policy = vertical.control.embedded ? Gtk.PolicyType.EXTERNAL : vertical.policy;
            queue_update ();
        }

        private void queue_update () {
            if (scroller == null || update_idle != 0)
                return;
            update_idle = Idle.add (() => {
                update_idle = 0;
                update_scrollbars ();
                return Source.REMOVE;
            });
        }

        private void update_scrollbars () {
            if (scroller == null || !scroller.get_mapped ())
                return;
            horizontal?.synchronize ();
            vertical?.synchronize ();
        }

        private void restore_gtk_scrollbars () {
            if (horizontal != null)
                horizontal.control.destroy ();
            if (vertical != null)
                vertical.control.destroy ();
            horizontal = null;
            vertical = null;
            clear ();
        }

        private void clear () {
            scroller = null;
            if (update_idle != 0) {
                Source.remove (update_idle);
                update_idle = 0;
            }
        }

        private class Scrollbar : Object {
            public Gtk.Adjustment adjustment { get; private set; }
            public TrinityControl control { get; private set; }
            public Gtk.PolicyType policy { get; private set; }

            private bool attempted;
            private string? sent_range;
            private int sent_value;

            public Scrollbar (Gtk.Grid pane, Gtk.ScrolledWindow scroller, Gtk.Orientation orientation) {
                bool horizontal = orientation == Gtk.Orientation.HORIZONTAL;
                adjustment = horizontal ? scroller.get_hadjustment () : scroller.get_vadjustment ();
                policy = horizontal ? scroller.hscrollbar_policy : scroller.vscrollbar_policy;
                control = new TrinityControl (horizontal ? "horizontal" : "vertical",
                    !horizontal && scroller.get_direction () == Gtk.TextDirection.RTL);
                control.no_show_all = true;
                pane.attach (control, horizontal ? 0 : 1, horizontal ? 1 : 0, 1, 1);
                control.reply.connect (scroll_to);
            }

            public void synchronize () {
                double maximum = adjustment.upper - adjustment.page_size;
                bool visible = policy == Gtk.PolicyType.ALWAYS || maximum > adjustment.lower;
                if (!control.embedded) {
                    if (!attempted && visible) {
                        attempted = true;
                        control.start ();
                    }
                    return;
                }
                if (!visible) {
                    control.hide ();
                    return;
                }

                int lower = (int) adjustment.lower;
                int upper = int.max (lower, (int) maximum);
                int step = int.max (1, (int) (adjustment.step_increment + 0.5));
                int page = int.max (1, (int) adjustment.page_size);
                int value = (int) (adjustment.value + 0.5);
                string range = "%d %d %d %d".printf (lower, upper, step, page);
                if (range != sent_range || value != sent_value) {
                    if (!control.send ("%s %d\n".printf (range, value)))
                        return;
                    sent_range = range;
                    sent_value = value;
                }
                control.show ();
            }

            private void scroll_to (string line) {
                if (!control.embedded)
                    return;
                int value;
                if (int.try_parse (line, out value)) {
                    sent_value = value;
                    adjustment.value = value;
                }
            }
        }
    }
}
