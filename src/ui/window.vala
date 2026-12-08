namespace WinQ4 {
    [GtkTemplate (ui = "/com/rispeng/WinQ4/ui/window.ui")]
    public class Window : Gtk.ApplicationWindow {
        [GtkChild] private unowned Gtk.Stack page_stack;
        [GtkChild] private unowned Gtk.Label detection_label;
        [GtkChild] private unowned Gtk.Paned choice_panes;
        [GtkChild] private unowned Gtk.Grid feature_scroll_pane;
        [GtkChild] private unowned Gtk.Grid details_scroll_pane;
        [GtkChild] private unowned Gtk.ScrolledWindow feature_scroller;
        [GtkChild] private unowned Gtk.TreeView option_tree;
        [GtkChild] private unowned Gtk.ScrolledWindow details_scroller;
        [GtkChild] private unowned Gtk.Label details_label;
        [GtkChild] private unowned Gtk.Button reset_button;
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
        private Gtk.TreeViewColumn feature_column;
        private FeatureActionRenderer action_button;
        private FeatureBranches branches;
        private TrinityScrollbars feature_scrollbars;
        private TrinityScrollbars details_scrollbars;
        private Gtk.Menu action_menu;
        private Gtk.TreeRowReference? open_action_row;
        private bool changing_branch;
        private Option? detailed_option;
        private string? detailed_category;

        private enum Column { TITLE, CATEGORY, OPTION, ACTION_GLYPH, ACTION_SENSITIVE, ACTION_PENDING, ACTION_OPEN, STATE }
        private enum FeatureAction { INSTALL, INSTALL_ALL, UNAVAILABLE }

        [Flags]
        private enum FeatureState {
            NONE = 0,
            LOCAL,
            CAN_INSTALL,
            CAN_EXCLUDE,
            QUEUED,
            ALL_SELECTED_FOR_INSTALL
        }

        private const string[] CATEGORY_IDS = {
            "desktop", "appearance", "applications", "browsers",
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
                update_selection ();
                if (close_after_current)
                    close ();
            });
            set_default (review_button);

            choice_panes.size_allocate.connect ((allocation) => {
                if (!choice_panes.position_set)
                    choice_panes.position = allocation.width * 55 / 100;
            });
            choices = new Gtk.TreeStore (8, typeof (string), typeof (string), typeof (Option),
                typeof (FeatureGlyph), typeof (bool), typeof (bool), typeof (bool), typeof (uint));
            option_tree.model = choices;
            option_tree.headers_visible = false;

            action_button = new FeatureActionRenderer ();
            var text = new Gtk.CellRendererText ();
            text.ypad = 0;
            feature_scrollbars = new TrinityScrollbars (feature_scroll_pane, feature_scroller);
            details_scrollbars = new TrinityScrollbars (details_scroll_pane, details_scroller);
            feature_column = new Gtk.TreeViewColumn ();
            feature_column.title = _("Feature");
            feature_column.expand = true;
            feature_column.spacing = 0;
            feature_column.pack_start (action_button, false);
            feature_column.add_attribute (action_button, "glyph", Column.ACTION_GLYPH);
            feature_column.add_attribute (action_button, "sensitive", Column.ACTION_SENSITIVE);
            feature_column.add_attribute (action_button, "pending", Column.ACTION_PENDING);
            feature_column.add_attribute (action_button, "menu-open", Column.ACTION_OPEN);
            feature_column.pack_start (text, true);
            feature_column.add_attribute (text, "text", Column.TITLE);
            option_tree.append_column (feature_column);
            option_tree.expander_column = feature_column;

            action_menu = new Gtk.Menu ();
            action_menu.reserve_toggle_size = false;
            action_menu.attach_to_widget (option_tree, null);
            action_menu.hide.connect (() => {
                var path = open_action_row?.get_path ();
                open_action_row = null;
                if (path == null)
                    return;
                Gtk.TreeIter iter;
                if (choices.get_iter (out iter, path))
                    choices.set (iter, Column.ACTION_OPEN, false);
            });
            option_tree.destroy.connect (() => action_menu.destroy ());

            option_tree.get_selection ().changed.connect (update_details);
            option_tree.row_expanded.connect (() => name_choice_actions ());
            option_tree.button_press_event.connect ((event) => {
                if (event.button != 1 || event.type != Gdk.EventType.BUTTON_PRESS ||
                    event.window != option_tree.get_bin_window ())
                    return false;
                Gtk.TreePath? path;
                Gtk.TreeViewColumn? column;
                if (!option_tree.get_path_at_pos ((int) event.x, (int) event.y, out path, out column, null, null) ||
                    column != feature_column || path == null)
                    return false;
                var cell = branches.action_area (path);
                if (event.x < cell.x || event.x >= cell.x + cell.width)
                    return false;
                return show_action_menu (path);
            });
            branches = new FeatureBranches (option_tree, feature_column, action_button);
            option_tree.row_activated.connect ((path) => {
                var trigger = Gtk.get_current_event ();
                if (trigger == null || trigger.type == Gdk.EventType.KEY_PRESS)
                    show_action_menu (path);
            });
            option_tree.key_press_event.connect ((event) => {
                if (event.keyval != Gdk.Key.space && event.keyval != Gdk.Key.Menu &&
                    event.keyval != Gdk.Key.Return && event.keyval != Gdk.Key.KP_Enter &&
                    !(event.keyval == Gdk.Key.F10 && (event.state & Gdk.ModifierType.SHIFT_MASK) != 0))
                    return false;
                Gtk.TreePath? path;
                option_tree.get_cursor (out path, null);
                return path != null && show_action_menu (path);
            });
            reset_button.clicked.connect (() => {
                Gtk.TreeIter root;
                if (choices.get_iter_first (out root))
                    choose_feature_action (root, FeatureAction.UNAVAILABLE);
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
                option.notify["action"].connect (update_selection);
                option.notify["state"].connect (() => {
                    if (!busy)
                        update_selection ();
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
            populate_features ();
        }

        public async void refresh () {
            if (busy || page_stack.visible_child_name != "preferences")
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
                    update_selection ();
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

        private void populate_features () {
            Gtk.TreeIter root;
            choices.append (out root, null);
            choices.set (root, Column.TITLE, "WinQ4", Column.CATEGORY, "all");
            foreach (string category_id in CATEGORY_IDS) {
                bool group_added = false;
                Gtk.TreeIter parent = {};
                for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                    var option = (Option) catalogue.options.get_item (i);
                    if (option.category != category_id)
                        continue;
                    if (!group_added) {
                        choices.append (out parent, root);
                        choices.set (parent, Column.TITLE, category_name (category_id), Column.CATEGORY, category_id);
                        group_added = true;
                    }
                    Gtk.TreeIter child;
                    choices.append (out child, parent);
                    choices.set (child, Column.TITLE, option.feature_name, Column.CATEGORY, category_id, Column.OPTION, option);
                }
            }
            var root_path = choices.get_path (root);
            option_tree.expand_row (root_path, false);
            var initial_path = root_path;
            Gtk.TreeIter first_category;
            if (choices.iter_children (out first_category, root)) {
                var category_path = choices.get_path (first_category);
                option_tree.expand_row (category_path, false);
                initial_path = category_path;
                Gtk.TreeIter first_feature;
                if (choices.iter_children (out first_feature, first_category))
                    initial_path = choices.get_path (first_feature);
            }
            option_tree.set_cursor (initial_path, feature_column, false);
            update_selection ();
        }

        private bool show_action_menu (Gtk.TreePath path) {
            var tree_window = option_tree.get_bin_window ();
            Gtk.TreeIter iter;
            if (busy || tree_window == null)
                return false;
            if (!choices.get_iter (out iter, path))
                return false;

            Option? option;
            uint state_value;
            choices.get (iter, Column.OPTION, out option, Column.STATE, out state_value);
            var state = (FeatureState) state_value;
            bool can_install = (state & FeatureState.CAN_INSTALL) != 0;
            bool can_exclude = (state & FeatureState.CAN_EXCLUDE) != 0;
            bool has_children = choices.iter_has_child (iter);

            if (open_action_row != null)
                action_menu.popdown ();
            option_tree.grab_focus ();
            option_tree.set_cursor (path, feature_column, false);
            foreach (var child in action_menu.get_children ())
                child.destroy ();

            FeatureAction[] actions = { FeatureAction.INSTALL, FeatureAction.INSTALL_ALL, FeatureAction.UNAVAILABLE };
            string[] labels = { _("Will be installed on local hard drive"),
                _("Entire feature will be installed on local hard drive"), _("Entire feature will be unavailable") };
            FeatureGlyph[] glyphs = { FeatureGlyph.INDIVIDUAL, FeatureGlyph.ENTIRE, FeatureGlyph.UNAVAILABLE };
            Gtk.MenuItem? current_item = null;
            for (int i = 0; i < actions.length; i++) {
                var action = actions[i];
                if (action == FeatureAction.UNAVAILABLE)
                    action_menu.append (new Gtk.SeparatorMenuItem ());
                var item = new FeatureMenuItem (labels[i], glyphs[i]);
                item.sensitive = action == FeatureAction.UNAVAILABLE ? can_exclude :
                    can_install && (action == FeatureAction.INSTALL_ALL ? has_children : option != null);
                if (option != null && action == FeatureAction.UNAVAILABLE && !can_exclude) {
                    string reason = option.supports_removal ? option.removal_details :
                        _("Removal is unavailable for this change.");
                    if (reason != "") {
                        item.tooltip_text = reason;
                        item.get_accessible ().set_description (reason);
                    }
                }
                if (item.sensitive && (current_item == null || (option != null &&
                    option.action == PlanAction.APPLY && action == FeatureAction.INSTALL)))
                    current_item = item;
                item.activate.connect (() => {
                    if (!busy)
                        choose_feature_action (iter, action);
                });
                action_menu.append (item);
            }
            foreach (var item in action_menu.get_children ())
                item.show_all ();
            var trigger = Gtk.get_current_event ();
            if (trigger == null) {
                trigger = new Gdk.Event (Gdk.EventType.KEY_PRESS);
                trigger.set_device (get_display ().get_default_seat ().get_keyboard ());
            }
            action_menu.popup_at_rect (tree_window, branches.action_area (path), Gdk.Gravity.SOUTH_WEST, Gdk.Gravity.NORTH_WEST, trigger);
            if (!action_menu.get_mapped ())
                return false;
            open_action_row = new Gtk.TreeRowReference (choices, path);
            choices.set (iter, Column.ACTION_OPEN, true);
            if (current_item != null)
                action_menu.select_item (current_item);
            return true;
        }

        private void choose_feature_action (Gtk.TreeIter iter, FeatureAction action) {
            Option? option;
            choices.get (iter, Column.OPTION, out option);
            if (option == null) {
                if (action == FeatureAction.INSTALL || busy)
                    return;
                changing_branch = true;
                var path = choices.get_path (iter);
                choices.foreach ((model, candidate, child) => {
                    if (!path.is_ancestor (candidate))
                        return false;
                    Option? member;
                    model.get (child, Column.OPTION, out member);
                    if (member != null) {
                        if (action == FeatureAction.UNAVAILABLE)
                            member.action = PlanAction.KEEP;
                        else if (member.can_apply)
                            member.action = PlanAction.APPLY;
                        else if (member.action == PlanAction.REMOVE && member.state == OptionState.MATCHING)
                            member.action = PlanAction.KEEP;
                    }
                    return false;
                });
                changing_branch = false;
                update_selection ();
                return;
            }
            if (action == FeatureAction.UNAVAILABLE) {
                if (option.can_remove && option.action != PlanAction.REMOVE)
                    option.action = PlanAction.REMOVE;
                else if (option.action == PlanAction.APPLY)
                    option.action = PlanAction.KEEP;
            } else if (action == FeatureAction.INSTALL) {
                if (option.can_apply)
                    option.action = PlanAction.APPLY;
                else if (option.action == PlanAction.REMOVE && option.state == OptionState.MATCHING)
                    option.action = PlanAction.KEEP;
            }
        }

        private FeatureState update_feature_row (Gtk.TreeIter iter) {
            Option? option;
            choices.get (iter, Column.OPTION, out option);
            FeatureState state = FeatureState.NONE;
            if (option != null) {
                if (option.action == PlanAction.APPLY ||
                    (option.action == PlanAction.KEEP && option.state == OptionState.MATCHING))
                    state |= FeatureState.LOCAL;
                if (option.can_apply || (option.action == PlanAction.REMOVE && option.state == OptionState.MATCHING))
                    state |= FeatureState.CAN_INSTALL;
                if (option.action == PlanAction.APPLY || (option.action == PlanAction.KEEP && option.can_remove))
                    state |= FeatureState.CAN_EXCLUDE;
                if (option.action != PlanAction.KEEP)
                    state |= FeatureState.QUEUED;
                if (option.action == PlanAction.APPLY && option.can_apply)
                    state |= FeatureState.ALL_SELECTED_FOR_INSTALL;
            } else {
                Gtk.TreeIter child;
                if (choices.iter_children (out child, iter)) {
                    bool all_selected = true;
                    do {
                        var child_state = update_feature_row (child);
                        all_selected = all_selected && (child_state & FeatureState.ALL_SELECTED_FOR_INSTALL) != 0;
                        state |= child_state;
                    } while (choices.iter_next (ref child));
                    if (!all_selected)
                        state &= ~FeatureState.ALL_SELECTED_FOR_INSTALL;
                }
                if ((state & FeatureState.QUEUED) != 0)
                    state |= FeatureState.CAN_EXCLUDE;
                else
                    state &= ~FeatureState.CAN_EXCLUDE;
            }
            var glyph = (state & FeatureState.LOCAL) == 0 ? FeatureGlyph.UNAVAILABLE :
                option == null && (state & FeatureState.ALL_SELECTED_FOR_INSTALL) != 0
                    ? FeatureGlyph.ENTIRE : FeatureGlyph.INDIVIDUAL;
            choices.set (iter, Column.ACTION_GLYPH, glyph, Column.ACTION_SENSITIVE, !busy,
                Column.ACTION_PENDING, (state & FeatureState.QUEUED) != 0, Column.STATE, (uint) state);
            return state;
        }

        private void name_choice_actions () {
            var table = option_tree.get_accessible () as Atk.Table;
            if (table == null)
                return;
            int row = 0;
            choices.foreach ((model, path, iter) => {
                var parent = path.copy ();
                bool visible = true;
                while (parent.get_depth () > 1) {
                    parent.up ();
                    if (!option_tree.is_row_expanded (parent)) {
                        visible = false;
                        break;
                    }
                }
                if (!visible)
                    return false;
                string title;
                Option? option;
                uint state_value;
                model.get (iter, Column.TITLE, out title, Column.OPTION, out option, Column.STATE, out state_value);
                var accessible = table.ref_at (row++, 0);
                if (accessible != null) {
                    accessible.set_name (_("%s actions").printf (title));
                    accessible.set_description (option != null ? action_label (option) :
                        (((FeatureState) state_value & FeatureState.QUEUED) != 0 ?
                            _("Changes queued in this feature") : _("No changes queued in this feature")));
                }
                return false;
            });
        }

        private string action_label (Option option) {
            switch (option.action) {
                case PlanAction.APPLY: return option.is_install ? _("Install") : _("Apply");
                case PlanAction.REMOVE: return _("Remove");
                default: return _("Keep unchanged");
            }
        }

        private void update_selection () {
            if (changing_branch)
                return;
            if (busy && open_action_row != null)
                action_menu.popdown ();
            Gtk.TreeIter root;
            if (choices.get_iter_first (out root))
                update_feature_row (root);
            uint selected = 0;
            uint unavailable = 0;
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                if (option.action != PlanAction.KEEP) {
                    selected++;
                    if (option.action == PlanAction.APPLY ? !option.can_apply : !option.can_remove)
                        unavailable++;
                }
            }
            reset_button.sensitive = !busy && selected > 0;
            selected_label.label = selected == 0 ? _("No changes selected")
                : ngettext ("%u change selected", "%u changes selected", selected).printf (selected);
            if (unavailable > 0)
                selected_label.label += _(" (%u unavailable)").printf (unavailable);
            selected_label.tooltip_text = selected_label.label;
            review_button.sensitive = !busy && selected > 0;
            name_choice_actions ();
            update_details ();
        }

        private void update_details () {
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
                details_label.label = _("Select a feature to see its details.");
                return;
            }
            if (option == null) {
                var title = category == "all" ? "WinQ4" : category_name (category);
                details_label.set_markup (Markup.printf_escaped ("<b>%s</b>\n\n%s", title,
                    _("Choose an action for the entire feature, or expand it to choose changes individually.")));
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
            string desired = option.desired;
            if (option.action == PlanAction.REMOVE)
                desired = option.requires_admin ? _("Removed from the system.") : _("Removed from your account.");
            string details = option.action == PlanAction.REMOVE ? option.removal_details : option.details;
            details_label.set_markup (Markup.printf_escaped ("<b>%s</b>%s\n\n%s\n%s\n\n" +
                "<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n<b>%s</b>\n%s\n\n%s",
                option.feature_name, description, status, _("Selected action: %s").printf (action_label (option)),
                _("Current"), option.current, _("Desired"), desired,
                _("Applies to"), scope, _("Risk"), option.risk, details));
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
