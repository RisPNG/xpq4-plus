namespace WinQ4 {
    [GtkTemplate (ui = "/com/rispeng/WinQ4/ui/window.ui")]
    public class Window : Gtk.ApplicationWindow {
        [GtkChild] private unowned Gtk.Stack page_stack;
        [GtkChild] private unowned Gtk.SearchEntry search_entry;
        [GtkChild] private unowned Gtk.ComboBoxText category_filter;
        [GtkChild] private unowned Gtk.ComboBoxText status_filter;
        [GtkChild] private unowned Gtk.Label detection_label;
        [GtkChild] private unowned Gtk.Paned choice_panes;
        [GtkChild] private unowned Gtk.TreeView option_tree;
        [GtkChild] private unowned Gtk.ScrolledWindow details_scroller;
        [GtkChild] private unowned Gtk.Label details_label;
        [GtkChild] private unowned Gtk.Button bulk_button;
        [GtkChild] private unowned Gtk.Label shown_label;
        [GtkChild] private unowned Gtk.Label selected_label;
        [GtkChild] private unowned Gtk.Button review_button;
        [GtkChild] private unowned Gtk.Button cancel_button;

        public Catalogue catalogue { get; construct; }
        public bool busy { get { return detecting || review_page.running; } }

        private ReviewPage review_page;
        private bool detecting;
        private bool close_after_current;
        private Cancellable? detection_cancellable;
        private GLib.Settings preferences;
        private Gtk.TreeStore choices;
        private List<Option> visible_options;
        private GenericSet<string> collapsed_categories = new GenericSet<string> (str_hash, str_equal);
        private bool rebuilding_choices;
        private bool selecting_in_bulk;
        private Option? detailed_option;
        private string? detailed_category;

        private enum Column { TITLE, CATEGORY, OPTION, CHECKED, CHECKABLE, IS_OPTION }

        private const string[] CATEGORY_IDS = {
            "all", "desktop", "appearance", "applications", "browsers",
            "development", "files", "system", "recovery"
        };

        public Window (Application application, Catalogue catalogue) {
            Object (application: application, catalogue: catalogue);
            preferences = new GLib.Settings ("com.rispeng.WinQ4");
            set_default_size (preferences.get_int ("window-width"), preferences.get_int ("window-height"));
            if (preferences.get_boolean ("window-maximised"))
                maximize ();

            review_page = new ReviewPage (catalogue);
            review_page.show ();
            page_stack.add_named (review_page, "review");
            review_page.back_requested.connect (() => {
                page_stack.visible_child_name = "preferences";
                set_default (review_button);
                update_selection ();
            });
            review_page.close_requested.connect (() => request_stop_and_wait ());
            review_page.notify["running"].connect (() => {
                notify_property ("busy");
                update_selection ();
            });
            review_page.finished.connect (() => {
                rebuild_choices ();
                if (close_after_current)
                    close ();
            });
            set_default (review_button);

            foreach (string category in CATEGORY_IDS)
                category_filter.append (category, category_name (category));
            category_filter.active = 0;
            status_filter.active = 0;
            foreach (var filter in new Gtk.ComboBoxText[] { category_filter, status_filter }) {
                filter.popup_fixed_width = false;
                foreach (var cell in filter.get_cells ()) {
                    if (cell is Gtk.CellRendererText)
                        ((Gtk.CellRendererText) cell).ellipsize = Pango.EllipsizeMode.END;
                }
            }
            choice_panes.size_allocate.connect ((allocation) => {
                if (!choice_panes.position_set)
                    choice_panes.position = allocation.width * 55 / 100;
            });
            choices = new Gtk.TreeStore (6, typeof (string), typeof (string), typeof (Option),
                typeof (bool), typeof (bool), typeof (bool));
            option_tree.model = choices;

            var toggle = new Gtk.CellRendererToggle ();
            var selection_column = new Gtk.TreeViewColumn.with_attributes (_("Apply"), toggle,
                "visible", Column.IS_OPTION, "active", Column.CHECKED, "activatable", Column.CHECKABLE);
            option_tree.append_column (selection_column);

            var text = new Gtk.CellRendererText ();
            var title_column = new Gtk.TreeViewColumn.with_attributes (_("Change"), text, "text", Column.TITLE);
            title_column.expand = true;
            option_tree.append_column (title_column);
            option_tree.expander_column = title_column;
            option_tree.get_selection ().changed.connect (() => update_details ());
            option_tree.row_collapsed.connect ((iter) => {
                if (rebuilding_choices)
                    return;
                string category;
                choices.get (iter, Column.CATEGORY, out category);
                collapsed_categories.add (category);
            });
            option_tree.row_expanded.connect ((iter) => {
                if (rebuilding_choices)
                    return;
                string category;
                choices.get (iter, Column.CATEGORY, out category);
                collapsed_categories.remove (category);
                name_choice_toggles ();
            });
            toggle.toggled.connect ((path) => {
                Gtk.TreeIter iter;
                if (!choices.get_iter_from_string (out iter, path))
                    return;
                Option? option;
                bool checkable;
                choices.get (iter, Column.OPTION, out option, Column.CHECKABLE, out checkable);
                if (option != null && checkable) {
                    option_tree.set_cursor (new Gtk.TreePath.from_string (path), title_column, false);
                    option.selected = !option.selected;
                }
            });
            option_tree.key_press_event.connect ((event) => {
                if (event.keyval != Gdk.Key.space)
                    return false;
                Gtk.TreeIter iter;
                if (!option_tree.get_selection ().get_selected (null, out iter))
                    return false;
                Option? option;
                bool checkable;
                choices.get (iter, Column.OPTION, out option, Column.CHECKABLE, out checkable);
                if (option == null || !checkable)
                    return false;
                option.selected = !option.selected;
                return true;
            });
            search_entry.search_changed.connect (() => rebuild_choices ());
            category_filter.changed.connect (() => rebuild_choices ());
            status_filter.changed.connect (() => rebuild_choices ());
            bulk_button.clicked.connect (() => {
                bool select_all = false;
                foreach (Option option in visible_options) {
                    if ((option.state == OptionState.DIFFERENT || option.state == OptionState.PARTIAL) && !option.selected)
                        select_all = true;
                }
                selecting_in_bulk = true;
                foreach (Option option in visible_options) {
                    if (option.state == OptionState.DIFFERENT || option.state == OptionState.PARTIAL)
                        option.selected = select_all;
                }
                selecting_in_bulk = false;
                update_selection ();
            });
            review_button.clicked.connect (() => {
                try {
                    review_page.review_plan (new ChangePlan (this.catalogue));
                    page_stack.visible_child_name = "review";
                } catch (Error error) {
                    var dialog = new Gtk.MessageDialog (this, Gtk.DialogFlags.MODAL | Gtk.DialogFlags.DESTROY_WITH_PARENT,
                        Gtk.MessageType.ERROR, Gtk.ButtonsType.CLOSE, "%s", error.message);
                    dialog.response.connect (() => dialog.destroy ());
                    dialog.present ();
                }
            });
            cancel_button.clicked.connect (() => request_stop_and_wait ());
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                option.notify["selected"].connect (update_selection);
                option.notify["state"].connect (() => {
                    if (!busy)
                        rebuild_choices ();
                });
            }
            delete_event.connect (() => {
                if (review_page.running) {
                    request_stop_and_wait ();
                    return true;
                }
                detection_cancellable?.cancel ();
                preferences.set_boolean ("window-maximised", is_maximized);
                if (!is_maximized) {
                    int width;
                    int height;
                    get_size (out width, out height);
                    preferences.set_int ("window-width", width.clamp (360, 7680));
                    preferences.set_int ("window-height", height.clamp (360, 4320));
                }
                return false;
            });
            rebuild_choices ();
        }

        public async void refresh () {
            if (busy)
                return;
            detecting = true;
            detection_cancellable = new Cancellable ();
            notify_property ("busy");
            detection_label.label = _("Checking current settings...");
            detection_label.show ();
            update_selection ();
            try {
                yield catalogue.detect_all (detection_cancellable);
                detection_label.hide ();
            } catch (Error error) {
                if (!(error is IOError.CANCELLED))
                    detection_label.label = error.message;
            } finally {
                detecting = false;
                detection_cancellable = null;
                notify_property ("busy");
                if (!in_destruction () && application != null)
                    rebuild_choices ();
            }
        }

        public void request_stop_and_wait () {
            if (!review_page.running) {
                close ();
                return;
            }
            close_after_current = true;
            review_page.request_stop ();
        }

        private void rebuild_choices () {
            string? previous_category = null;
            Option? previous_option = null;
            Gtk.TreeIter previous;
            if (option_tree.get_selection ().get_selected (null, out previous))
                choices.get (previous, Column.CATEGORY, out previous_category, Column.OPTION, out previous_option);

            rebuilding_choices = true;
            choices.clear ();
            visible_options = new List<Option> ();
            string category = category_filter.active_id;
            string search = search_entry.text.strip ().casefold ();
            Gtk.TreePath? focus = null;
            Gtk.TreePath? first = null;
            for (uint group = 1; group < CATEGORY_IDS.length; group++) {
                string category_id = CATEGORY_IDS[group];
                if (category != "all" && category != category_id)
                    continue;
                bool group_added = false;
                Gtk.TreeIter parent = {};
                for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                    var option = (Option) catalogue.options.get_item (i);
                    if (option.category != category_id || !matches_filter (option, search))
                        continue;
                    if (!group_added) {
                        choices.append (out parent, null);
                        choices.set (parent, Column.TITLE, category_name (category_id), Column.CATEGORY, category_id);
                        group_added = true;
                    }
                    Gtk.TreeIter child;
                    choices.append (out child, parent);
                    choices.set (child, Column.TITLE, option.title, Column.CATEGORY, category_id,
                        Column.OPTION, option, Column.IS_OPTION, true);
                    visible_options.prepend (option);
                    if (previous_option == option)
                        focus = choices.get_path (child);
                    if (first == null)
                        first = choices.get_path (child);
                }
                if (!group_added)
                    continue;
                var category_path = choices.get_path (parent);
                if (previous_category == category_id && previous_option == null)
                    focus = category_path;
                if (!collapsed_categories.contains (category_id) || search != "") {
                    option_tree.expand_row (category_path, false);
                } else {
                    if (first != null && category_path.is_ancestor (first))
                        first = category_path;
                    if (focus != null && category_path.is_ancestor (focus))
                        focus = category_path;
                }
            }
            rebuilding_choices = false;
            name_choice_toggles ();
            if (focus != null || first != null)
                option_tree.set_cursor (focus ?? first, option_tree.expander_column, false);
            update_details ();
            update_selection ();
        }

        private void name_choice_toggles () {
            var table = option_tree.get_accessible () as Atk.Table;
            Gtk.TreeIter group;
            if (table == null)
                return;
            if (!choices.get_iter_first (out group))
                return;
            int row = 0;
            do {
                row++;
                if (!option_tree.is_row_expanded (choices.get_path (group)))
                    continue;
                Gtk.TreeIter child;
                if (!choices.iter_children (out child, group))
                    continue;
                do {
                    string title;
                    choices.get (child, Column.TITLE, out title);
                    table.ref_at (row++, 0)?.set_name (title);
                } while (choices.iter_next (ref child));
            } while (choices.iter_next (ref group));
        }

        private bool matches_filter (Option option, string search) {
            if (search != "" && !(option.title + " " + option.description + " " + option.details).casefold ().contains (search))
                return false;
            switch (status_filter.active) {
                case 1: return option.state == OptionState.DIFFERENT || option.state == OptionState.PARTIAL;
                case 2: return option.state == OptionState.MATCHING;
                case 3: return option.state == OptionState.UNAVAILABLE;
                default: return true;
            }
        }

        private void update_selection () {
            if (selecting_in_bulk)
                return;
            uint eligible = 0;
            uint visible_selected = 0;
            choices.foreach ((model, path, iter) => {
                Option? option;
                model.get (iter, Column.OPTION, out option);
                if (option != null) {
                    bool available = option.state == OptionState.DIFFERENT || option.state == OptionState.PARTIAL;
                    choices.set (iter, Column.CHECKED, option.selected,
                        Column.CHECKABLE, !busy && (available || option.selected));
                    if (available) {
                        eligible++;
                        if (option.selected)
                            visible_selected++;
                    }
                }
                return false;
            });
            uint selected = 0;
            uint unavailable = 0;
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                if (option.selected) {
                    selected++;
                    if (option.state == OptionState.UNAVAILABLE)
                        unavailable++;
                }
            }
            bool all_selected = eligible > 0 && eligible == visible_selected;
            bulk_button.label = all_selected ? _("Deselect all") : _("Select all");
            bulk_button.tooltip_text = all_selected
                ? _("Deselect all eligible settings in this view")
                : _("Select all eligible settings in this view");
            bulk_button.sensitive = !busy && eligible > 0;
            uint shown = visible_options.length ();
            shown_label.label = ngettext ("%u setting shown", "%u settings shown", shown).printf (shown);
            selected_label.label = selected == 0 ? _("No changes selected")
                : ngettext ("%u change selected", "%u changes selected", selected).printf (selected);
            if (unavailable > 0)
                selected_label.label += _(" (%u unavailable)").printf (unavailable);
            selected_label.tooltip_text = selected_label.label;
            review_button.sensitive = !busy && selected > 0;
        }

        private void update_details () {
            if (rebuilding_choices)
                return;
            Gtk.TreeIter iter;
            Option? option = null;
            string? category = null;
            if (option_tree.get_selection ().get_selected (null, out iter))
                choices.get (iter, Column.OPTION, out option, Column.CATEGORY, out category);
            if (option != detailed_option || category != detailed_category)
                details_scroller.get_vadjustment ().value = 0;
            detailed_option = option;
            detailed_category = category;
            if (category == null) {
                details_label.label = _("No changes match these filters.");
                return;
            }
            if (option == null) {
                details_label.set_markup (Markup.printf_escaped ("<b>%s</b>\n\n%s", category_name (category),
                    _("Select a change to see its details.")));
                return;
            }
            string status;
            switch (option.state) {
                case OptionState.MATCHING: status = _("Matching"); break;
                case OptionState.PARTIAL: status = _("Partly matching"); break;
                case OptionState.UNAVAILABLE: status = _("Unavailable"); break;
                default: status = _("Different"); break;
            }
            string scope = option.requires_admin
                ? _("%s (administrator approval)").printf (option.scope) : option.scope;
            string description = option.description != option.desired && option.description != ""
                ? "\n" + option.description : "";
            details_label.set_markup (Markup.printf_escaped ("<b>%s</b>%s\n\n%s\n\n" +
                "<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n%s",
                option.title, description, status, _("Current"), option.current, _("Desired"), option.desired,
                _("Applies to"), scope, _("Risk"), option.risk, option.details));
        }

        private string category_name (string category) {
            switch (category) {
                case "desktop": return _("Desktop");
                case "appearance": return _("Appearance");
                case "applications": return _("Applications");
                case "browsers": return _("Browsers");
                case "development": return _("Terminal & development");
                case "files": return _("Files & shortcuts");
                case "system": return _("System");
                case "recovery": return _("Recovery");
                default: return _("All categories");
            }
        }
    }
}
