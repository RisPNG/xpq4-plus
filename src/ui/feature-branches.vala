namespace WinQ4 {
    internal class FeatureBranches : Object {
        private const int INDENT = 15;
        private const int GUTTER_WIDTH = 16;
        private const int EXPANDER_SIZE = 9;

        private unowned Gtk.TreeView tree;
        private unowned Gtk.TreeViewColumn column;

        public FeatureBranches (Gtk.TreeView tree, Gtk.TreeViewColumn column) {
            this.tree = tree;
            this.column = column;
            tree.show_expanders = false;
            tree.enable_tree_lines = false;
            tree.level_indentation = INDENT;

            var gutter = new Gtk.CellRendererText ();
            gutter.set_fixed_size (GUTTER_WIDTH, 1);
            column.pack_start (gutter, false);
            column.reorder (gutter, 0);

            tree.draw.connect_after (draw_branches);
            tree.button_press_event.connect (toggle_branch);
        }

        public Gdk.Rectangle action_area (Gtk.TreePath path) {
            Gdk.Rectangle area;
            tree.get_cell_area (path, column, out area);
            int inset = GUTTER_WIDTH + column.spacing;
            if (tree.get_direction () != Gtk.TextDirection.RTL)
                area.x += inset;
            area.width -= inset;
            return area;
        }

        private Gdk.Rectangle expander_area (Gtk.TreePath path) {
            Gdk.Rectangle cell;
            Gdk.Rectangle row;
            tree.get_cell_area (path, column, out cell);
            tree.get_background_area (path, null, out row);
            int gutter_x = tree.get_direction () == Gtk.TextDirection.RTL
                ? cell.x + cell.width - GUTTER_WIDTH : cell.x;
            return { gutter_x + (GUTTER_WIDTH - EXPANDER_SIZE) / 2,
                row.y + (row.height - EXPANDER_SIZE) / 2, EXPANDER_SIZE, EXPANDER_SIZE };
        }

        private bool toggle_branch (Gdk.EventButton event) {
            if (event.button != Gdk.BUTTON_PRIMARY || event.type != Gdk.EventType.BUTTON_PRESS ||
                event.window != tree.get_bin_window ())
                return false;
            Gtk.TreePath? path;
            if (!tree.get_path_at_pos ((int) event.x, (int) event.y, out path, null, null, null) || path == null)
                return false;
            Gtk.TreeIter iter;
            if (!tree.model.get_iter (out iter, path) || !tree.model.iter_has_child (iter))
                return false;

            var area = expander_area (path);
            if (event.x < area.x - 1 || event.x >= area.x + area.width + 1 ||
                event.y < area.y - 1 || event.y >= area.y + area.height + 1)
                return false;

            if (tree.is_row_expanded (path))
                tree.collapse_row (path);
            else
                tree.expand_row (path, false);
            tree.grab_focus ();
            return true;
        }

        private bool draw_branches (Cairo.Context cr) {
            var bin = tree.get_bin_window ();
            if (bin == null || !Gtk.cairo_should_draw_window (cr, bin))
                return false;
            Gtk.TreePath first;
            Gtk.TreePath last;
            if (!tree.get_visible_range (out first, out last))
                return false;

            var context = tree.get_style_context ();
            var foreground = context.get_color (Gtk.StateFlags.NORMAL);
            Gdk.RGBA selected_foreground;
            if (!context.lookup_color ("theme_selected_fg_color", out selected_foreground))
                selected_foreground = context.get_color (Gtk.StateFlags.SELECTED);
            Gdk.RGBA surface;
            bool has_surface = context.lookup_color ("theme_base_color", out surface) ||
                context.lookup_color ("theme_bg_color", out surface);

            int direction = tree.get_direction () == Gtk.TextDirection.RTL ? -1 : 1;
            cr.save ();
            Gtk.cairo_transform_to_window (cr, tree, bin);
            cr.set_line_width (1.0);
            double[] dots = { 1.0, 1.0 };
            double[] solid = {};

            tree.model.foreach ((model, path, iter) => {
                if (path.compare (first) < 0)
                    return false;
                if (path.compare (last) > 0)
                    return true;
                Gdk.Rectangle row;
                tree.get_background_area (path, null, out row);
                if (row.height <= 0)
                    return false;

                var area = expander_area (path);
                double x = area.x + area.width / 2.0;
                double y = area.y + area.height / 2.0;
                int step = direction * INDENT;
                bool expanded = tree.is_row_expanded (path);
                var color = tree.get_selection ().iter_is_selected (iter) ? selected_foreground : foreground;
                cr.set_source_rgba (color.red, color.green, color.blue, color.alpha * 0.65);
                cr.set_dash (dots, row.y & 1);

                if (path.get_depth () > 1) {
                    var following = iter;
                    cr.move_to (x - step, row.y);
                    cr.line_to (x - step, model.iter_next (ref following) ? row.y + row.height : y);
                    cr.move_to (x - step - 0.5, y);
                    cr.line_to (x + direction * (GUTTER_WIDTH / 2) - 0.5, y);

                    var ancestor = path.copy ();
                    ancestor.up ();
                    int rail = 2;
                    while (ancestor.get_depth () > 1) {
                        Gtk.TreeIter parent;
                        if (model.get_iter (out parent, ancestor) && model.iter_next (ref parent)) {
                            cr.move_to (x - rail * step, row.y);
                            cr.line_to (x - rail * step, row.y + row.height);
                        }
                        ancestor.up ();
                        rail++;
                    }
                }
                if (expanded) {
                    cr.move_to (x, y);
                    cr.line_to (x, row.y + row.height);
                }
                cr.stroke ();

                if (model.iter_has_child (iter)) {
                    cr.set_dash (solid, 0);
                    if (has_surface) {
                        cr.set_source_rgba (surface.red, surface.green, surface.blue, surface.alpha);
                        cr.rectangle (area.x, area.y, area.width, area.height);
                        cr.fill ();
                    } else {
                        context.render_background (cr, area.x, area.y, area.width, area.height);
                    }
                    cr.rectangle (area.x + 0.5, area.y + 0.5, area.width - 1, area.height - 1);
                    cr.set_source_rgba (foreground.red, foreground.green, foreground.blue, foreground.alpha * 0.55);
                    cr.stroke ();
                    cr.set_source_rgba (foreground.red, foreground.green, foreground.blue, foreground.alpha);
                    cr.move_to (x - 2.5, y);
                    cr.line_to (x + 2.5, y);
                    if (!expanded) {
                        cr.move_to (x, y - 2.5);
                        cr.line_to (x, y + 2.5);
                    }
                    cr.stroke ();
                }
                return false;
            });
            cr.restore ();
            return false;
        }
    }
}
