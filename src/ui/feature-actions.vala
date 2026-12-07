namespace WinQ4 {
    internal enum FeatureGlyph {
        INDIVIDUAL,
        ENTIRE,
        UNAVAILABLE
    }

    private void draw_feature_glyph (Cairo.Context cr, FeatureGlyph glyph, Gdk.RGBA ink, double x, double y) {
        cr.save ();
        cr.translate (x, y);
        Gdk.cairo_set_source_rgba (cr, ink);
        cr.set_line_width (1);
        if (glyph == FeatureGlyph.UNAVAILABLE) {
            cr.set_line_width (2);
            cr.move_to (7.5, 3.5);
            cr.line_to (14.5, 10.5);
            cr.move_to (14.5, 3.5);
            cr.line_to (7.5, 10.5);
            cr.stroke ();
            cr.restore ();
            return;
        }

        int left = glyph == FeatureGlyph.ENTIRE ? 1 : 4;
        cr.move_to (left + 0.5, 6.5);
        cr.line_to (left + 2.5, 4.5);
        cr.line_to (left + 12.5, 4.5);
        cr.line_to (left + 13.5, 6.5);
        cr.line_to (left + 13.5, 10.5);
        cr.line_to (left + 0.5, 10.5);
        cr.close_path ();
        cr.move_to (left + 0.5, 7.5);
        cr.line_to (left + 13.5, 7.5);
        cr.stroke ();
        cr.rectangle (left + 10, 8, 2, 1);
        cr.fill ();

        if (glyph == FeatureGlyph.ENTIRE) {
            cr.move_to (14.5, 7.5);
            cr.line_to (15.5, 7.5);
            cr.move_to (15.5, 4.5);
            cr.line_to (15.5, 9.5);
            cr.rectangle (15.5, 2.5, 3, 3);
            cr.rectangle (15.5, 8.5, 3, 3);
            cr.stroke ();
        }
        cr.restore ();
    }

    internal class FeatureActionRenderer : Gtk.CellRenderer {
        private const int WIDTH = 32;
        private const int HEIGHT = 16;
        private const int ARROW_WIDTH = 9;
        private Gtk.Button button = new Gtk.Button ();
        public FeatureGlyph glyph { private get; set; }
        public bool pending { private get; set; }
        public bool menu_open { get; set; }

        construct {
            set_fixed_size (WIDTH, HEIGHT);
        }

        public override void render (Cairo.Context cr, Gtk.Widget widget, Gdk.Rectangle background_area,
                                     Gdk.Rectangle cell_area, Gtk.CellRendererState flags) {
            bool rtl = widget.get_direction () == Gtk.TextDirection.RTL;
            bool open = menu_open && sensitive;
            int left = cell_area.x + 1;
            int top = cell_area.y + (cell_area.height - HEIGHT) / 2;
            int width = WIDTH - 2;
            int divider = rtl ? left + ARROW_WIDTH : left + width - ARROW_WIDTH - 1;
            int arrow = rtl ? left + 2 : divider + 2;
            int glyph_left = rtl ? divider + 1 : left + 1;
            var style = button.get_style_context ();
            var state = !sensitive ? Gtk.StateFlags.INSENSITIVE : open ? Gtk.StateFlags.ACTIVE : Gtk.StateFlags.NORMAL;
            var ink = style.get_color (state);
            Gdk.RGBA face;
            Gdk.RGBA selection_ink = {};
            if (open && style.lookup_color ("theme_selected_fg_color", out selection_ink))
                ink = selection_ink;

            cr.save ();
            if (style.lookup_color (open ? "theme_selected_bg_color" : "theme_bg_color", out face)) {
                Gdk.cairo_set_source_rgba (cr, face);
                cr.rectangle (left, top, width, HEIGHT);
                cr.fill ();
            } else {
                style.save ();
                style.set_state (state);
                style.render_background (cr, left, top, width, HEIGHT);
                style.restore ();
            }

            Gdk.RGBA edge = ink;
            edge.alpha *= 0.55;
            Gdk.cairo_set_source_rgba (cr, edge);
            cr.set_line_width (1);
            cr.rectangle (left + 0.5, top + 0.5, width - 1, HEIGHT - 1);
            cr.move_to (divider + 0.5, top + 1);
            cr.line_to (divider + 0.5, top + HEIGHT - 1);
            cr.stroke ();
            Gdk.RGBA highlight = {};
            if (!open && sensitive && style.lookup_color ("theme_base_color", out highlight)) {
                Gdk.cairo_set_source_rgba (cr, highlight);
                cr.move_to (left + 1, top + 1.5);
                cr.line_to (left + width - 1, top + 1.5);
                cr.stroke ();
            }

            Gdk.cairo_set_source_rgba (cr, ink);
            cr.move_to (arrow, top + 6);
            cr.line_to (arrow + 5, top + 6);
            cr.line_to (arrow + 2.5, top + 10);
            cr.close_path ();
            cr.fill ();
            Gdk.RGBA error_color = {};
            if (!open && pending && glyph == FeatureGlyph.UNAVAILABLE && style.lookup_color ("error_color", out error_color))
                ink = error_color;
            if (!open && !pending)
                ink.alpha *= 0.68;
            draw_feature_glyph (cr, glyph, ink, glyph_left, top + 1);
            cr.restore ();
        }
    }

    private class FeatureMenuGlyph : Gtk.DrawingArea {
        private FeatureGlyph glyph;
        private weak Gtk.StyleContext? menu_style;

        public FeatureMenuGlyph (FeatureGlyph glyph, Gtk.StyleContext menu_style) {
            this.glyph = glyph;
            this.menu_style = menu_style;
            set_size_request (22, 14);
        }

        public override bool draw (Cairo.Context cr) {
            var style = menu_style ?? get_style_context ();
            var state = style.get_state ();
            var ink = style.get_color (state);
            Gdk.RGBA error_color = {};
            if (glyph == FeatureGlyph.UNAVAILABLE &&
                (state & (Gtk.StateFlags.INSENSITIVE | Gtk.StateFlags.PRELIGHT | Gtk.StateFlags.SELECTED)) == 0 &&
                style.lookup_color ("error_color", out error_color))
                ink = error_color;
            draw_feature_glyph (cr, glyph, ink, (get_allocated_width () - 22) / 2.0,
                (get_allocated_height () - 14) / 2.0);
            return false;
        }
    }

    internal class FeatureMenuItem : Gtk.MenuItem {
        private static Gtk.CssProvider? compact_spacing;

        public FeatureMenuItem (string caption, FeatureGlyph glyph) {
            if (compact_spacing == null) {
                compact_spacing = new Gtk.CssProvider ();
                try {
                    compact_spacing.load_from_data ("menuitem { min-height: 0; padding: 2px 5px; }");
                } catch (Error error) {
                    warning ("%s", error.message);
                }
            }
            var style = get_style_context ();
            style.add_provider (compact_spacing, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            row.pack_start (new FeatureMenuGlyph (glyph, style), false, false);
            var text = new Gtk.Label (caption);
            text.xalign = 0;
            row.pack_start (text, false, false);
            add (row);
            get_accessible ().set_name (caption);
        }
    }
}
