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

        bool entire = glyph == FeatureGlyph.ENTIRE;
        int left = entire ? 1 : 4;
        int right = entire ? 12 : 17;
        cr.move_to (left + 0.5, 6.5);
        cr.line_to (left + 2.5, 4.5);
        cr.line_to (right - 0.5, 4.5);
        cr.line_to (right + 0.5, 6.5);
        cr.line_to (right + 0.5, 10.5);
        cr.line_to (left + 0.5, 10.5);
        cr.close_path ();
        cr.move_to (left + 0.5, 7.5);
        cr.line_to (right + 0.5, 7.5);
        cr.stroke ();
        cr.rectangle (right - 3, 8, 2, 1);
        cr.fill ();

        if (entire) {
            cr.move_to (12.5, 7.5);
            cr.line_to (14.5, 7.5);
            cr.move_to (16.5, 4.5);
            cr.line_to (14.5, 4.5);
            cr.line_to (14.5, 10.5);
            cr.line_to (16.5, 10.5);
            cr.stroke ();
            cr.rectangle (15, 2, 4, 4);
            cr.rectangle (15, 9, 4, 4);
            cr.fill ();
        }
        cr.restore ();
    }

    internal class FeatureActionRenderer : Gtk.CellRenderer {
        private const int WIDTH = 32;
        private const int HEIGHT = 16;
        private const int ARROW_WIDTH = 9;
        private Gtk.ToggleButton button = new Gtk.ToggleButton ();
        public FeatureGlyph glyph { get; set; }
        public bool pending { private get; set; }
        public bool menu_open { get; set; }

        construct {
            set_fixed_size (WIDTH, HEIGHT);
        }

        internal static Gdk.Rectangle face_area (Gdk.Rectangle cell) {
            return { cell.x + 1, cell.y + (cell.height - HEIGHT) / 2, WIDTH - 2, HEIGHT };
        }

        public override void render (Cairo.Context cr, Gtk.Widget widget, Gdk.Rectangle background_area,
                                     Gdk.Rectangle cell_area, Gtk.CellRendererState flags) {
            bool rtl = widget.get_direction () == Gtk.TextDirection.RTL;
            bool open = menu_open && sensitive;
            var frame = face_area (cell_area);
            int left = frame.x;
            int top = frame.y;
            int width = frame.width;
            int arrow = left + (rtl ? 2 : width - ARROW_WIDTH + 1);
            int glyph_left = left + (rtl ? ARROW_WIDTH + 1 : 1);
            var style = button.get_style_context ();
            var state = widget.get_state_flags () & (Gtk.StateFlags.BACKDROP |
                Gtk.StateFlags.DIR_LTR | Gtk.StateFlags.DIR_RTL);
            if (!sensitive)
                state |= Gtk.StateFlags.INSENSITIVE;
            else if (open)
                state |= Gtk.StateFlags.CHECKED;

            style.save ();
            style.set_state (state);
            style.render_background (cr, left, top, width, HEIGHT);
            style.render_frame (cr, left, top, width, HEIGHT);
            style.render_arrow (cr, Math.PI, arrow, top + 5, 5);
            var ink = style.get_color (state);
            Gdk.RGBA error_color = {};
            if (!open && pending && glyph == FeatureGlyph.UNAVAILABLE && style.lookup_color ("error_color", out error_color))
                ink = error_color;
            if (!open && !pending)
                ink.alpha *= 0.68;
            draw_feature_glyph (cr, glyph, ink, glyph_left, top + 1);
            style.restore ();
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
        public FeatureMenuItem (string caption, FeatureGlyph glyph) {
            var style = get_style_context ();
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
