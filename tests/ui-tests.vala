private WinQ4.Application application;

private WinQ4.Option settings_option (string id, string category, string entries,
                                       string dependencies = "[]",
                                       string details = "Changes the named test preferences.") throws GLib.Error {
    var parser = new Json.Parser ();
    parser.load_from_data ("""
        {
          "id": "%s", "title": "%s choice", "description": "Test preference",
          "category": "%s", "scope": "Your account", "risk": "Test memory settings",
          "desired": "Test target", "details": "%s",
          "requires_admin": false, "dependencies": %s,
          "operation": {"kind": "settings", "settings": %s}
        }
    """.printf (id, id, category, details, dependencies, entries));
    return new WinQ4.Option (parser.get_root ().get_object ());
}

private WinQ4.Catalogue fixture_catalogue (string desktop_details = "Changes the named test preferences.") throws GLib.Error {
    var settings = new GLib.Settings ("com.rispeng.WinQ4");
    settings.reset ("window-width");
    settings.reset ("window-height");
    settings.reset ("window-maximised");
    string default_width = settings.get_int ("window-width").to_string ();
    var catalogue = new WinQ4.Catalogue ();
    catalogue.options.remove_all ();
    catalogue.options.append (settings_option ("desktop", "desktop", """
      [{"schema":"com.rispeng.WinQ4","key":"window-width","value":"1111"}]
    """, "[]", desktop_details));
    catalogue.options.append (settings_option ("matching", "desktop", """
      [{"schema":"com.rispeng.WinQ4","key":"window-width","value":"%s"}]
    """.printf (default_width)));
    catalogue.options.append (settings_option ("unavailable", "desktop", """
      [{"schema":"com.rispeng.MissingTestSchema","key":"missing","value":"true"}]
    """));
    catalogue.options.append (settings_option ("appearance", "appearance", """
      [{"schema":"com.rispeng.WinQ4","key":"window-width","value":"%s"},
       {"schema":"com.rispeng.WinQ4","key":"window-height","value":"999"}]
    """.printf (default_width)));
    catalogue.options.append (settings_option ("browser", "browsers", """
      [{"schema":"com.rispeng.WinQ4","key":"window-height","value":"900"}]
    """));
    catalogue.options.append (settings_option ("application", "applications", """
      [{"schema":"com.rispeng.WinQ4","key":"window-maximised","value":"true"}]
    """, "[\"desktop\"]"));
    detect_options (catalogue);
    return catalogue;
}

private void detect_options (WinQ4.Catalogue catalogue) throws GLib.Error {
    bool done = false;
    GLib.Error? failure = null;
    catalogue.detect_all.begin (null, (object, result) => {
        try {
            catalogue.detect_all.end (result);
        } catch (GLib.Error error) {
            failure = error;
        }
        done = true;
    });
    while (!done)
        GLib.MainContext.default ().iteration (true);
    if (failure != null)
        throw failure;
}

private Gtk.Menu choice_actions (Gtk.TreeView tree, string row) {
    tree.row_activated (new Gtk.TreePath.from_string (row), tree.get_column (0));
    unowned GLib.List<Gtk.Menu> menus = Gtk.Menu.get_for_attach_widget (tree);
    assert (menus.length () == 1);
    var menu = menus.nth_data (0);
    assert (menu.visible);
    return menu;
}

private Gtk.MenuItem menu_action (Gtk.Menu menu, string label) {
    foreach (var item in menu.get_children ()) {
        if (item.get_accessible ().get_name () == label)
            return (Gtk.MenuItem) item;
    }
    assert_not_reached ();
}

