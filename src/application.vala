namespace WinQ4 {
    public class Application : Gtk.Application {
        private Catalogue? catalogue;
        private SimpleAction refresh_action;

        public Application () {
            Object (application_id: "com.rispeng.WinQ4", flags: ApplicationFlags.DEFAULT_FLAGS);
        }

        protected override void startup () {
            base.startup ();
            Gtk.IconTheme.get_default ().add_resource_path ("/com/rispeng/WinQ4/icons");
            Gtk.Window.set_default_icon_name (application_id);
            var quit_action = new SimpleAction ("quit", null);
            quit_action.activate.connect (() => {
                var window = active_window as Window;
                if (window != null)
                    window.request_stop_and_wait ();
                else
                    quit ();
            });
            add_action (quit_action);
            set_accels_for_action ("app.quit", { "<primary>q" });
            refresh_action = new SimpleAction ("refresh", null);
            refresh_action.activate.connect (() => {
                var window = active_window as Window;
                if (window != null)
                    window.refresh.begin ();
            });
            add_action (refresh_action);
            set_accels_for_action ("app.refresh", { "<primary>r", "F5" });
            var about_action = new SimpleAction ("about", null);
            about_action.activate.connect (() => {
                var about = new Gtk.AboutDialog ();
                about.program_name = "WinQ4";
                about.logo_icon_name = application_id;
                about.version = Config.VERSION;
                about.authors = { "Ris Peng <hello@rispeng.com>" };
                about.comments = _("Post-install setup for Q4OS Trinity.");
                about.license_type = Gtk.License.CUSTOM;
                about.license = "BSD Zero Clause License\n\nPermission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby granted.\n\nTHE SOFTWARE IS PROVIDED \"AS IS\" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.";
                about.wrap_license = true;
                about.transient_for = active_window;
                about.destroy_with_parent = true;
                about.modal = true;
                about.response.connect ((dialog, response) => dialog.destroy ());
                about.present ();
            });
            add_action (about_action);
        }

        protected override void activate () {
            if (active_window != null) {
                active_window.present ();
                return;
            }
            try {
                if (catalogue == null)
                    catalogue = new Catalogue ();
                var window = new Window (this, catalogue);
                window.notify["busy"].connect (() => {
                    var current = active_window as Window;
                    if (current != null)
                        refresh_action.set_enabled (!current.busy);
                });
                window.present ();
                window.refresh.begin ();
            } catch (Error error) {
                var page = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
                page.margin = 18;
                page.valign = Gtk.Align.CENTER;
                var icon = new Gtk.Image.from_icon_name ("dialog-error", Gtk.IconSize.DIALOG);
                var heading = new Gtk.Label (_("WinQ4 could not start"));
                var description = new Gtk.Label (error.message);
                description.wrap = true;
                description.justify = Gtk.Justification.CENTER;
                description.selectable = true;
                page.add (icon);
                page.add (heading);
                page.add (description);
                var window = new Gtk.ApplicationWindow (this);
                window.title = "WinQ4";
                window.default_width = 600;
                window.default_height = 400;
                window.add (page);
                refresh_action.set_enabled (false);
                page.show_all ();
                window.present ();
            }
        }
    }
}
