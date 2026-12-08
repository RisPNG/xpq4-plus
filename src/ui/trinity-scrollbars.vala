namespace WinQ4 {
    internal class TrinityScrollbars : Object {
        private unowned Gtk.ScrolledWindow? scroller;
        private Scrollbar? horizontal;
        private Scrollbar? vertical;
        private uint update_idle;

        public TrinityScrollbars (Gtk.Grid pane, Gtk.ScrolledWindow scroller) {
            if (!TrinityControl.available (pane))
                return;
            this.scroller = scroller;
            if (scroller.hscrollbar_policy == Gtk.PolicyType.AUTOMATIC)
                horizontal = embed_scrollbar (pane, scroller, Gtk.Orientation.HORIZONTAL);
            if (scroller.vscrollbar_policy == Gtk.PolicyType.AUTOMATIC)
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
                scroller.hscrollbar_policy = horizontal.control.embedded ? Gtk.PolicyType.EXTERNAL : Gtk.PolicyType.AUTOMATIC;
            if (vertical != null)
                scroller.vscrollbar_policy = vertical.control.embedded ? Gtk.PolicyType.EXTERNAL : Gtk.PolicyType.AUTOMATIC;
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
            if (horizontal != null && vertical != null && horizontal.control.visible && vertical.control.visible &&
                horizontal.adjustment.upper - horizontal.adjustment.lower <=
                    horizontal.adjustment.page_size + vertical.control.get_allocated_width () &&
                vertical.adjustment.upper - vertical.adjustment.lower <=
                    vertical.adjustment.page_size + horizontal.control.get_allocated_height ()) {
                horizontal.control.hide ();
                vertical.control.hide ();
                return;
            }
            if (horizontal == null && vertical != null && vertical.control.visible && scroller.get_child () is Gtk.Viewport) {
                var viewport = (Gtk.Viewport) scroller.get_child ();
                int width = (int) scroller.get_hadjustment ().page_size + vertical.control.get_allocated_width ();
                int minimum_height, natural_height;
                viewport.get_preferred_height_for_width (width, out minimum_height, out natural_height);
                int height = viewport.vscroll_policy == Gtk.ScrollablePolicy.MINIMUM ? minimum_height : natural_height;
                if (height <= vertical.adjustment.page_size) {
                    vertical.control.hide ();
                    return;
                }
            }
            horizontal?.synchronize ();
            vertical?.synchronize ();
        }

        private void restore_gtk_scrollbars () {
            horizontal?.control.destroy ();
            vertical?.control.destroy ();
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

            private bool attempted;
            private string? sent_range;
            private int sent_value;

            public Scrollbar (Gtk.Grid pane, Gtk.ScrolledWindow scroller, Gtk.Orientation orientation) {
                bool horizontal = orientation == Gtk.Orientation.HORIZONTAL;
                adjustment = horizontal ? scroller.get_hadjustment () : scroller.get_vadjustment ();
                control = new TrinityControl (horizontal ? "horizontal" : "vertical",
                    !horizontal && scroller.get_direction () == Gtk.TextDirection.RTL);
                control.no_show_all = true;
                pane.attach (control, horizontal ? 0 : 1, horizontal ? 1 : 0, 1, 1);
                control.reply.connect (scroll_to);
            }

            public void synchronize () {
                double maximum = adjustment.upper - adjustment.page_size;
                if (!control.embedded) {
                    if (!attempted && maximum > adjustment.lower) {
                        attempted = true;
                        control.start ();
                    }
                    return;
                }
                if (maximum <= adjustment.lower) {
                    control.hide ();
                    return;
                }

                int lower = (int) adjustment.lower;
                int upper = (int) maximum;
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