private void bulk_selection () {
    try {
        var catalogue = fixture_catalogue ();
        var window = new WinQ4.Window (application, catalogue);
        var bulk = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "bulk_button");
        var categories = (Gtk.ComboBoxText) window.get_template_child (typeof (WinQ4.Window), "category_filter");
        var filter = (Gtk.ComboBoxText) window.get_template_child (typeof (WinQ4.Window), "status_filter");
        var selected = (Gtk.Label) window.get_template_child (typeof (WinQ4.Window), "selected_label");
        bulk.clicked ();
        assert (((WinQ4.Option) catalogue.options.get_item (0)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (1)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (2)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (3)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (4)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (5)).action == WinQ4.PlanAction.APPLY);
        assert (selected.label == "4 changes selected");
        categories.set_active_id ("browsers");
        bulk.clicked ();
        assert (((WinQ4.Option) catalogue.options.get_item (4)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (0)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (3)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (5)).action == WinQ4.PlanAction.APPLY);
        assert (selected.label == "3 changes selected");
        categories.set_active_id ("all");
        filter.active = 2;
        assert (!bulk.sensitive);
        assert (((WinQ4.Option) catalogue.options.get_item (1)).action == WinQ4.PlanAction.KEEP);
        assert (selected.label == "3 changes selected");
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI selection test failed: %s", error.message);
    }
}

private void search_and_status () {
    try {
        var catalogue = fixture_catalogue ();
        var window = new WinQ4.Window (application, catalogue);
        var search = (Gtk.SearchEntry) window.get_template_child (typeof (WinQ4.Window), "search_entry");
        var filter = (Gtk.ComboBoxText) window.get_template_child (typeof (WinQ4.Window), "status_filter");
        var shown = (Gtk.Label) window.get_template_child (typeof (WinQ4.Window), "shown_label");
        var bulk = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "bulk_button");
        assert (shown.label == "6 settings shown");
        filter.active = 1;
        assert (shown.label == "4 settings shown");
        search.text = "APPEARANCE";
        search.search_changed ();
        assert (shown.label == "1 setting shown");
        assert (bulk.sensitive);
        bulk.clicked ();
        search.text = "";
        search.search_changed ();
        filter.active = 3;
        assert (shown.label == "1 setting shown");
        assert (!bulk.sensitive);
        assert (((WinQ4.Option) catalogue.options.get_item (3)).action == WinQ4.PlanAction.APPLY);
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI filter test failed: %s", error.message);
    }
}

private void keep_unavailable_choice () {
    try {
        var catalogue = fixture_catalogue ();
        var option = (WinQ4.Option) catalogue.options.get_item (2);
        option.action = WinQ4.PlanAction.APPLY;
        var window = new WinQ4.Window (application, catalogue);
        var filter = (Gtk.ComboBoxText) window.get_template_child (typeof (WinQ4.Window), "status_filter");
        var tree = (Gtk.TreeView) window.get_template_child (typeof (WinQ4.Window), "option_tree");
        filter.active = 3;
        window.present ();
        var menu = choice_actions (tree, "0:0");
        assert (!menu_action (menu, "Apply").sensitive);
        assert (!menu_action (menu, "Remove").sensitive);
        var keep = menu_action (menu, "Keep unchanged");
        assert (keep.sensitive);
        menu.activate_item (keep, true);
        assert (option.action == WinQ4.PlanAction.KEEP);
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI unavailable selection test failed: %s", error.message);
    }
}

