private WinQ4.Application application;
private const string INSTALL_FEATURE = "Will be installed on local hard drive";
private const string INSTALL_BRANCH = "Entire feature will be installed on local hard drive";
private const string EXCLUDE_FEATURE = "Entire feature will be unavailable";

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
    assert (menu.get_mapped ());
    return menu;
}

private Gtk.MenuItem menu_action (Gtk.Menu menu, string label) {
    foreach (var item in menu.get_children ()) {
        if (item.get_accessible ().get_name () == label)
            return (Gtk.MenuItem) item;
    }
    assert_not_reached ();
}

private int row_action_glyph (Gtk.TreeView tree, Gtk.CellRenderer renderer, string row) {
    var path = new Gtk.TreePath.from_string (row);
    Gtk.TreeIter iter;
    assert (tree.model.get_iter (out iter, path));
    tree.get_column (0).cell_set_cell_data (tree.model, iter, tree.model.iter_has_child (iter), tree.is_row_expanded (path));
    int glyph;
    renderer.get ("glyph", out glyph);
    return glyph;
}

private void branch_selection () {
    try {
        var catalogue = fixture_catalogue ();
        var appearance_choice = settings_option ("appearance-display", "appearance", """
          [{"schema":"com.rispeng.WinQ4","key":"window-maximised","value":"true"}]
        """);
        catalogue.options.append (appearance_choice);
        detect_options (catalogue);
        var window = new WinQ4.Window (application, catalogue);
        var tree = (Gtk.TreeView) window.get_template_child (typeof (WinQ4.Window), "option_tree");
        var reset = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "reset_button");
        var selected = (Gtk.Label) window.get_template_child (typeof (WinQ4.Window), "selected_label");
        window.present ();
        tree.expand_all ();
        assert (!tree.headers_visible);
        assert (tree.get_columns ().length () == 1);
        var menu = choice_actions (tree, "0:0:0");
        var install_leaf = menu_action (menu, INSTALL_FEATURE);
        assert (install_leaf.sensitive);
        assert (!menu_action (menu, INSTALL_BRANCH).sensitive);
        menu.activate_item (install_leaf, true);
        var column = tree.get_column (0);
        Gtk.CellRenderer? action_renderer = null;
        foreach (var renderer in column.get_cells ()) {
            if (renderer.get_class ().find_property ("menu-open") != null)
                action_renderer = renderer;
        }
        assert (action_renderer != null);
        int unavailable_glyph = row_action_glyph (tree, action_renderer, "0:1");
        int individual_glyph = row_action_glyph (tree, action_renderer, "0:0:0");
        assert (individual_glyph != unavailable_glyph);
        assert (row_action_glyph (tree, action_renderer, "0:0") == individual_glyph);
        assert (row_action_glyph (tree, action_renderer, "0") == individual_glyph);

        for (int child = 0; child < 2; child++) {
            string row = "0:1:%d".printf (child);
            menu = choice_actions (tree, row);
            assert (!menu_action (menu, INSTALL_BRANCH).sensitive);
            install_leaf = menu_action (menu, INSTALL_FEATURE);
            assert (install_leaf.sensitive);
            menu.activate_item (install_leaf, true);
            assert (row_action_glyph (tree, action_renderer, row) == individual_glyph);
            if (child == 0)
                assert (row_action_glyph (tree, action_renderer, "0:1") == individual_glyph);
        }
        int entire_glyph = row_action_glyph (tree, action_renderer, "0:1");
        assert (entire_glyph != individual_glyph && entire_glyph != unavailable_glyph);
        assert (row_action_glyph (tree, action_renderer, "0") == individual_glyph);

        menu = choice_actions (tree, "0");
        Gtk.TreeIter root;
        assert (tree.model.get_iter_first (out root));
        column.cell_set_cell_data (tree.model, root, true, true);
        bool menu_open;
        action_renderer.get ("menu-open", out menu_open);
        assert (menu_open);
        assert (!menu_action (menu, INSTALL_FEATURE).sensitive);
        var install = menu_action (menu, INSTALL_BRANCH);
        assert (install.sensitive);
        assert (menu.get_selected_item () == install);
        menu.activate_item (install, true);
        column.cell_set_cell_data (tree.model, root, true, true);
        action_renderer.get ("menu-open", out menu_open);
        assert (!menu_open);
        assert (((WinQ4.Option) catalogue.options.get_item (0)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (1)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (2)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (3)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (4)).action == WinQ4.PlanAction.APPLY);
        assert (((WinQ4.Option) catalogue.options.get_item (5)).action == WinQ4.PlanAction.APPLY);
        assert (appearance_choice.action == WinQ4.PlanAction.APPLY);
        assert (selected.label == "5 changes selected");
        assert (row_action_glyph (tree, action_renderer, "0") == individual_glyph);
        assert (row_action_glyph (tree, action_renderer, "0:0") == individual_glyph);
        assert (tree.collapse_row (new Gtk.TreePath.from_string ("0:1")));
        assert (row_action_glyph (tree, action_renderer, "0:1") == entire_glyph);

        menu = choice_actions (tree, "0:1");
        var exclude = menu_action (menu, EXCLUDE_FEATURE);
        assert (exclude.sensitive);
        menu.activate_item (exclude, true);
        assert (((WinQ4.Option) catalogue.options.get_item (3)).action == WinQ4.PlanAction.KEEP);
        assert (((WinQ4.Option) catalogue.options.get_item (4)).action == WinQ4.PlanAction.APPLY);
        assert (appearance_choice.action == WinQ4.PlanAction.KEEP);
        assert (selected.label == "3 changes selected");
        assert (row_action_glyph (tree, action_renderer, "0:1") == unavailable_glyph);
        assert (row_action_glyph (tree, action_renderer, "0") == individual_glyph);

        assert (reset.sensitive);
        reset.clicked ();
        for (uint i = 0; i < catalogue.options.get_n_items (); i++)
            assert (((WinQ4.Option) catalogue.options.get_item (i)).action == WinQ4.PlanAction.KEEP);
        assert (!reset.sensitive);
        assert (row_action_glyph (tree, action_renderer, "0") == individual_glyph);

        var settings = new GLib.Settings ("com.rispeng.WinQ4");
        settings.set_int ("window-height", 999);
        detect_options (catalogue);
        assert (row_action_glyph (tree, action_renderer, "0:1") == individual_glyph);
        assert (tree.expand_row (new Gtk.TreePath.from_string ("0:1"), false));
        menu = choice_actions (tree, "0:1:1");
        menu.activate_item (menu_action (menu, INSTALL_FEATURE), true);
        assert (row_action_glyph (tree, action_renderer, "0:1") == entire_glyph);
        settings.set_boolean ("window-maximised", true);
        detect_options (catalogue);
        assert (selected.label == "No changes selected");
        assert (row_action_glyph (tree, action_renderer, "0:1") == entire_glyph);
        assert (row_action_glyph (tree, action_renderer, "0:1:0") == individual_glyph);
        assert (row_action_glyph (tree, action_renderer, "0:1:1") == individual_glyph);
        window.destroy ();
        settings.reset ("window-height");
        settings.reset ("window-maximised");
    } catch (GLib.Error error) {
        GLib.error ("UI branch selection test failed: %s", error.message);
    }
}

