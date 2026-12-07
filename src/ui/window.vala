namespace WinQ4 {
    private class FeatureActionRenderer : Gtk.CellRenderer {
        private Gtk.Button button = new Gtk.Button ();
        private Gtk.CellRendererPixbuf icon = new Gtk.CellRendererPixbuf ();
        public string icon_name { set { icon.icon_name = value; } }
        public bool pending { private get; set; }

        construct {
            set_fixed_size (32, 18);
        }

        public override void render (Cairo.Context cr, Gtk.Widget widget, Gdk.Rectangle background_area,
                                     Gdk.Rectangle cell_area, Gtk.CellRendererState flags) {
            bool rtl = widget.get_direction () == Gtk.TextDirection.RTL;
            int left = cell_area.x + 1;
            int top = cell_area.y + (cell_area.height - 18) / 2;
            var style = button.get_style_context ();
            style.save ();
            style.set_state (sensitive ? Gtk.StateFlags.NORMAL : Gtk.StateFlags.INSENSITIVE);
            style.render_background (cr, left, top, 30, 18);
            style.render_frame (cr, left, top, 30, 18);
            style.render_arrow (cr, Math.PI, left + (rtl ? 3 : 21), top + 5, 8);
            style.restore ();
            Gdk.Rectangle icon_area = { left + (rtl ? 11 : 3), top + 1, 16, 16 };
            icon.sensitive = sensitive && pending;
            icon.render (cr, button, icon_area, icon_area, flags & ~Gtk.CellRendererState.SELECTED);
        }
    }

    [GtkTemplate (ui = "/com/rispeng/WinQ4/ui/window.ui")]
    public class Window : Gtk.ApplicationWindow {
        [GtkChild] private unowned Gtk.Stack page_stack;
        [GtkChild] private unowned Gtk.Label detection_label;
        [GtkChild] private unowned Gtk.Paned choice_panes;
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
        private Gtk.Menu action_menu;
        private bool changing_branch;
        private Option? detailed_option;
        private string? detailed_category;

        private enum Column { TITLE, CATEGORY, OPTION, ACTION_ICON, ACTION_SENSITIVE, ACTION_PENDING, STATE }
        private enum FeatureAction { INSTALL, INSTALL_ALL, UNAVAILABLE }

        [Flags]
        private enum FeatureState {
            NONE = 0,
            LOCAL,
            CAN_INSTALL,
            CAN_EXCLUDE,
            QUEUED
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
            choices = new Gtk.TreeStore (7, typeof (string), typeof (string), typeof (Option),
                typeof (string), typeof (bool), typeof (bool), typeof (uint));
            option_tree.model = choices;
            option_tree.headers_visible = false;

            action_button = new FeatureActionRenderer ();
            var text = new Gtk.CellRendererText ();
            feature_column = new Gtk.TreeViewColumn ();
            feature_column.title = _("Feature");
            feature_column.expand = true;
            feature_column.spacing = 2;
            feature_column.pack_start (action_button, false);
            feature_column.add_attribute (action_button, "icon-name", Column.ACTION_ICON);
            feature_column.add_attribute (action_button, "sensitive", Column.ACTION_SENSITIVE);
            feature_column.add_attribute (action_button, "pending", Column.ACTION_PENDING);
            feature_column.pack_start (text, true);
            feature_column.add_attribute (text, "text", Column.TITLE);
            option_tree.append_column (feature_column);
            option_tree.expander_column = feature_column;

            action_menu = new Gtk.Menu ();
            action_menu.attach_to_widget (option_tree, null);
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
                Gdk.Rectangle cell = action_area (path);
                if (event.x < cell.x || event.x >= cell.x + cell.width)
                    return false;
                return show_action_menu (path);
            });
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

        private Gdk.Rectangle action_area (Gtk.TreePath path) {
            Gdk.Rectangle cell;
            option_tree.get_cell_area (path, feature_column, out cell);
            int width;
            action_button.get_fixed_size (out width, null);
            if (option_tree.get_direction () == Gtk.TextDirection.RTL)
                cell.x += cell.width - width;
            cell.width = width;
            return cell;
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

            option_tree.grab_focus ();
            option_tree.set_cursor (path, feature_column, false);
            foreach (var child in action_menu.get_children ())
                child.destroy ();

            FeatureAction[] actions = { FeatureAction.INSTALL, FeatureAction.INSTALL_ALL, FeatureAction.UNAVAILABLE };
            string[] labels = { _("Will be installed on local hard drive"),
                _("Entire feature will be installed on local hard drive"), _("Entire feature will be unavailable") };
            string[] icons = { "drive-harddisk-symbolic", "drive-harddisk", "window-close-symbolic" };
            Gtk.MenuItem? current_item = null;
            for (int i = 0; i < actions.length; i++) {
                var action = actions[i];
                if (action == FeatureAction.UNAVAILABLE)
                    action_menu.append (new Gtk.SeparatorMenuItem ());
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                row.pack_start (new Gtk.Image.from_icon_name (icons[i], Gtk.IconSize.MENU), false, false);
                row.pack_start (new Gtk.Label (labels[i]), false, false);
                var item = new Gtk.MenuItem ();
                item.add (row);
                item.get_accessible ().set_name (labels[i]);
                item.sensitive = action == FeatureAction.UNAVAILABLE ? can_exclude :
                    can_install && (action == FeatureAction.INSTALL_ALL || option != null);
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
            action_menu.show_all ();
            var trigger = Gtk.get_current_event ();
            if (trigger == null) {
                trigger = new Gdk.Event (Gdk.EventType.KEY_PRESS);
                trigger.set_device (get_display ().get_default_seat ().get_keyboard ());
            }
            action_menu.popup_at_rect (tree_window, action_area (path), Gdk.Gravity.SOUTH_WEST, Gdk.Gravity.NORTH_WEST, trigger);
            if (trigger.type == Gdk.EventType.KEY_PRESS && current_item != null)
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
            } else if (option.can_apply) {
                option.action = PlanAction.APPLY;
            } else if (option.action == PlanAction.REMOVE && option.state == OptionState.MATCHING) {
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
            } else {
                Gtk.TreeIter child;
                if (choices.iter_children (out child, iter)) {
                    do {
                        state |= update_feature_row (child);
                    } while (choices.iter_next (ref child));
                }
                if ((state & FeatureState.QUEUED) != 0)
                    state |= FeatureState.CAN_EXCLUDE;
                else
                    state &= ~FeatureState.CAN_EXCLUDE;
            }
            var icon = (state & FeatureState.LOCAL) != 0 ? "drive-harddisk-symbolic" : "window-close-symbolic";
            choices.set (iter, Column.ACTION_ICON, icon, Column.ACTION_SENSITIVE, !busy,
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