private void inspect_without_queuing () {
    try {
        var catalogue = fixture_catalogue ();
        var paths = new GLib.StringBuilder ();
        for (int i = 0; i < 24; i++)
            paths.append_printf ("/etc/winq4/preferences/setting-%02d.conf ", i);
        catalogue.options.append (settings_option ("configuration", "desktop", """
            [{"schema":"com.rispeng.WinQ4","key":"window-width","value":"1111"}]
        """, "[]", paths.str));
        var window = new WinQ4.Window (application, catalogue);
        var tree = (Gtk.TreeView) window.get_template_child (typeof (WinQ4.Window), "option_tree");
        var details = (Gtk.Label) window.get_template_child (typeof (WinQ4.Window), "details_label");
        var review = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "review_button");
        var scroller = (Gtk.ScrolledWindow) window.get_template_child (typeof (WinQ4.Window), "details_scroller");
        var scroll = scroller.get_vadjustment ();
        var table = (Atk.Table) tree.get_accessible ();
        assert (table.ref_at (1, 0).get_name () == "desktop choice actions");
        var category_path = new Gtk.TreePath.from_string ("0");
        tree.collapse_row (category_path);
        tree.expand_row (category_path, false);
        assert (table.ref_at (1, 0).get_name () == "desktop choice actions");
        tree.set_cursor (new Gtk.TreePath.from_string ("0:3"), tree.expander_column, false);
        window.set_default_size (360, 520);
        window.present ();
        assert (details.get_text ().contains ("configuration choice"));
        while (scroll.upper <= scroll.page_size)
            GLib.MainContext.default ().iteration (true);
        scroll.value = scroll.upper;
        assert (scroll.value > 0);
        tree.set_cursor (new Gtk.TreePath.from_string ("0:1"), tree.expander_column, false);
        assert (scroll.value == 0);
        assert (details.get_text ().contains ("matching choice"));
        assert (details.get_text ().contains ("Current"));
        assert (details.get_text ().contains ("Desired"));
        assert (!review.sensitive);

        tree.set_cursor (new Gtk.TreePath.from_string ("0:0"), tree.expander_column, false);
        assert (details.get_text ().contains ("desktop choice"));
        assert (!review.sensitive);
        assert (table.ref_at (1, 0).get_description () == "Keep unchanged");
        var menu = choice_actions (tree, "0:0");
        var apply = menu_action (menu, "Apply");
        assert (apply.sensitive);
        assert (!menu_action (menu, "Remove").sensitive);
        menu.activate_item (apply, true);
        assert (((WinQ4.Option) catalogue.options.get_item (0)).action == WinQ4.PlanAction.APPLY);
        assert (table.ref_at (1, 0).get_description () == "Apply");
        assert (review.sensitive);
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI details test failed: %s", error.message);
    }
}

private void remove_user_flatpak_from_menu () {
    string? fixture = null;
    string? mock_flatpak = null;
    string? previous_path = GLib.Environment.get_variable ("PATH");
    try {
        fixture = GLib.DirUtils.make_tmp ("winq4-ui-flatpak-XXXXXX");
        mock_flatpak = GLib.Path.build_filename (fixture, "flatpak");
        GLib.FileUtils.set_contents (mock_flatpak, "#!/bin/sh\n" + """
            if [ "$1" = list ]; then
                case " $* " in
                    *" --user "*" --columns=ref "*)
                        printf '%s\n' io.github.flattool.Warehouse/x86_64/stable
                        exit 0 ;;
                    *" --columns=application "*)
                        printf '%s\n' io.github.flattool.Warehouse it.mijorus.smile
                        exit 0 ;;
                esac
            fi
            exit 2
        """);
        assert (GLib.FileUtils.chmod (mock_flatpak, 0700) == 0);
        GLib.Environment.set_variable ("PATH", fixture + ":" + (previous_path ?? "/usr/bin:/bin"), true);
        var catalogue = new WinQ4.Catalogue ();
        WinQ4.Option? warehouse = null;
        WinQ4.Option? smile = null;
        for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
            var option = (WinQ4.Option) catalogue.options.get_item (i);
            if (option.id == "flatpak-io-github-flattool-warehouse")
                warehouse = option;
            else if (option.id == "flatpak-it-mijorus-smile")
                smile = option;
        }
        assert (warehouse != null && smile != null);
        catalogue.options.remove_all ();
        catalogue.options.append (warehouse);
        catalogue.options.append (smile);
        detect_options (catalogue);
        var window = new WinQ4.Window (application, catalogue);
        var tree = (Gtk.TreeView) window.get_template_child (typeof (WinQ4.Window), "option_tree");
        var button = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "review_button");
        window.present ();
        var menu = choice_actions (tree, "0:1");
        assert (!menu_action (menu, "Remove").sensitive);
        assert (!button.sensitive);
        menu.popdown ();

        menu = choice_actions (tree, "0:0");
        assert (!menu_action (menu, "Install").sensitive);
        var remove = menu_action (menu, "Remove");
        assert (remove.sensitive);
        menu.activate_item (remove, true);
        assert (warehouse.action == WinQ4.PlanAction.REMOVE);
        assert (smile.action == WinQ4.PlanAction.KEEP);
        assert (button.sensitive);
        button.clicked ();
        var pages = (Gtk.Stack) window.get_template_child (typeof (WinQ4.Window), "page_stack");
        var review = (WinQ4.ReviewPage) pages.get_child_by_name ("review");
        assert (pages.visible_child_name == "review");
        var changes = (Gtk.Box) review.get_template_child (typeof (WinQ4.ReviewPage), "changes_group");
        assert (changes.get_children ().length () == 1);
        var removal = (Gtk.Expander) changes.get_children ().nth_data (0);
        assert (((Gtk.Label) removal.label_widget).get_text () == "Remove Warehouse");
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI removal menu test failed: %s", error.message);
    } finally {
        if (previous_path != null)
            GLib.Environment.set_variable ("PATH", previous_path, true);
        else
            GLib.Environment.unset_variable ("PATH");
        if (mock_flatpak != null)
            GLib.FileUtils.remove (mock_flatpak);
        if (fixture != null)
            GLib.DirUtils.remove (fixture);
    }
}