private void omit_unavailable_choice () {
    try {
        var catalogue = fixture_catalogue ();
        var option = (WinQ4.Option) catalogue.options.get_item (2);
        option.action = WinQ4.PlanAction.APPLY;
        var window = new WinQ4.Window (application, catalogue);
        var tree = (Gtk.TreeView) window.get_template_child (typeof (WinQ4.Window), "option_tree");
        window.present ();
        tree.expand_all ();
        var menu = choice_actions (tree, "0:0:2");
        assert (!menu_action (menu, INSTALL_FEATURE).sensitive);
        assert (!menu_action (menu, INSTALL_BRANCH).sensitive);
        var exclude = menu_action (menu, EXCLUDE_FEATURE);
        assert (exclude.sensitive);
        menu.activate_item (exclude, true);
        assert (option.action == WinQ4.PlanAction.KEEP);
        menu = choice_actions (tree, "0:0:2");
        assert (!menu_action (menu, EXCLUDE_FEATURE).sensitive);
        menu.popdown ();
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
        tree.expand_all ();
        var table = (Atk.Table) tree.get_accessible ();
        assert (table.ref_at (2, 0).get_name ().contains ("desktop choice"));
        var category_path = new Gtk.TreePath.from_string ("0:0");
        tree.collapse_row (category_path);
        tree.expand_row (category_path, false);
        assert (table.ref_at (2, 0).get_name ().contains ("desktop choice"));
        tree.set_cursor (new Gtk.TreePath.from_string ("0:0:3"), tree.expander_column, false);
        window.set_default_size (360, 520);
        window.present ();
        assert (details.get_text ().contains ("configuration choice"));
        while (scroll.upper <= scroll.page_size)
            GLib.MainContext.default ().iteration (true);
        scroll.value = scroll.upper;
        assert (scroll.value > 0);
        tree.set_cursor (new Gtk.TreePath.from_string ("0:0:1"), tree.expander_column, false);
        assert (scroll.value == 0);
        assert (details.get_text ().contains ("matching choice"));
        assert (details.get_text ().contains ("Current"));
        assert (details.get_text ().contains ("Desired"));
        assert (!review.sensitive);

        tree.set_cursor (new Gtk.TreePath.from_string ("0:0:0"), tree.expander_column, false);
        assert (details.get_text ().contains ("desktop choice"));
        assert (!review.sensitive);
        var menu = choice_actions (tree, "0:0:0");
        var apply = menu_action (menu, INSTALL_FEATURE);
        assert (apply.sensitive);
        assert (!menu_action (menu, EXCLUDE_FEATURE).sensitive);
        menu.activate_item (apply, true);
        assert (((WinQ4.Option) catalogue.options.get_item (0)).action == WinQ4.PlanAction.APPLY);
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
        tree.expand_all ();
        var menu = choice_actions (tree, "0:0:1");
        assert (!menu_action (menu, EXCLUDE_FEATURE).sensitive);
        assert (!button.sensitive);
        menu.popdown ();

        menu = choice_actions (tree, "0:0:0");
        assert (!menu_action (menu, INSTALL_FEATURE).sensitive);
        var remove = menu_action (menu, EXCLUDE_FEATURE);
        assert (remove.sensitive);
        menu.activate_item (remove, true);
        assert (warehouse.action == WinQ4.PlanAction.REMOVE);
        assert (smile.action == WinQ4.PlanAction.KEEP);
        assert (button.sensitive);
        menu = choice_actions (tree, "0:0:0");
        var retain = menu_action (menu, INSTALL_FEATURE);
        assert (retain.sensitive);
        menu.activate_item (retain, true);
        assert (warehouse.action == WinQ4.PlanAction.KEEP);
        assert (!button.sensitive);
        menu = choice_actions (tree, "0:0");
        assert (!menu_action (menu, EXCLUDE_FEATURE).sensitive);
        menu.popdown ();
        menu = choice_actions (tree, "0:0:0");
        menu.activate_item (menu_action (menu, EXCLUDE_FEATURE), true);
        menu = choice_actions (tree, "0:0");
        menu.activate_item (menu_action (menu, INSTALL_BRANCH), true);
        assert (warehouse.action == WinQ4.PlanAction.KEEP);
        menu = choice_actions (tree, "0:0:0");
        menu.activate_item (menu_action (menu, EXCLUDE_FEATURE), true);
        assert (warehouse.action == WinQ4.PlanAction.REMOVE);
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
        var button = (Gtk.Button) window.get_template_child (typeof (WinQ4.Window), "review_button");
        var pages = (Gtk.Stack) window.get_template_child (typeof (WinQ4.Window), "page_stack");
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
        var output_scroller = (Gtk.ScrolledWindow) review.get_template_child (typeof (WinQ4.ReviewPage), "output_scroller");
        var output = (Gtk.TextView) review.get_template_child (typeof (WinQ4.ReviewPage), "output_view");
        assert (output_scroller.vscrollbar_policy == Gtk.PolicyType.ALWAYS);
        var results = (Gtk.Frame) review.get_template_child (typeof (WinQ4.ReviewPage), "results_frame");
        var window = new Gtk.Window (Gtk.WindowType.TOPLEVEL);
        window.set_default_size (640, 460);
        window.add (review);
        window.present ();
        assert (!progress.get_mapped ());
        assert (!output_scroller.get_mapped ());
        assert (!output.editable);
        bool done = false;
        bool saw_output_while_running = false;
        bool tested_live_scroll = false;
        bool close_requested = false;
        output.buffer.changed.connect (() => {
            if (!review.running || output.buffer.text.strip () == "")
                return;
            assert (output_scroller.get_mapped () && output.get_mapped ());
            assert (!results.get_mapped ());
            saw_output_while_running = true;
        });
        ulong scroll_test = option.output.connect_after (() => {
            if (tested_live_scroll)
                return;
            tested_live_scroll = true;
            var scrollbar = output_scroller.get_vadjustment ();
            var output_batch = new GLib.StringBuilder ();
            for (int line = 1; line <= 80; line++)
                output_batch.append_printf ("Reading package information for desktop dependencies (%d of 80)…\n", line);
            for (int burst = 0; burst < 50; burst++) {
                if (burst == 2)
                    scrollbar.value = scrollbar.lower;
                if (burst == 3)
                    scrollbar.value = scrollbar.upper - scrollbar.page_size;
                option.output (output_batch.str);
                int frames = 0;
                output.add_tick_callback (() => ++frames < 2);
                uint timeout = GLib.Timeout.add_seconds (2, () => {
                    GLib.error ("The applying page did not render two frames.");
                });
                while (frames < 2)
                    GLib.MainContext.default ().iteration (true);
                GLib.Source.remove (timeout);
                if (burst == 0)
                    assert (scrollbar.upper > scrollbar.page_size);
                if (burst == 2)
                    assert (scrollbar.value == scrollbar.lower);
                else
                    assert (scrollbar.value >= scrollbar.upper - scrollbar.page_size - output.bottom_margin - 1);
            }
            assert (!output.buffer.text.contains ("Checking desktop choice"));
        });
        review.close_requested.connect (() => close_requested = true);
        review.finished.connect (() => done = true);
        apply.clicked ();
        while (!done)
            GLib.MainContext.default ().iteration (true);
        option.disconnect (scroll_test);
        assert (!review.running);
        assert (heading.label == "Changes complete");
        assert (progress.get_mapped ());
        assert (progress.fraction == 1.0);
        assert (saw_output_while_running);
        assert (tested_live_scroll);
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
        var feature_scroller = (Gtk.ScrolledWindow) window.get_template_child (typeof (WinQ4.Window), "feature_scroller");
        assert (feature_scroller.vscrollbar_policy == Gtk.PolicyType.ALWAYS);
        assert (feature_scroller.get_vscrollbar ().get_mapped ());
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
    GLib.Test.add_func ("/ui/branch-selection-and-reset", branch_selection);
    GLib.Test.add_func ("/ui/omit-unavailable-choice", omit_unavailable_choice);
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
