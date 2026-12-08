namespace WinQ4 {
    internal class FeatureBranches : Object {
        private const int INDENT = 15;
        private const int GUTTER_WIDTH = 16;
        private const int EXPANDER_SIZE = 9;

        private unowned Gtk.TreeView tree;
        private unowned Gtk.TreeViewColumn column;
        private unowned FeatureActionRenderer action_button;

        public FeatureBranches (Gtk.TreeView tree, Gtk.TreeViewColumn column, FeatureActionRenderer action_button) {
            this.tree = tree;
            this.column = column;
            this.action_button = action_button;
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
            Gdk.Rectangle row;
            tree.get_cell_area (path, column, out row);
            int offset;
            int width;
            column.cell_get_position (action_button, out offset, out width);
            if (tree.get_direction () == Gtk.TextDirection.RTL)
                offset += row.width - column.get_width ();

            var style = tree.get_style_context ();
            style.save ();
            style.add_class (Gtk.STYLE_CLASS_CELL);
            if (tree.get_selection ().path_is_selected (path))
                style.set_state (style.get_state () | Gtk.StateFlags.SELECTED);
            var cell = column.get_area ().inner_cell_area (tree, { row.x + offset, row.y, width, row.height });
            style.restore ();
            return cell;
        }

        private Gdk.Rectangle expander_area (Gdk.Rectangle cell, Gdk.Rectangle row) {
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

            Gdk.Rectangle cell;
            Gdk.Rectangle row;
            tree.get_cell_area (path, column, out cell);
            tree.get_background_area (path, null, out row);
            var area = expander_area (cell, row);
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
            cr.set_line_cap (Cairo.LineCap.BUTT);
            double[] dots = { 1.0, 1.0 };
            double[] solid = {};

            tree.model.foreach ((model, path, iter) => {
                if (path.compare (first) < 0)
                    return false;
                if (path.compare (last) > 0)
                    return true;
                Gdk.Rectangle cell;
                // GTK can return the collapsed parent's background area for a hidden descendant.
                tree.get_cell_area (path, column, out cell);
                if (cell.height <= 0)
                    return false;

                Gdk.Rectangle row;
                tree.get_background_area (path, null, out row);
                var area = expander_area (cell, row);
                var face = FeatureActionRenderer.face_area (action_area (path));
                int face_edge = direction > 0 ? face.x : face.x + face.width;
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
                cr.set_dash (dots, 0);
                cr.move_to (face_edge, y);
                cr.line_to (path.get_depth () > 1 ? x - step - direction * 0.5 : x + direction * area.width / 2.0, y);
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