private void global_review () {
    try {
        var catalogue = fixture_catalogue ();
        ((WinQ4.Option) catalogue.options.get_item (5)).action = WinQ4.PlanAction.APPLY;
        var window = new WinQ4.Window (application, catalogue);
        var categories = (Gtk.ComboBoxText) window.get_template_child (typeof (WinQ4.Window), "category_filter");
        var button = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "review_button");
        var pages = (Gtk.Stack) window.get_template_child (typeof (WinQ4.Window), "page_stack");
        categories.set_active_id ("appearance");
        assert (button.sensitive);
        button.clicked ();
        assert (pages.visible_child_name == "review");
        bool refreshed_while_reviewing = false;
        window.notify["busy"].connect (() => refreshed_while_reviewing = true);
        window.refresh.begin ();
        assert (!refreshed_while_reviewing);
        var review = (WinQ4.ReviewPage) pages.get_child_by_name ("review");
        var changes = (Gtk.Box) review.get_template_child (typeof (WinQ4.ReviewPage), "changes_group");
        assert (changes.get_children ().length () == 2);
        var dependency = (Gtk.Expander) changes.get_children ().nth_data (0);
        assert (((Gtk.Label) dependency.label_widget).get_text () == "desktop choice");
        assert (((Gtk.Label) dependency.get_child ()).get_text ().contains ("Required dependency"));
        var back = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "back_button");
        back.clicked ();
        assert (pages.visible_child_name == "preferences");
        assert (((WinQ4.Option) catalogue.options.get_item (5)).action == WinQ4.PlanAction.APPLY);
        window.present ();
        button.clicked ();
        bool closed = false;
        window.destroy.connect (() => closed = true);
        var cancel = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "close_button");
        cancel.clicked ();
        while (!closed)
            GLib.MainContext.default ().iteration (true);
        assert (((WinQ4.Option) catalogue.options.get_item (5)).action == WinQ4.PlanAction.APPLY);
        var settings = new GLib.Settings ("com.rispeng.WinQ4");
        assert (!settings.get_boolean ("window-maximised"));
    } catch (GLib.Error error) {
        GLib.error ("UI review test failed: %s", error.message);
    }
}

private void apply_and_verify () {
    try {
        var catalogue = fixture_catalogue ();
        var option = (WinQ4.Option) catalogue.options.get_item (0);
        option.action = WinQ4.PlanAction.APPLY;
        var review = new WinQ4.ReviewPage (catalogue);
        review.review_plan (new WinQ4.ChangePlan (catalogue));
        var apply = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "apply_button");
        var heading = (Gtk.Label) review.get_template_child (typeof (WinQ4.ReviewPage), "heading");
        var progress = (Gtk.ProgressBar) review.get_template_child (typeof (WinQ4.ReviewPage), "progress_bar");
        var close = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "close_button");
        var output_frame = (Gtk.Frame) review.get_template_child (typeof (WinQ4.ReviewPage), "output_frame");
        var output = (Gtk.TextView) review.get_template_child (typeof (WinQ4.ReviewPage), "output_view");
        var results = (Gtk.Frame) review.get_template_child (typeof (WinQ4.ReviewPage), "results_frame");
        var window = new Gtk.Window (Gtk.WindowType.TOPLEVEL);
        window.add (review);
        window.present ();
        assert (!progress.get_parent ().visible);
        assert (!output_frame.get_mapped ());
        assert (!output.editable);
        bool done = false;
        bool saw_output_while_running = false;
        bool close_requested = false;
        output.buffer.changed.connect (() => {
            if (!review.running || output.buffer.text.strip () == "")
                return;
            assert (output_frame.get_mapped () && output.get_mapped ());
            assert (!results.get_mapped ());
            saw_output_while_running = true;
        });
        review.close_requested.connect (() => close_requested = true);
        review.finished.connect (() => done = true);
        apply.clicked ();
        while (!done)
            GLib.MainContext.default ().iteration (true);
        assert (!review.running);
        assert (heading.label == "Changes complete");
        assert (progress.get_parent ().visible);
        assert (progress.fraction == 1.0);
        assert (saw_output_while_running);
        assert (output.get_mapped () && results.get_mapped ());
        assert (output.buffer.text.contains ("Applied and verified."));
        assert (option.state == WinQ4.OptionState.MATCHING);
        assert (option.action == WinQ4.PlanAction.KEEP);
        assert (new GLib.Settings ("com.rispeng.WinQ4").get_int ("window-width") == 1111);
        assert (close.visible);
        close.clicked ();
        assert (close_requested);
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI apply test failed: %s", error.message);
    }
}

private void stop_after_current () {
    try {
        var catalogue = fixture_catalogue ();
        var first = (WinQ4.Option) catalogue.options.get_item (0);
        var second = (WinQ4.Option) catalogue.options.get_item (4);
        first.action = WinQ4.PlanAction.APPLY;
        second.action = WinQ4.PlanAction.APPLY;
        var review = new WinQ4.ReviewPage (catalogue);
        review.review_plan (new WinQ4.ChangePlan (catalogue));
        var stop = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "stop_button");
        first.output.connect (() => stop.clicked ());
        var apply = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "apply_button");
        var heading = (Gtk.Label) review.get_template_child (typeof (WinQ4.ReviewPage), "heading");
        var retry = (Gtk.Button) review.get_template_child (typeof (WinQ4.ReviewPage), "retry_button");
        var progress = (Gtk.ProgressBar) review.get_template_child (typeof (WinQ4.ReviewPage), "progress_bar");
        bool done = false;
        review.finished.connect (() => done = true);
        apply.clicked ();
        while (!done)
            GLib.MainContext.default ().iteration (true);
        assert (heading.label == "Stopped");
        assert (progress.fraction == 0.5);
        assert (first.action == WinQ4.PlanAction.KEEP);
        assert (first.state == WinQ4.OptionState.MATCHING);
        assert (second.action == WinQ4.PlanAction.APPLY);
        assert (second.state == WinQ4.OptionState.DIFFERENT);
        var settings = new GLib.Settings ("com.rispeng.WinQ4");
        assert (settings.get_int ("window-height") == settings.get_default_value ("window-height").get_int32 ());
        assert (retry.visible);
        retry.clicked ();
        assert (heading.label == "Review changes");
        var pending = (Gtk.Box) review.get_template_child (typeof (WinQ4.ReviewPage), "changes_group");
        assert (pending.get_children ().length () == 1);
    } catch (GLib.Error error) {
        GLib.error ("UI stop test failed: %s", error.message);
    }
}

private void narrow_navigation () {
    try {
        var catalogue = fixture_catalogue ("Read /usr/local/share/miubian/configuration/this-is-a-long-unbroken-configuration-path-used-to-check-that-technical-details-fit-the-narrow-window.toml");
        var window = new WinQ4.Window (application, catalogue);
        assert (window.decorated);
        assert (window.get_titlebar () == null);
        window.set_default_size (360, 760);
        var search = (Gtk.SearchEntry) window.get_template_child (typeof (WinQ4.Window), "search_entry");
        search.text = "long-unbroken";
        search.search_changed ();
        bool allocated = false;
        window.add_tick_callback (() => {
            if (window.get_allocated_width () <= 1)
                return GLib.Source.CONTINUE;
            allocated = true;
            return GLib.Source.REMOVE;
        });
        window.present ();
        while (!allocated)
            GLib.MainContext.default ().iteration (true);
        var review = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "review_button");
        assert (window.get_allocated_width () <= 360);
        int x;
        int y;
        assert (review.translate_coordinates (window, 0, 0, out x, out y));
        assert (x >= 0 && x + review.get_allocated_width () <= window.get_allocated_width ());
        ((WinQ4.Option) catalogue.options.get_item (0)).action = WinQ4.PlanAction.APPLY;
        review.clicked ();
        var pages = (Gtk.Stack) window.get_template_child (typeof (WinQ4.Window), "page_stack");
        var review_page = (WinQ4.ReviewPage) pages.get_child_by_name ("review");
        var apply = (Gtk.Button) review_page.get_template_child (typeof (WinQ4.ReviewPage), "apply_button");
        allocated = false;
        window.add_tick_callback (() => {
            if (apply.get_allocated_width () <= 1)
                return GLib.Source.CONTINUE;
            allocated = true;
            return GLib.Source.REMOVE;
        });
        while (!allocated)
            GLib.MainContext.default ().iteration (true);
        assert (window.get_allocated_width () <= 360);
        Gtk.Button[] controls = {
            (Gtk.Button) review_page.get_template_child (typeof (WinQ4.ReviewPage), "back_button"),
            apply,
            (Gtk.Button) review_page.get_template_child (typeof (WinQ4.ReviewPage), "close_button")
        };
        foreach (var control in controls) {
            assert (control.translate_coordinates (window, 0, 0, out x, out y));
            assert (x >= 0 && x + control.get_allocated_width () <= window.get_allocated_width ());
        }
        window.destroy ();
    } catch (GLib.Error error) {
        GLib.error ("UI narrow navigation test failed: %s", error.message);
    }
}

int main (string[] args) {
    string runtime;
    try {
        runtime = GLib.DirUtils.make_tmp ("winq4-ui-runtime-XXXXXX");
    } catch (GLib.Error error) {
        GLib.error ("Could not create the UI test runtime: %s", error.message);
    }
    GLib.Environment.set_variable ("XDG_RUNTIME_DIR", runtime, true);
    GLib.Test.init (ref args);
    Gtk.init (ref args);
    application = new WinQ4.Application ();
    try {
        application.register ();
    } catch (GLib.Error error) {
        GLib.error ("Could not register the UI test application: %s", error.message);
    }
    GLib.Test.add_func ("/ui/bulk-selection-retains-hidden-choices", bulk_selection);
    GLib.Test.add_func ("/ui/search-and-status-filter", search_and_status);
    GLib.Test.add_func ("/ui/keep-unavailable-choice", keep_unavailable_choice);
    GLib.Test.add_func ("/ui/inspect-without-queuing", inspect_without_queuing);
    GLib.Test.add_func ("/ui/remove-only-user-flatpak-from-menu", remove_user_flatpak_from_menu);
    GLib.Test.add_func ("/ui/global-review-resolves-dependencies-and-can-be-canceled", global_review);
    GLib.Test.add_func ("/ui/apply-and-verify", apply_and_verify);
    GLib.Test.add_func ("/ui/stop-after-current-and-review-remaining", stop_after_current);
    GLib.Test.add_func ("/ui/narrow-navigation-and-footer", narrow_navigation);
    int result = GLib.Test.run ();
    GLib.DirUtils.remove (runtime);
    return result;
}
