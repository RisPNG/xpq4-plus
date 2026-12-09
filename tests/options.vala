using WinQ4;

private string workspace;
private string test_program;
private const string SYSTEM_MPV = "[Desktop Entry]\nType=Application\nName=mpv\nExec=/bin/true %U\nMimeType=audio/mpeg;video/mp4;\n";

private void compile_sandbox_schema (string directory, string xml) throws Error {
    DirUtils.create_with_parents (directory, 0700);
    FileUtils.set_contents (directory + "/runtime.gschema.xml", xml);
    var compiler = new Subprocess.newv ({ "glib-compile-schemas", directory }, SubprocessFlags.NONE);
    compiler.wait_check ();
}

private Option schema_option (string schema, string key, string value) throws Error {
    var definition = new Json.Object ();
    definition.set_string_member ("id", "runtime-schema-fixture");
    definition.set_string_member ("title", "Runtime schema fixture");
    definition.set_string_member ("description", "Configure a schema installed during this session.");
    definition.set_string_member ("category", "desktop");
    definition.set_string_member ("scope", "Your account");
    definition.set_string_member ("risk", "Low");
    definition.set_string_member ("desired", value);
    definition.set_string_member ("details", "Native schema refresh regression.");
    definition.set_boolean_member ("requires_admin", false);
    definition.set_array_member ("dependencies", new Json.Array ());
    var entry = new Json.Object ();
    entry.set_string_member ("schema", schema);
    entry.set_string_member ("key", key);
    entry.set_string_member ("value", value);
    var settings = new Json.Array ();
    settings.add_object_element (entry);
    var operation = new Json.Object ();
    operation.set_string_member ("kind", "settings");
    operation.set_array_member ("settings", settings);
    definition.set_object_member ("operation", operation);
    return new Option (definition);
}

private class ProcessFixture : Operation {
    public string captured { get; private set; }
    private bool failure;

    public ProcessFixture (bool failure = false) {
        this.failure = failure;
    }

    public override async Assessment inspect (Cancellable? cancellable) throws Error {
        return new Assessment (OptionState.DIFFERENT, "Process output fixture");
    }

    public override async void apply (Cancellable? cancellable) throws Error {
        captured = yield run_process ({ test_program, failure ? "--stream-failure" : "--stream-fixture", workspace + "/process-complete" }, cancellable);
    }
}

private Option catalogue_option (string identity) throws Error {
    var catalogue = new Catalogue ();
    for (uint index = 0; index < catalogue.options.get_n_items (); index++) {
        var option = (Option) catalogue.options.get_item (index);
        if (option.id == identity)
            return option;
    }
    throw new IOError.NOT_FOUND (identity);
}

private void inspect_option (Option option) {
    var loop = new MainLoop ();
    option.detect.begin (null, (object, result) => {
        try {
            option.detect.end (result);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
        loop.quit ();
    });
    loop.run ();
}

private void apply_option (Option option, PlanAction action = PlanAction.APPLY) {
    var loop = new MainLoop ();
    option.perform.begin (action, null, (object, result) => {
        try {
            option.perform.end (result);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
        loop.quit ();
    });
    loop.run ();
}

int main (string[] arguments) {
    if (arguments.length > 1 && arguments[1] == "--default-application") {
        var application = AppInfo.get_default_for_type (arguments[2], false);
        if (application == null)
            return 1;
        stdout.printf ("%s\n", application.get_id ());
        return 0;
    }
    if (arguments.length > 1 && (arguments[1] == "--stream-fixture" || arguments[1] == "--stream-failure")) {
        stdout.printf ("first line\n");
        stdout.flush ();
        Thread.usleep (100000);
        for (uint index = 0; index < 100; index++) {
            stdout.printf ("%s\n", string.nfill (1024, 'x'));
            stderr.printf ("%s\n", string.nfill (1024, 'y'));
        }
        try {
            FileUtils.set_contents (arguments[2], "complete");
        } catch (Error error) {
            return 2;
        }
        stdout.printf ("last output line\n");
        stderr.printf ("last diagnostic line\n");
        return arguments[1] == "--stream-failure" ? 7 : 0;
    }
    test_program = Filename.canonicalize (arguments[0]);
    try {
        workspace = DirUtils.make_tmp ("winq4-options-XXXXXX");
        var applications = File.new_for_path (workspace + "/system-high/applications");
        applications.make_directory_with_parents ();
        FileUtils.set_contents (applications.get_child ("mpv.desktop").get_path (), SYSTEM_MPV);
    } catch (Error error) {
        critical ("%s", error.message);
        return 1;
    }
    Environment.set_variable ("HOME", workspace, true);
    Environment.set_variable ("XDG_CONFIG_HOME", workspace + "/config", true);
    Environment.set_variable ("XDG_DATA_HOME", workspace + "/data", true);
    Environment.set_variable ("XDG_STATE_HOME", workspace + "/state", true);
    Environment.set_variable ("XDG_DATA_DIRS", workspace + "/system-high:" + workspace + "/system-low:" +
        workspace + "/data/flatpak/exports/share:/usr/local/share:/usr/share", true);
    Environment.set_variable ("TDEHOME", workspace + "/trinity", true);
    Environment.unset_variable ("TDE_FULL_SESSION");
    Environment.unset_variable ("QDSK_SESSION");
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Test.init (ref arguments);

    Test.add_func ("/options/schemas-installed-and-upgraded-during-session", () => {
        try {
            var directory = workspace + "/system-high/glib-2.0/schemas";
            compile_sandbox_schema (directory, """
                <schemalist>
                  <schema id="com.rispeng.WinQ4.RuntimeUpgrade" path="/com/rispeng/winq4/runtime-upgrade/">
                    <key name="count" type="i"><default>0</default><range min="0" max="1"/></key>
                  </schema>
                </schemalist>
                """);
            var cached = SettingsSchemaSource.get_default ();
            var old_schema = cached.lookup ("com.rispeng.WinQ4.RuntimeUpgrade", true);
            assert (old_schema != null);
            assert (!old_schema.has_key ("late"));
            assert (cached.lookup ("com.rispeng.WinQ4.RuntimeAdded", true) == null);
            var range = schema_option ("com.rispeng.WinQ4.RuntimeUpgrade", "count", "8");
            inspect_option (range);
            assert (range.state == OptionState.UNAVAILABLE);
            var added = schema_option ("com.rispeng.WinQ4.RuntimeAdded", "enabled", "true");
            inspect_option (added);
            assert (added.state == OptionState.UNAVAILABLE);
            compile_sandbox_schema (directory, """
                <schemalist>
                  <schema id="com.rispeng.WinQ4.RuntimeUpgrade" path="/com/rispeng/winq4/runtime-upgrade/">
                    <key name="count" type="i"><default>0</default><range min="0" max="10"/></key>
                    <key name="late" type="b"><default>false</default></key>
                  </schema>
                  <schema id="com.rispeng.WinQ4.RuntimeAdded" path="/com/rispeng/winq4/runtime-added/">
                    <key name="enabled" type="b"><default>false</default></key>
                  </schema>
                </schemalist>
                """);
            assert (cached.lookup ("com.rispeng.WinQ4.RuntimeAdded", true) == null);
            assert (!old_schema.has_key ("late"));
            inspect_option (added);
            assert (added.state == OptionState.DIFFERENT);
            apply_option (added);
            assert (added.state == OptionState.MATCHING);
            apply_option (range);
            assert (range.state == OptionState.MATCHING);
            var new_key = schema_option ("com.rispeng.WinQ4.RuntimeUpgrade", "late", "true");
            apply_option (new_key);
            assert (new_key.state == OptionState.MATCHING);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/process-streams-and-bounds-diagnostics", () => {
        var operation = new ProcessFixture ();
        bool progress_before_completion = false;
        operation.output.connect ((line) => {
            if (line == "first line")
                progress_before_completion = !FileUtils.test (workspace + "/process-complete", FileTest.EXISTS);
            assert_cmpuint (line.length, CompareOperator.LE, 16384);
        });
        var loop = new MainLoop ();
        operation.apply.begin (null, (object, result) => {
            try {
                operation.apply.end (result);
                assert (progress_before_completion);
                assert_cmpuint (operation.captured.length, CompareOperator.LE, 65536);
                assert (operation.captured.has_suffix ("last output line\n"));
            } catch (Error error) {
                Test.message (error.message);
                Test.fail ();
            }
            loop.quit ();
        });
        loop.run ();
        var failure = new ProcessFixture (true);
        failure.apply.begin (null, (object, result) => {
            try {
                failure.apply.end (result);
                Test.fail ();
            } catch (IOError.FAILED error) {
                assert (error.message.contains ("last diagnostic line"));
                assert_cmpuint (error.message.length, CompareOperator.LE, 66000);
            } catch (Error error) {
                Test.message (error.message);
                Test.fail ();
            }
            loop.quit ();
        });
        loop.run ();
    });

    Test.add_func ("/options/catalogue", () => {
        try {
            var catalogue = new Catalogue ();
            bool has_xpq4_preset = false;
            for (uint index = 0; index < catalogue.options.get_n_items (); index++) {
                var option = (Option) catalogue.options.get_item (index);
                assert (option.id != "" && option.title != "" && option.desired != "" && option.category != "");
                has_xpq4_preset = has_xpq4_preset || option.id == "desktop-xpq4-luna";
            }
            assert (has_xpq4_preset);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/xpq4-requires-q4os-trinity-session", () => {
        try {
            var option = catalogue_option ("desktop-xpq4-luna");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (option.current.contains ("Q4OS Trinity"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/xpq4-panel-removes-only-the-bundled-buttons", () => {
        if (!FileUtils.test ("/opt/trinity/bin/kreadconfig", FileTest.IS_EXECUTABLE) ||
            !FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE)) {
            Test.skip ("Trinity configuration tools are unavailable.");
            return;
        }
        var display = Environment.get_variable ("DISPLAY");
        var dcop = Environment.get_variable ("DCOPSERVER");
        try {
            Environment.set_variable ("TDE_FULL_SESSION", "true", true);
            Environment.set_variable ("DISPLAY", ":65430", true);
            Environment.set_variable ("DCOPSERVER", "local/winq4-fixture:" + workspace + "/no-dcop-server", true);
            var directory = workspace + "/trinity/share/config";
            DirUtils.create_with_parents (directory, 0700);
            var path = directory + "/kickerrc";
            var original = """
                [General]
                Applets2=KMenuButton_1,DesktopButton_1,ServiceButton_1,ServiceButton_7,DesktopButton_3,Applet_1
                Locked=true
                [DesktopButton_1]
                FreeSpace2=0.0103896
                [DesktopButton_3]
                FreeSpace2=0.1
                [ServiceButton_1]
                DesktopFile[$e]=/opt/trinity/share/applications/tde/konqbrowser.desktop
                StorageId[$e]=tde-konqbrowser.desktop
                [ServiceButton_7]
                DesktopFile[$e]=/opt/trinity/share/applications/tde/konqbrowser.desktop
                StorageId[$e]=tde-konqbrowser.desktop
                [Applet_1]
                DesktopFile[$e]=taskbarapplet.desktop
                [KMenu]
                CustomIcon=q4oslogo
                """;
            FileUtils.set_contents (path, original);
            var option = catalogue_option ("desktop-xpq4-panel-cleanup");
            assert (option.dependencies.length == 0);
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            string panel;
            FileUtils.get_contents (path, out panel);
            assert (panel.contains ("Applets2=KMenuButton_1,ServiceButton_7,DesktopButton_3,Applet_1\n"));
            assert (panel.contains ("Locked=true\n"));
            assert (panel.contains ("CustomIcon=q4oslogo\n"));
            assert (panel.contains ("DesktopFile[$e]=taskbarapplet.desktop\n"));

            var backups = File.new_for_path (workspace + "/state/winq4/backups/desktop-xpq4-panel-cleanup");
            var entries = backups.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            var backup = entries.next_file ();
            assert (backup != null);
            string saved;
            FileUtils.get_contents (backups.get_child (backup.get_name ()).get_child ("kickerrc").get_path (), out saved);
            assert_cmpstr (saved, CompareOperator.EQ, original);
            assert (entries.next_file () == null);

            apply_option (option);
            string unchanged;
            FileUtils.get_contents (path, out unchanged);
            assert_cmpstr (unchanged, CompareOperator.EQ, panel);

            var custom = original.replace ("DesktopFile[$e]=/opt/trinity/share/applications/tde/konqbrowser.desktop",
                "DesktopFile[$e]=/home/fixture/another-konqueror.desktop");
            FileUtils.set_contents (path, custom);
            apply_option (option);
            FileUtils.get_contents (path, out panel);
            assert (panel.contains ("Applets2=KMenuButton_1,ServiceButton_1,ServiceButton_7,DesktopButton_3,Applet_1\n"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            Environment.unset_variable ("TDE_FULL_SESSION");
            if (display == null)
                Environment.unset_variable ("DISPLAY");
            else
                Environment.set_variable ("DISPLAY", display, true);
            if (dcop == null)
                Environment.unset_variable ("DCOPSERVER");
            else
                Environment.set_variable ("DCOPSERVER", dcop, true);
            FileUtils.remove (workspace + "/trinity/share/config/kickerrc");
        }
    });

    Test.add_func ("/options/kdesktop-behavior-applies-general-settings-and-preserves-other-tabs", () => {
        if (!FileUtils.test ("/opt/trinity/bin/kreadconfig", FileTest.IS_EXECUTABLE) ||
            !FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE)) {
            Test.skip ("Trinity configuration tools are not installed.");
            return;
        }
        var home = workspace + "/desktop-behavior-tde";
        var config = home + "/share/config";
        var previous = Environment.get_variable ("TDEHOME");
        try {
            DirUtils.create_with_parents (config, 0700);
            Environment.set_variable ("TDEHOME", home, true);
            FileUtils.set_contents (config + "/kdesktoprc", """
                [Desktop Icons]
                IconSpacing=16
                LockIcons=true
                SpacingCtrlScroll=true
                ShowHidden=true
                Preview=audio
                [FMSettings]
                ShowFileTips=false
                [General]
                AutoLineUpIcons=false
                Enabled=false
                SetVRoot=false
                [Menubar]
                ShowMenubar=true
                [Mouse Buttons]
                Left=AppMenu
                Middle=BookmarksMenu
                Right=CustomMenu1
                [Media]
                enabled=true
                [ScreenSaver]
                Timeout=600
                """);
            FileUtils.set_contents (config + "/kdeglobals", "[KDE]\nmacStyle=true\nSingleClick=false\n");
            var option = catalogue_option ("desktop-kdesktop-behavior");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);

            var settings = new KeyFile ();
            settings.load_from_file (config + "/kdesktoprc", KeyFileFlags.NONE);
            assert_cmpint (settings.get_integer ("Desktop Icons", "IconSpacing"), CompareOperator.EQ, 8);
            assert (!settings.get_boolean ("Desktop Icons", "LockIcons"));
            assert (!settings.get_boolean ("Desktop Icons", "SpacingCtrlScroll"));
            assert (settings.get_boolean ("FMSettings", "ShowFileTips"));
            assert (settings.get_boolean ("General", "AutoLineUpIcons"));
            assert (settings.get_boolean ("General", "Enabled"));
            assert (settings.get_boolean ("General", "SetVRoot"));
            assert (!settings.get_boolean ("Menubar", "ShowMenubar"));
            assert_cmpstr (settings.get_string ("Mouse Buttons", "Left"), CompareOperator.EQ, "");
            assert_cmpstr (settings.get_string ("Mouse Buttons", "Middle"), CompareOperator.EQ, "WindowListMenu");
            assert_cmpstr (settings.get_string ("Mouse Buttons", "Right"), CompareOperator.EQ, "DesktopMenu");
            assert (settings.get_boolean ("Desktop Icons", "ShowHidden"));
            assert_cmpstr (settings.get_string ("Desktop Icons", "Preview"), CompareOperator.EQ, "audio");
            assert (settings.get_boolean ("Media", "enabled"));
            assert_cmpint (settings.get_integer ("ScreenSaver", "Timeout"), CompareOperator.EQ, 600);
            settings.load_from_file (config + "/kdeglobals", KeyFileFlags.NONE);
            assert (!settings.get_boolean ("KDE", "macStyle"));
            assert (!settings.get_boolean ("KDE", "SingleClick"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (previous == null)
                Environment.unset_variable ("TDEHOME");
            else
                Environment.set_variable ("TDEHOME", previous, true);
        }
    });

    Test.add_func ("/options/tdepowersave-clears-inherited-hibernate-and-preserves-custom-settings", () => {
        if (!FileUtils.test ("/opt/trinity/bin/kreadconfig", FileTest.IS_EXECUTABLE) ||
            !FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE)) {
            Test.skip ("Trinity configuration tools are not installed.");
            return;
        }
        var directory = workspace + "/trinity/share/config";
        var path = directory + "/tdepowersaverc";
        var original_dirs = Environment.get_variable ("TDEDIRS");
        try {
            DirUtils.create_with_parents (directory, 0700);
            var defaults = workspace + "/tdepowersave-defaults";
            DirUtils.create_with_parents (defaults + "/share/config", 0700);
            FileUtils.set_contents (defaults + "/share/config/tdepowersaverc",
                "[General]\nActionOnS2DiskButton=SUSPEND2DISK\nautoDimmBlacklist=default-player\n");
            Environment.set_variable ("TDEDIRS", defaults + ":" + (original_dirs ?? "/opt/trinity"), true);
            var settings = new KeyFile ();
            var payload = resources_lookup_data ("/com/rispeng/WinQ4/payloads/tdepowersave.ini", ResourceLookupFlags.NONE);
            settings.load_from_data ((string) payload.get_data (), payload.get_size (), KeyFileFlags.NONE);
            settings.remove_key ("General", "ActionOnS2DiskButton");
            settings.set_string ("General", "autoInactiveBlacklist", "video-player");
            settings.set_boolean ("Presentation", "autoDimm", true);
            FileUtils.set_contents (path, settings.to_data ().replace ("[General]\n", "[General]\nautoDimmBlacklist[$d]\n"));

            var option = catalogue_option ("desktop-tdepowersave-settings");
            assert ("apps-tdepowersave" in option.dependencies);
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);

            string updated;
            FileUtils.get_contents (path, out updated);
            assert (updated.contains ("autoDimmBlacklist[$d]\n"));
            updated = updated.replace ("autoDimmBlacklist[$d]\n", "");
            settings.load_from_data (updated, updated.length, KeyFileFlags.NONE);
            assert_cmpstr (settings.get_string ("General", "ActionOnS2DiskButton"), CompareOperator.EQ, "");
            assert_cmpstr (settings.get_string ("General", "autoInactiveBlacklist"), CompareOperator.EQ, "video-player");
            assert (settings.get_boolean ("Presentation", "autoDimm"));
            var governor = new Subprocess.newv ({ "/opt/trinity/bin/kreadconfig", "--file", "tdepowersaverc",
                "--group", "Powersave", "--key", "cpuFreqPolicy" }, SubprocessFlags.STDOUT_PIPE);
            string policy;
            governor.communicate_utf8 (null, null, out policy, null);
            assert (governor.get_successful ());
            assert_cmpstr (policy.chomp (), CompareOperator.EQ, "DYNAMIC");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            FileUtils.remove (path);
            if (original_dirs == null)
                Environment.unset_variable ("TDEDIRS");
            else
                Environment.set_variable ("TDEDIRS", original_dirs, true);
        }
    });

    Test.add_func ("/options/super-menu-requires-trinity-session", () => {
        try {
            var option = catalogue_option ("desktop-super-menu");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (!FileUtils.test (workspace + "/config/autostart/com.rispeng.WinQ4.SuperMenu.desktop", FileTest.EXISTS));
            assert (!FileUtils.test (workspace + "/data/winq4/helpers/super-menu", FileTest.EXISTS));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/super-shortcuts-include-menu-setup", () => {
        try {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            var definitions = parser.get_root ().get_object ().get_array_member ("options");
            bool has_shortcuts = false;
            foreach (var node in definitions.get_elements ()) {
                var definition = node.get_object ();
                var operation = definition.get_object_member ("operation");
                if (operation.get_string_member ("kind") != "trinity-shortcut")
                    continue;
                has_shortcuts = true;
                bool includes_menu = false;
                var dependencies = definition.get_array_member ("dependencies");
                foreach (var dependency in dependencies.get_elements ()) {
                    if (dependency.get_string () == "desktop-super-menu")
                        includes_menu = true;
                }
                Test.message (definition.get_string_member ("id"));
                var action = operation.get_string_member ("action");
                assert (includes_menu == (action != "process-manager" && action != "shotcake"));
            }
            assert (has_shortcuts);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/menu-keeps-the-newest-matching-command", () => {
        try {
            var local = workspace + "/data/applications";
            var system = workspace + "/system-high/applications";
            DirUtils.create_with_parents (local, 0700);
            DirUtils.create_with_parents (system, 0700);
            var desktop = "[Desktop Entry]\nType=Application\nName=WinQ4 menu fixture\nCategories=Utility;\n";
            var older = system + "/winq4-fixture-older.desktop";
            FileUtils.set_contents (older, desktop + "Exec=/usr/bin/true --winq4-test %U\nMimeType=image/jpeg;\n");
            var time = new FileInfo ();
            time.set_modification_date_time (new DateTime.now_utc ().add_days (-2));
            File.new_for_path (older).set_attributes_from_info (time, FileQueryInfoFlags.NONE);
            FileUtils.set_contents (local + "/winq4-fixture-newer.desktop",
                desktop + "Exec=true --winq4-test %U\n");
            FileUtils.set_contents (local + "/winq4-fixture-other.desktop",
                desktop + "Exec=true --winq4-test %F\n");
            var option = catalogue_option ("desktop-menu-deduplicate");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var entry = new KeyFile ();
            entry.load_from_file (local + "/winq4-fixture-older.desktop", KeyFileFlags.NONE);
            assert (entry.get_boolean ("Desktop Entry", "NoDisplay"));
            assert_cmpstr (entry.get_string ("Desktop Entry", "MimeType"), CompareOperator.EQ, "image/jpeg;");
            foreach (var filename in new string[] { older, local + "/winq4-fixture-newer.desktop",
                                                   local + "/winq4-fixture-other.desktop" }) {
                entry = new KeyFile ();
                entry.load_from_file (filename, KeyFileFlags.NONE);
                assert (!entry.has_key ("Desktop Entry", "NoDisplay"));
            }
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/git-preserves-identity", () => {
        try {
            var path = workspace + "/.gitconfig";
            FileUtils.set_contents (path, "[user]\nname=Existing User\nemail=existing@example.test\n[credential]\nhelper=cache\n");
            var option = catalogue_option ("development-git");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var configuration = new KeyFile ();
            configuration.load_from_file (path, KeyFileFlags.NONE);
            assert_cmpstr (configuration.get_string ("user", "name"), CompareOperator.EQ, "Existing User");
            assert_cmpstr (configuration.get_string ("user", "email"), CompareOperator.EQ, "existing@example.test");
            assert_cmpstr (configuration.get_string ("credential", "helper"), CompareOperator.EQ, "store");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/existing-fetch-requires-fastfetch", () => {
        var original_path = Environment.get_variable ("PATH");
        var bin = workspace + "/fetch-path";
        var existing_fetch = bin + "/fetch";
        var fastfetch = bin + "/fastfetch";
        try {
            DirUtils.create_with_parents (bin, 0700);
            FileUtils.set_contents (existing_fetch, "#!/bin/sh\nexit 0\n");
            assert (Posix.chmod (existing_fetch, 0755) == 0);
            Environment.set_variable ("PATH", bin, true);

            var option = catalogue_option ("development-fetch");
            assert ("development-fastfetch" in option.dependencies);
            inspect_option (option);
            assert (option.state == OptionState.PARTIAL && option.can_apply && option.blocked_by_dependencies);

            FileUtils.set_contents (fastfetch, "#!/bin/sh\nexit 0\n");
            assert (Posix.chmod (fastfetch, 0755) == 0);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (original_path == null)
                Environment.unset_variable ("PATH");
            else
                Environment.set_variable ("PATH", original_path, true);
            FileUtils.remove (fastfetch);
            FileUtils.remove (existing_fetch);
            DirUtils.remove (bin);
        }
    });

    Test.add_func ("/options/mise-selections-verify-account-install", () => {
        var original_path = Environment.get_variable ("PATH");
        try {
            Environment.set_variable ("PATH", workspace + "/path-without-mise", true);
            var selections = catalogue_option ("development-mise");
            inspect_option (selections);
            assert (selections.blocked_by_dependencies);

            var bin = workspace + "/.local/bin";
            DirUtils.create_with_parents (bin, 0700);
            var executable = bin + "/mise";
            FileUtils.set_contents (executable, "#!/bin/sh\nexit 0\n");
            assert (Posix.chmod (executable, 0644) == 0);
            inspect_option (selections);
            assert (selections.blocked_by_dependencies);

            assert (Posix.chmod (executable, 0755) == 0);
            assert (Environment.find_program_in_path ("mise") == null);
            var installation = catalogue_option ("development-mise-install");
            inspect_option (installation);
            assert (installation.state == OptionState.MATCHING);
            inspect_option (selections);
            assert (selections.state == OptionState.DIFFERENT);
            assert (!selections.blocked_by_dependencies);

            var config = workspace + "/config/mise";
            DirUtils.create_with_parents (config, 0700);
            FileUtils.set_contents (config + "/config.toml", "[tools]\nruby=\"3.3\"\n");
            apply_option (selections);
            assert (selections.state == OptionState.MATCHING);
            var settings = new KeyFile ();
            settings.load_from_file (config + "/config.toml", KeyFileFlags.NONE);
            assert_cmpstr (settings.get_value ("tools", "python"), CompareOperator.EQ, "\"3.11\"");
            assert_cmpstr (settings.get_value ("tools", "ruby"), CompareOperator.EQ, "\"3.3\"");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (original_path == null)
                Environment.unset_variable ("PATH");
            else
                Environment.set_variable ("PATH", original_path, true);
        }
    });

    Test.add_func ("/options/default-applications-cover-installed-mime-types", () => {
        try {
            var directory = workspace + "/data/mime/packages";
            DirUtils.create_with_parents (directory, 0700);
            FileUtils.set_contents (directory + "/defaults-fixture.xml", """
                <?xml version="1.0" encoding="UTF-8"?>
                <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
                  <mime-type type="audio/vnd.winq4-fixture"><glob pattern="*.winq4audio"/></mime-type>
                  <mime-type type="video/vnd.winq4-fixture"><glob pattern="*.winq4video"/></mime-type>
                  <mime-type type="image/vnd.winq4-fixture"><glob pattern="*.winq4image"/></mime-type>
                  <mime-type type="application/vnd.winq4-image"><sub-class-of type="image/png"/></mime-type>
                </mime-info>
                """.strip ());
            var database = new Subprocess.newv ({ "update-mime-database", workspace + "/data/mime" }, SubprocessFlags.NONE);
            database.wait_check ();
            ContentType.set_mime_dirs ({ workspace + "/data/mime", "/usr/share/mime" });
            var launchers = workspace + "/data/applications";
            DirUtils.create_with_parents (launchers, 0700);
            foreach (var desktop in new string[] { "qview.desktop", "vivaldi-stable.desktop" })
                FileUtils.set_contents (launchers + "/" + desktop, "[Desktop Entry]\nType=Application\nName=Default fixture\nExec=/bin/true %U\n");
            var browser_executable = workspace + "/browser-fixture";
            FileUtils.set_contents (browser_executable, "#!/bin/sh\nprintf '%s\\n' \"$@\"\n");
            File.new_for_path (browser_executable).set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700, FileQueryInfoFlags.NONE);
            var browser_arguments = browser_executable + " --profile-directory=Personal -- %U";
            var old_browser_launcher = "\"" + Config.LIBEXEC_DIR + "/trinity-shortcut-helper\" browser-tab " + browser_arguments;
            var browser_desktop = launchers + "/vivaldi-stable.desktop";
            var browser_metadata = "[Desktop Entry]\nType=Application\nName=Vivaldi\nName[fr]=Navigateur Vivaldi\n";
            FileUtils.set_contents (browser_desktop, browser_metadata + "Exec=" + old_browser_launcher + "\n");
            FileUtils.set_contents (launchers + "/personal-browser.desktop",
                "[Desktop Entry]\nType=Application\nName=Personal browser\nExec=/bin/true %U\n");
            var system_launchers = workspace + "/system-high/applications";
            FileUtils.set_contents (system_launchers + "/old-audio.desktop",
                "[Desktop Entry]\nType=Application\nName=Existing audio player\nExec=/bin/true %U\nMimeType=audio/mpeg;\n");
            var exports = workspace + "/data/flatpak/exports/share/applications";
            DirUtils.create_with_parents (exports, 0700);
            var exported_pdf = exports + "/org.gnome.Evince.desktop";
            FileUtils.set_contents (exported_pdf, "[Desktop Entry]\nType=Application\nName=Evince export fixture\nExec=/bin/true %U\n");
            DirUtils.create_with_parents (workspace + "/config", 0700);
            var path = workspace + "/config/mimeapps.list";
            FileUtils.set_contents (path, """
                [Default Applications]
                text/plain=personal-editor.desktop;
                audio/webm=old-audio.desktop;
                text/html=vivaldi-stable.desktop;
                x-scheme-handler/http=vivaldi-stable.desktop;
                x-scheme-handler/https=vivaldi-stable.desktop;
                [Added Associations]
                video/mp4=other-video.desktop;
                audio/mpeg=other-audio.desktop;
                [Removed Associations]
                video/mp4=mpv.desktop;blocked-video.desktop;
                audio/mpeg=mpv.desktop;blocked-audio.desktop;
                text/plain=blocked-editor.desktop;
                """);
            var xdg_settings = Environment.find_program_in_path ("xdg-settings");
            var probe_environment = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            probe_environment.setenv ("XDG_CURRENT_DESKTOP", "Trinity", true);
            probe_environment.setenv ("DISPLAY", ":99", true);
            probe_environment.setenv ("XDG_CONFIG_DIRS", workspace + "/system-config", true);
            probe_environment.setenv ("XDG_DATA_DIRS", workspace + "/system-high", true);
            probe_environment.unsetenv ("BROWSER");
            probe_environment.unsetenv ("DE");
            string[] browser_check = { xdg_settings ?? "", "check", "default-web-browser", "vivaldi-stable.desktop" };
            var browser_overrides = workspace + "/config/trinity-mimeapps.list";
            FileUtils.set_contents (browser_overrides,
                "[Default Applications]\ntext/html=personal-browser.desktop;\ntext/plain=personal-editor.desktop;\n");
            var trinity_config = workspace + "/trinity/share/config";
            DirUtils.create_with_parents (trinity_config, 0700);
            var panel_path = trinity_config + "/kickerrc";
            FileUtils.set_contents (panel_path, "[General]\nBourbonShowSysViewApps=true\n" +
                "BourbonSysViewCustomItems=personal-browser.desktop,vivaldi-stable.desktop\n");
            var native_path = trinity_config + "/profilerc";
            FileUtils.set_contents (native_path, """
                [audio/mpeg - 1]
                Application=old-audio.desktop
                ServiceType=audio/mpeg
                GenericServiceType=Application
                AllowAsDefault=true
                Preference=17
                [text/plain - 1]
                Application=personal-editor.desktop
                ServiceType=text/plain
                GenericServiceType=Application
                AllowAsDefault=true
                Preference=5
                """);
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            bool native_browser = FileUtils.test ("/opt/trinity/bin/kreadconfig", FileTest.IS_EXECUTABLE) &&
                FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE);
            bool native_bourbon = native_browser && FileUtils.test ("/usr/share/applications/q4os-swcentre.desktop", FileTest.EXISTS);
            foreach (var id in new string[] { "applications-default-audio", "applications-default-image", "applications-default-video", "applications-default-pdf", "browsers-default" }) {
                foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
                    var definition = node.get_object ();
                    if (definition.get_string_member ("id") != id)
                        continue;
                    if (id == "browsers-default") {
                        var operation = definition.get_object_member ("operation");
                        operation.remove_member ("required_programs");
                        if (!native_browser) {
                            var files = operation.get_array_member ("files");
                            for (uint index = files.get_length (); index > 0; index--) {
                                if (files.get_object_element (index - 1).get_string_member ("format") == "trinity-ini")
                                    files.remove_element (index - 1);
                            }
                        }
                    }
                    var option = new Option (definition);
                    if (id == "applications-default-pdf") {
                        assert (new DesktopAppInfo.from_filename (exported_pdf) != null);
                        inspect_option (option);
                        assert (option.state == OptionState.DIFFERENT);
                    }
                    apply_option (option);
                    assert (option.state == OptionState.MATCHING);
                    if (id == "browsers-default") {
                        if (native_bourbon) {
                            var panel = new KeyFile ();
                            panel.load_from_file (panel_path, KeyFileFlags.NONE);
                            assert (!panel.get_boolean ("General", "BourbonShowSysViewApps"));
                            assert_cmpstr (panel.get_string ("General", "BourbonSysViewCustomItems"), CompareOperator.EQ,
                                "personal-browser.desktop,q4os-swcentre.desktop,vivaldi-stable.desktop," +
                                "q4os-controlpanel.desktop,tde-Kfind.desktop,winq4-bourbon-run-command.desktop");
                            panel.set_string ("General", "BourbonSysViewCustomItems", "personal-browser.desktop");
                            FileUtils.set_contents (panel_path, panel.to_data ());
                        }
                        var account_helper = workspace + "/data/winq4/helpers/trinity-shortcut-helper";
                        FileUtils.set_contents (browser_desktop, browser_metadata + "Exec=/usr/bin/python3 \"" + account_helper +
                            "\" browser-tab " + browser_arguments + "\n");
                        inspect_option (option);
                        assert (option.state == OptionState.PARTIAL);
                        apply_option (option);
                        assert (option.state == OptionState.MATCHING);
                        if (native_bourbon) {
                            var panel = new KeyFile ();
                            panel.load_from_file (panel_path, KeyFileFlags.NONE);
                            assert_cmpstr (panel.get_string ("General", "BourbonSysViewCustomItems"), CompareOperator.EQ,
                                "vivaldi-stable.desktop,personal-browser.desktop");
                        }
                    }
                }
            }
            var associations = new KeyFile ();
            associations.load_from_file (path, KeyFileFlags.NONE);
            foreach (var type in new string[] { "audio/mpeg", "audio/webm", "audio/vnd.winq4-fixture", "application/xspf+xml" })
                assert_cmpstr (associations.get_string ("Default Applications", type), CompareOperator.EQ, "mpv.desktop;");
            foreach (var type in new string[] { "video/mp4", "video/x-mjpeg", "video/vnd.winq4-fixture", "application/ogg" })
                assert_cmpstr (associations.get_string ("Default Applications", type), CompareOperator.EQ, "mpv.desktop;");
            foreach (var type in new string[] { "image/png", "image/avif", "image/vnd.winq4-fixture", "application/vnd.winq4-image", "application/x-krita" })
                assert_cmpstr (associations.get_string ("Default Applications", type), CompareOperator.EQ, "qview.desktop;");
            assert_cmpstr (associations.get_string ("Default Applications", "application/pdf"), CompareOperator.EQ, "org.gnome.Evince.desktop;");
            assert_cmpstr (associations.get_string ("Default Applications", "application/xhtml+xml"), CompareOperator.EQ, "vivaldi-stable.desktop;");
            var launcher = new KeyFile ();
            launcher.load_from_file (browser_desktop, KeyFileFlags.KEEP_TRANSLATIONS);
            assert_cmpstr (launcher.get_string ("Desktop Entry", "Name[fr]"), CompareOperator.EQ, "Navigateur Vivaldi");
            var command = launcher.get_string ("Desktop Entry", "Exec");
            assert_cmpstr (command, CompareOperator.EQ, browser_arguments.replace (" -- %U", " %U"));
            var browser_helper = Config.LIBEXEC_DIR + "/trinity-shortcut-helper";
            string browser_environment;
            FileUtils.get_contents (workspace + "/config/environment.d/90-winq4-browser.conf", out browser_environment);
            assert_cmpstr (browser_environment.strip (), CompareOperator.EQ, "BROWSER=" + browser_helper);
            foreach (var previous in new string[] { "", "/usr/bin/vivaldi-stable", "personal-browser" }) {
                probe_environment.setenv ("BROWSER", previous, true);
                var session = probe_environment.spawnv ({ "/bin/sh", "-c", ". \"$HOME/.xsessionrc\"; printenv BROWSER" });
                string browser;
                session.communicate_utf8 (null, null, out browser, null);
                assert (session.get_successful ());
                assert_cmpstr (browser.strip (), CompareOperator.EQ, previous == "personal-browser" ? previous : browser_helper);
            }
            probe_environment.unsetenv ("BROWSER");
            var xdg_open = Environment.find_program_in_path ("xdg-open");
            if (xdg_open != null) {
                var url = "https://example.test/login?a=one&b=two";
                var launch = probe_environment.spawnv ({ xdg_open, url });
                string launched;
                launch.communicate_utf8 (null, null, out launched, null);
                assert (launch.get_successful ());
                assert_cmpstr (launched, CompareOperator.EQ, "--profile-directory=Personal\n" + url + "\n");
            }
            var trinity_associations = new KeyFile ();
            trinity_associations.load_from_file (browser_overrides, KeyFileFlags.NONE);
            assert_cmpstr (trinity_associations.get_string ("Default Applications", "text/html"), CompareOperator.EQ, "vivaldi-stable.desktop;");
            assert_cmpstr (trinity_associations.get_string ("Default Applications", "text/plain"), CompareOperator.EQ, "personal-editor.desktop;");
            if (xdg_settings != null) {
                var probe = probe_environment.spawnv (browser_check);
                string result;
                probe.communicate_utf8 (null, null, out result, null);
                assert (probe.get_successful ());
                assert_cmpstr (result.strip (), CompareOperator.EQ, "yes");
            }
            assert_cmpstr (associations.get_string ("Default Applications", "text/plain"), CompareOperator.EQ, "personal-editor.desktop;");
            assert_cmpstr (associations.get_string ("Added Associations", "video/mp4"), CompareOperator.EQ, "mpv.desktop;other-video.desktop;");
            assert_cmpstr (associations.get_string ("Added Associations", "audio/mpeg"), CompareOperator.EQ, "mpv.desktop;other-audio.desktop;");
            assert_cmpstr (associations.get_string ("Removed Associations", "video/mp4"), CompareOperator.EQ, "blocked-video.desktop;");
            assert_cmpstr (associations.get_string ("Removed Associations", "audio/mpeg"), CompareOperator.EQ, "blocked-audio.desktop;");
            assert_cmpstr (associations.get_string ("Removed Associations", "text/plain"), CompareOperator.EQ, "blocked-editor.desktop;");
            assert (!associations.has_key ("Default Applications", "video/*"));
            assert (!associations.has_key ("Default Applications", "audio/*"));
            assert (!associations.has_key ("Default Applications", "image/*"));
            var native = new KeyFile ();
            native.load_from_file (native_path, KeyFileFlags.NONE);
            assert_cmpstr (native.get_string ("audio/mpeg - 1", "Application"), CompareOperator.EQ, "old-audio.desktop");
            int previous_audio_rank = native.get_integer ("audio/mpeg - 1", "Preference");
            assert_cmpint (previous_audio_rank, CompareOperator.EQ, 17);
            foreach (var type in new string[] { "audio/mpeg", "application/xspf+xml", "audio/vnd.winq4-fixture", "video/vnd.winq4-fixture", "image/vnd.winq4-fixture", "application/pdf" }) {
                var expected = associations.get_string_list ("Default Applications", type)[0];
                int selected_rank = 0;
                foreach (var group in native.get_groups ()) {
                    if (native.get_string (group, "ServiceType") != type || native.get_string (group, "Application") != expected)
                        continue;
                    assert (native.get_boolean (group, "AllowAsDefault"));
                    assert_cmpstr (native.get_string (group, "GenericServiceType"), CompareOperator.EQ, "Application");
                    selected_rank = int.max (selected_rank, native.get_integer (group, "Preference"));
                }
                assert_cmpint (selected_rank, CompareOperator.GT, type == "audio/mpeg" ? previous_audio_rank : 0);
            }
            assert_cmpstr (native.get_string ("text/plain - 1", "Application"), CompareOperator.EQ, "personal-editor.desktop");
            assert_cmpint (native.get_integer ("text/plain - 1", "Preference"), CompareOperator.EQ, 5);
            var account_mpv = new KeyFile ();
            account_mpv.load_from_file (launchers + "/mpv.desktop", KeyFileFlags.NONE);
            var mpv_types = account_mpv.get_string_list ("Desktop Entry", "MimeType");
            assert ("application/xspf+xml" in mpv_types && "audio/mpeg" in mpv_types && "video/mp4" in mpv_types);
            assert_cmpstr (account_mpv.get_string ("Desktop Entry", "Exec"), CompareOperator.EQ, "/bin/true %U");
            string original_mpv;
            FileUtils.get_contents (system_launchers + "/mpv.desktop", out original_mpv);
            assert_cmpstr (original_mpv, CompareOperator.EQ, SYSTEM_MPV);
            if (native_browser) {
                var globals = new KeyFile ();
                globals.load_from_file (trinity_config + "/kdeglobals", KeyFileFlags.NONE);
                assert_cmpstr (globals.get_string ("General", "BrowserApplication"), CompareOperator.EQ, "vivaldi-stable.desktop");
            }
            foreach (var type in new string[] { "audio/mpeg", "application/xspf+xml", "audio/vnd.winq4-fixture", "video/vnd.winq4-fixture", "image/vnd.winq4-fixture", "application/pdf", "text/html" }) {
                var probe = new Subprocess.newv ({ test_program, "--default-application", type },
                    SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
                string selected;
                probe.communicate_utf8 (null, null, out selected, null);
                assert (probe.get_successful ());
                assert_cmpstr (selected.strip (), CompareOperator.EQ, associations.get_string_list ("Default Applications", type)[0]);
            }
            foreach (var desktop in new string[] { "mpv.desktop", "qview.desktop", "vivaldi-stable.desktop" })
                FileUtils.remove (launchers + "/" + desktop);
            FileUtils.remove (launchers + "/personal-browser.desktop");
            FileUtils.remove (launchers + "/winq4-bourbon-run-command.desktop");
            FileUtils.remove (panel_path);
            FileUtils.remove (browser_overrides);
            FileUtils.remove (system_launchers + "/mpv.desktop");
            FileUtils.remove (system_launchers + "/old-audio.desktop");
            FileUtils.remove (exported_pdf);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
        ContentType.set_mime_dirs (null);
    });

    Test.add_func ("/options/appimage-launchers-use-upstream-icons", () => {
        try {
            var appimages = workspace + "/AppImages";
            var launchers = workspace + "/data/applications";
            DirUtils.create_with_parents (appimages, 0700);
            DirUtils.create_with_parents (launchers, 0700);
            foreach (var name in new string[] { "moonlight", "qview" }) {
                bool moonlight = name == "moonlight";
                var executable = appimages + "/" + name + ".appimage";
                var desktop = launchers + (moonlight ? "/winq4-moonlight.desktop" : "/qview.desktop");
                var icon = name + (moonlight ? ".svg" : ".png");
                var icon_path = workspace + "/data/winq4/icons/" + icon;
                FileUtils.symlink ("/bin/true", executable);
                FileUtils.set_contents (desktop, "[Desktop Entry]\nType=Application\nName=" + (moonlight ? "Moonlight" : "qView") +
                    "\nExec=\"" + executable + "\"" + (moonlight ? "" : " %F\nMimeType=image/png;") +
                    "\nIcon=" + (moonlight ? "applications-games" : "image-x-generic") + "\nX-Personal=true\n");
                var option = catalogue_option (moonlight ? "apps-moonlight" : "applications-qview");
                inspect_option (option);
                assert (option.state == OptionState.PARTIAL);
                apply_option (option);
                assert (option.state == OptionState.MATCHING);
                assert (FileUtils.read_link (executable) == "/bin/true");
                var launcher = new DesktopAppInfo.from_filename (desktop);
                assert (launcher != null && launcher.get_icon () is FileIcon);
                assert (((FileIcon) launcher.get_icon ()).get_file ().get_path () == icon_path);
                var installed = File.new_for_path (icon_path).load_bytes (null);
                var upstream = resources_lookup_data ("/com/rispeng/WinQ4/payloads/app-icons/" + icon, ResourceLookupFlags.NONE);
                assert (installed.compare (upstream) == 0);
                assert (launcher.get_boolean ("X-Personal"));

                FileUtils.unlink (desktop);
                apply_option (option);
                assert (option.state == OptionState.MATCHING);
                launcher = new DesktopAppInfo.from_filename (desktop);
                assert (launcher != null && launcher.get_string ("Icon") == icon_path);
                if (!moonlight)
                    assert ("image/png" in launcher.get_supported_types ());
                FileUtils.unlink (desktop);
                FileUtils.unlink (executable);
            }
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/moonlight-streaming-preferences", () => {
        try {
            var directory = workspace + "/config/Moonlight Game Streaming Project";
            var settings_file = directory + "/Moonlight.conf";
            var executable = workspace + "/AppImages/moonlight.appimage";
            FileUtils.unlink (settings_file);
            DirUtils.create_with_parents (Path.get_dirname (executable), 0700);
            FileUtils.symlink ("/bin/true", executable);

            var option = catalogue_option ("apps-moonlight");
            inspect_option (option);
            assert (option.state == OptionState.PARTIAL);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var settings = new KeyFile ();
            settings.load_from_file (settings_file, KeyFileFlags.NONE);
            assert_cmpint (settings.get_integer ("General", "width"), CompareOperator.EQ, 1280);
            assert_cmpint (settings.get_integer ("General", "height"), CompareOperator.EQ, 720);
            assert_cmpint (settings.get_integer ("General", "fps"), CompareOperator.EQ, 24);
            assert_cmpint (settings.get_integer ("General", "bitrate"), CompareOperator.EQ, 4000);
            assert_cmpint (settings.get_integer ("General", "windowmode"), CompareOperator.EQ, 2);
            assert_cmpint (settings.get_integer ("General", "capturesyskeys"), CompareOperator.EQ, 2);
            assert (settings.get_boolean ("General", "keepawake"));

            settings.set_integer ("General", "fps", 60);
            settings.set_boolean ("General", "keepawake", false);
            settings.set_boolean ("General", "autoadjustbitrate", false);
            settings.set_string ("hosts", "1\\hostname", "Paired fixture PC");
            FileUtils.set_contents (settings_file, settings.to_data ());
            inspect_option (option);
            assert (option.state == OptionState.PARTIAL);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            settings.load_from_file (settings_file, KeyFileFlags.NONE);
            assert_cmpint (settings.get_integer ("General", "fps"), CompareOperator.EQ, 24);
            assert (settings.get_boolean ("General", "keepawake"));
            assert (!settings.get_boolean ("General", "autoadjustbitrate"));
            assert_cmpstr (settings.get_string ("hosts", "1\\hostname"), CompareOperator.EQ, "Paired fixture PC");
            assert_cmpstr (FileUtils.read_link (executable), CompareOperator.EQ, "/bin/true");

            FileUtils.unlink (settings_file);
            FileUtils.unlink (executable);
            FileUtils.unlink (workspace + "/data/applications/winq4-moonlight.desktop");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/mpv-preserves-other-keys", () => {
        try {
            var directory = workspace + "/config/mpv";
            DirUtils.create_with_parents (directory + "/script-opts", 0700);
            FileUtils.set_contents (directory + "/mpv.conf",
                "volume=42\nkeep-open=no\nwatch-later-options-remove=volume,speed\nwatch-later-options-remove=gamma\n");
            FileUtils.set_contents (directory + "/script-opts/modernz.conf",
                "window_top_bar=always\nlayout=compact\nicon_theme=material\nicon_style=outline\ntimems=no\nsubtitles_button=no\naudio_tracks_button=no\nseekbar_height=large\nnibbles_style=bar\n");
            FileUtils.set_contents (directory + "/script-opts/thumbfast.conf", "network=yes\n");
            var option = catalogue_option ("applications-mpv");
            assert ("applications-modernz" in option.dependencies);
            assert ("applications-thumbfast" in option.dependencies);
            apply_option (option);
            string content;
            FileUtils.get_contents (directory + "/mpv.conf", out content);
            assert (content.contains ("volume=42"));
            assert (content.contains ("keep-open=always"));
            assert (!content.contains ("keep-open=no"));
            assert (content.contains ("osc=no"));
            assert (content.contains ("watch-later-options-remove=sub-pos"));
            assert (content.contains ("watch-later-options-remove=volume,speed"));
            assert (content.contains ("watch-later-options-remove=gamma"));
            assert_cmpuint (content.split ("watch-later-options-remove=sub-pos").length, CompareOperator.EQ, 2);
            var saved = content;
            FileUtils.get_contents (directory + "/script-opts/modernz.conf", out content);
            assert (content.contains ("window_top_bar=always"));
            assert (content.contains ("layout=default"));
            assert (content.contains ("icon_theme=fluent"));
            assert (content.contains ("icon_style=mixed"));
            assert (content.contains ("timems=yes"));
            assert (content.contains ("subtitles_button=yes"));
            assert (content.contains ("audio_tracks_button=yes"));
            assert (content.contains ("seekbar_height=medium"));
            assert (content.contains ("nibbles_style=triangle"));
            assert (!content.contains ("layout=compact"));
            assert (!content.contains ("icon_theme=material"));
            assert (!content.contains ("timems=no"));
            assert (!content.contains ("subtitles_button=no"));
            assert (!content.contains ("audio_tracks_button=no"));
            var saved_modernz = content;
            apply_option (option);
            FileUtils.get_contents (directory + "/mpv.conf", out content);
            assert_cmpstr (content, CompareOperator.EQ, saved);
            FileUtils.get_contents (directory + "/script-opts/modernz.conf", out content);
            assert_cmpstr (content, CompareOperator.EQ, saved_modernz);
            FileUtils.get_contents (directory + "/script-opts/thumbfast.conf", out content);
            assert_cmpstr (content, CompareOperator.EQ, "network=yes\n");
            assert (option.state == OptionState.MATCHING);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/modernz-requires-font-and-backs-up-uosc", () => {
        try {
            var directory = workspace + "/config/mpv";
            DirUtils.create_with_parents (directory + "/scripts/uosc", 0700);
            DirUtils.create_with_parents (directory + "/fonts", 0700);
            DirUtils.create_with_parents (directory + "/script-opts", 0700);
            FileUtils.set_contents (directory + "/scripts/modernz.lua", "existing ModernZ script");
            FileUtils.set_contents (directory + "/scripts/thumbfast.lua", "existing thumbfast script");
            FileUtils.set_contents (directory + "/scripts/uosc/main.lua", "old uosc script");
            FileUtils.set_contents (directory + "/scripts/personal.lua", "personal script");
            File.new_for_path (directory + "/scripts/uosc.lua").make_symbolic_link ("personal.lua");
            FileUtils.set_contents (directory + "/scripts/uosc_shared.lua", "old uosc library");
            FileUtils.set_contents (directory + "/script-opts/modernz.conf", "layout=compact\n");
            FileUtils.set_contents (directory + "/fonts/personal.ttf", "personal font");
            var option = catalogue_option ("applications-modernz");
            inspect_option (option);
            assert (option.state != OptionState.MATCHING);
            FileUtils.set_contents (directory + "/fonts/modernz-icons.ttf", "existing ModernZ font");
            inspect_option (option);
            assert (option.state == OptionState.PARTIAL);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            assert (!FileUtils.test (directory + "/scripts/uosc", FileTest.EXISTS));
            assert (!FileUtils.test (directory + "/scripts/uosc.lua", FileTest.IS_SYMLINK));
            assert (!FileUtils.test (directory + "/scripts/uosc_shared.lua", FileTest.EXISTS));
            var backups = File.new_for_path (workspace + "/state/winq4/backups/applications-modernz")
                .enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            var saved = backups.next_file ();
            assert (saved != null);
            var backup = workspace + "/state/winq4/backups/applications-modernz/" + saved.get_name ();
            string content;
            FileUtils.get_contents (backup + "/uosc/main.lua", out content);
            assert_cmpstr (content, CompareOperator.EQ, "old uosc script");
            assert_cmpstr (FileUtils.read_link (backup + "/uosc.lua"), CompareOperator.EQ, "personal.lua");
            FileUtils.get_contents (backup + "/uosc_shared.lua", out content);
            assert_cmpstr (content, CompareOperator.EQ, "old uosc library");
            foreach (var retained in new string[] { "scripts/modernz.lua", "scripts/thumbfast.lua", "scripts/personal.lua",
                "script-opts/modernz.conf", "fonts/modernz-icons.ttf", "fonts/personal.ttf" }) {
                FileUtils.get_contents (directory + "/" + retained, out content);
                assert_cmpstr (content, CompareOperator.EQ,
                    retained == "scripts/modernz.lua" ? "existing ModernZ script" :
                    retained == "scripts/thumbfast.lua" ? "existing thumbfast script" :
                    retained == "scripts/personal.lua" ? "personal script" :
                    retained == "script-opts/modernz.conf" ? "layout=compact\n" :
                    retained == "fonts/modernz-icons.ttf" ? "existing ModernZ font" : "personal font");
            }
            var thumbfast = catalogue_option ("applications-thumbfast");
            inspect_option (thumbfast);
            assert (thumbfast.state == OptionState.MATCHING);
            apply_option (thumbfast);
            apply_option (option);
            assert (backups.next_file () == null);
            backups.close ();
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-preserves-personal-data", () => {
        try {
            var directory = workspace + "/.mozilla/firefox";
            DirUtils.create_with_parents (directory + "/personal", 0700);
            FileUtils.set_contents (directory + "/profiles.ini", "[Profile0]\nName=personal\nIsRelative=1\nPath=personal\nDefault=1\n");
            FileUtils.set_contents (directory + "/personal/user.js", "user_pref(\"personal.preference\", true);\n");
            FileUtils.set_contents (directory + "/personal/places.sqlite", "personal history sentinel");
            FileUtils.set_contents (directory + "/personal/logins.json", "saved login sentinel");
            FileUtils.set_contents (directory + "/personal/key4.db", "credential key sentinel");
            FileUtils.set_contents (directory + "/personal/cookies.sqlite", "signed-in cookie sentinel");
            DirUtils.create_with_parents (directory + "/personal/extensions", 0700);
            FileUtils.set_contents (directory + "/personal/extensions/personal@example.test.xpi", "personal addon sentinel");
            var option = catalogue_option ("browsers-firefox");
            apply_option (option);
            string content;
            FileUtils.get_contents (directory + "/personal/user.js", out content);
            assert (content.contains ("personal.preference"));
            assert (content.contains ("sidebar.verticalTabs"));
            assert (option.state == OptionState.MATCHING);
            FileUtils.get_contents (directory + "/personal/places.sqlite", out content);
            assert_cmpstr (content, CompareOperator.EQ, "personal history sentinel");
            FileUtils.get_contents (directory + "/personal/logins.json", out content);
            assert_cmpstr (content, CompareOperator.EQ, "saved login sentinel");
            FileUtils.get_contents (directory + "/personal/key4.db", out content);
            assert_cmpstr (content, CompareOperator.EQ, "credential key sentinel");
            FileUtils.get_contents (directory + "/personal/cookies.sqlite", out content);
            assert_cmpstr (content, CompareOperator.EQ, "signed-in cookie sentinel");
            FileUtils.get_contents (directory + "/personal/extensions/personal@example.test.xpi", out content);
            assert_cmpstr (content, CompareOperator.EQ, "personal addon sentinel");
            Posix.symlink ("stale-process", directory + "/personal/lock");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            FileUtils.remove (directory + "/personal/lock");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-install-default-precedes-legacy-profile-order", () => {
        try {
            var directory = workspace + "/.mozilla/firefox";
            DirUtils.create_with_parents (directory + "/legacy-default", 0700);
            DirUtils.create_with_parents (directory + "/installed-default", 0700);
            var legacy = "user_pref(\"legacy.personal.preference\", true);\n";
            var installed = "user_pref(\"installed.personal.preference\", true);\n";
            FileUtils.set_contents (directory + "/legacy-default/user.js", legacy);
            FileUtils.set_contents (directory + "/installed-default/user.js", installed);
            FileUtils.set_contents (directory + "/installed-default/prefs.js", "personal preference sentinel");
            var profiles = "[Profile1]\nName=Legacy\nIsRelative=1\nPath=legacy-default\nDefault=1\n\n[Profile0]\nName=Installed\nIsRelative=1\nPath=installed-default\n\n";
            var installation = "[InstallFixture]\nDefault=installed-default\nLocked=1\n\n";
            FileUtils.set_contents (directory + "/profiles.ini", profiles + installation);
            var option = catalogue_option ("browsers-firefox");
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            string configured;
            FileUtils.get_contents (directory + "/installed-default/user.js", out configured);
            assert (configured.has_prefix (installed));
            assert (configured.contains ("sidebar.verticalTabs"));
            string retained;
            FileUtils.get_contents (directory + "/legacy-default/user.js", out retained);
            assert_cmpstr (retained, CompareOperator.EQ, legacy);
            FileUtils.set_contents (directory + "/profiles.ini", installation + profiles);
            inspect_option (option);
            assert (option.state == OptionState.MATCHING);
            string reordered;
            FileUtils.get_contents (directory + "/installed-default/user.js", out reordered);
            assert_cmpstr (reordered, CompareOperator.EQ, configured);
            FileUtils.get_contents (directory + "/installed-default/prefs.js", out retained);
            assert_cmpstr (retained, CompareOperator.EQ, "personal preference sentinel");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-stale-native-lock-is-retained-and-held-during-updates", () => {
        try {
            var directory = workspace + "/.mozilla/firefox/lock-fixture";
            DirUtils.create_with_parents (directory, 0700);
            FileUtils.set_contents (workspace + "/.mozilla/firefox/profiles.ini", "[InstallFixture]\nDefault=lock-fixture\n");
            var lock_path = directory + "/.parentlock";
            FileUtils.set_contents (lock_path, "existing lock metadata sentinel");
            var signature = "127.0.1.1:+%d".printf (Posix.getpid ());
            Posix.symlink (signature, directory + "/lock");
            var option = catalogue_option ("browsers-firefox");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            bool held_during_update = false;
            option.output.connect ((message) => {
                if (!message.has_prefix ("Updated "))
                    return;
                try {
                    var probe = new Subprocess.newv ({ "python3", "-c",
                        "import fcntl,sys; f=open(sys.argv[1],'r+');\ntry: fcntl.lockf(f,fcntl.LOCK_EX|fcntl.LOCK_NB)\nexcept BlockingIOError: sys.exit(0)\nelse: sys.exit(3)", lock_path }, SubprocessFlags.NONE);
                    probe.wait_check ();
                    held_during_update = true;
                } catch (Error error) {
                    Test.message (error.message);
                    Test.fail ();
                }
            });
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            assert (held_during_update);
            assert_cmpstr (FileUtils.read_link (directory + "/lock"), CompareOperator.EQ, signature);
            string metadata;
            FileUtils.get_contents (lock_path, out metadata);
            assert_cmpstr (metadata, CompareOperator.EQ, "existing lock metadata sentinel");
            var released = new Subprocess.newv ({ "python3", "-c",
                "import fcntl,sys; f=open(sys.argv[1],'r+'); fcntl.lockf(f,fcntl.LOCK_EX|fcntl.LOCK_NB)", lock_path }, SubprocessFlags.NONE);
            released.wait_check ();
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-active-native-lock-prevents-changes", () => {
        Subprocess? holder = null;
        try {
            var directory = workspace + "/.mozilla/firefox/busy-fixture";
            DirUtils.create_with_parents (directory, 0700);
            FileUtils.set_contents (workspace + "/.mozilla/firefox/profiles.ini", "[InstallFixture]\nDefault=busy-fixture\n");
            FileUtils.set_contents (directory + "/user.js", "personal preference sentinel");
            holder = new Subprocess.newv ({ "python3", "-c",
                "import fcntl,sys; f=open(sys.argv[1],'a+'); fcntl.lockf(f,fcntl.LOCK_EX|fcntl.LOCK_NB); print('locked',flush=True); sys.stdin.read()", directory + "/.parentlock" }, SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDOUT_PIPE);
            var reader = new DataInputStream (holder.get_stdout_pipe ());
            assert_cmpstr (reader.read_line (), CompareOperator.EQ, "locked");
            var option = catalogue_option ("browsers-firefox");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (option.current.contains ("Close Firefox"));
            var loop = new MainLoop ();
            bool rejected = false;
            option.perform.begin (PlanAction.APPLY, null, (object, result) => {
                try {
                    option.perform.end (result);
                    Test.fail ();
                } catch (Error error) {
                    rejected = true;
                }
                loop.quit ();
            });
            loop.run ();
            assert (rejected);
            string retained;
            FileUtils.get_contents (directory + "/user.js", out retained);
            assert_cmpstr (retained, CompareOperator.EQ, "personal preference sentinel");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (holder != null) {
                try {
                    holder.get_stdin_pipe ().close ();
                    holder.wait_check ();
                } catch (Error error) {
                    Test.message (error.message);
                    Test.fail ();
                }
            }
        }
    });




    Test.add_func ("/options/native-settings-and-notifications", () => {
        try {
            var directory = workspace + "/system-low/glib-2.0/schemas";
            compile_sandbox_schema (directory, """
                <schemalist>
                  <schema id="org.gnome.Console" path="/org/gnome/Console/">
                    <key name="ignore-scrollback-limit" type="b"><default>false</default></key>
                  </schema>
                </schemalist>
                """);
            var source = new SettingsSchemaSource.from_directory (directory, null, false);
            var settings = new Settings.full (source.lookup ("org.gnome.Console", false), null, null);
            var option = catalogue_option ("development-console");
            uint changes = 0;
            option.notify["state"].connect (() => changes++);
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (settings.get_boolean ("ignore-scrollback-limit"));
            assert (option.state == OptionState.MATCHING);
            assert_cmpuint (changes, CompareOperator.GE, 2);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });




    Test.add_func ("/options/gtk-controls-preserve-existing-account-themes", () => {
        try {
            var gtk3 = workspace + "/config/gtk-3.0";
            var gtk4 = workspace + "/config/gtk-4.0";
            DirUtils.create_with_parents (gtk3, 0700);
            DirUtils.create_with_parents (gtk4, 0700);
            string gtk3_settings = "[Settings]\ngtk-theme-name=Q4OS02\n";
            string gtk4_settings = "[Settings]\ngtk-theme-name=Adwaita\n";
            string gtk3_css = "button { margin: 2px; }\n";
            var gtk4_theme = workspace + "/gtk4-settings.ini";
            FileUtils.set_contents (gtk3 + "/settings.ini", gtk3_settings);
            FileUtils.set_contents (gtk4_theme, gtk4_settings);
            File.new_for_path (gtk4 + "/settings.ini").make_symbolic_link (gtk4_theme);
            FileUtils.set_contents (gtk3 + "/gtk.css", gtk3_css);
            File.new_for_path (gtk4 + "/gtk.css").make_symbolic_link (gtk3 + "/gtk.css");

            var option = catalogue_option ("appearance-gtk-controls");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var settings = new KeyFile ();
            settings.load_from_file (gtk3 + "/settings.ini", KeyFileFlags.NONE);
            assert_cmpstr (settings.get_string ("Settings", "gtk-theme-name"), CompareOperator.EQ, "Q4OS02");
            assert (!settings.get_boolean ("Settings", "gtk-overlay-scrolling"));
            settings.load_from_file (gtk4 + "/settings.ini", KeyFileFlags.NONE);
            assert_cmpstr (settings.get_string ("Settings", "gtk-theme-name"), CompareOperator.EQ, "Adwaita");
            assert (!settings.get_boolean ("Settings", "gtk-overlay-scrolling"));
            string updated;
            FileUtils.get_contents (gtk3 + "/gtk.css", out updated);
            assert (updated.has_prefix (gtk3_css) && updated.contains ("-GtkScrollbar-has-backward-stepper"));
            FileUtils.get_contents (gtk4 + "/gtk.css", out updated);
            assert (updated.has_prefix (gtk3_css) && updated.contains ("progressbar > text"));
            assert (!updated.contains ("-GtkScrollbar"));
            FileUtils.get_contents (gtk4_theme, out updated);
            assert_cmpstr (updated, CompareOperator.EQ, gtk4_settings);

            var backups = File.new_for_path (workspace + "/state/winq4/backups/appearance-gtk-controls");
            var generations = backups.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            var generation = generations.next_file ();
            assert (generation != null);
            var saved = backups.get_child (generation.get_name ()).get_path ();
            FileUtils.get_contents (saved + "/settings.ini", out updated);
            assert_cmpstr (updated, CompareOperator.EQ, gtk3_settings);
            assert_cmpstr (FileUtils.read_link (saved + "/gtk-4.0-settings.ini"), CompareOperator.EQ, gtk4_theme);
            FileUtils.get_contents (saved + "/gtk.css", out updated);
            assert_cmpstr (updated, CompareOperator.EQ, gtk3_css);
            assert_cmpstr (FileUtils.read_link (saved + "/gtk-4.0-gtk.css"), CompareOperator.EQ, gtk3 + "/gtk.css");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/desktop-fonts-preserve-account-appearance", () => {
        try {
            var trinity = workspace + "/trinity/share/config";
            var gtk3 = workspace + "/config/gtk-3.0";
            DirUtils.create_with_parents (trinity, 0700);
            DirUtils.create_with_parents (gtk3, 0700);
            FileUtils.set_contents (trinity + "/kdesktoprc", "[ScreenSaver]\nTimeout=1800\n");
            var tray_path = trinity + "/systemtray_panelappletrc";
            var gtk2_path = workspace + "/.gtkrc-q4os";
            FileUtils.set_contents (gtk2_path, "style \"user-font\"\n{\n  font_name=\"Tahoma\"\n}\ngtk-font-name=\"Tahoma 8\"\n");
            string gtk3_original = "[Settings]\ngtk-theme-name=Q4OS02\ngtk-font-name=Tahoma 8\n";
            var gtk3_target = workspace + "/shared-gtk-font.ini";
            FileUtils.set_contents (gtk3_target, gtk3_original);
            FileUtils.set_contents (gtk3 + "/settings_trinity.ini", gtk3_original);
            var gtk3_settings = File.new_for_path (gtk3 + "/settings.ini");
            if (gtk3_settings.query_exists ())
                gtk3_settings.delete ();
            gtk3_settings.make_symbolic_link (gtk3_target);

            var option = catalogue_option ("appearance-desktop-fonts");
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            assert (!FileUtils.test (tray_path, FileTest.EXISTS));
            FileUtils.set_contents (tray_path, "[Plain]\nForeground_Color=255,255,255\nFont=Tahoma,8,-1,5,50,0,0,0,0,0\n");
            apply_option (option);
            assert (option.state == OptionState.MATCHING);

            var interface_font = "Atkinson Hyperlegible Next";
            var fixed_font = "Monaspace Krypton NF";
            string content;
            FileUtils.get_contents (gtk2_path, out content);
            assert (content.contains ("{\n  font_name=\"" + interface_font + "\"\n}"));
            assert (content.contains ("gtk-font-name=\"" + interface_font + " 8\""));
            FileUtils.get_contents (gtk3_target, out content);
            assert_cmpstr (content, CompareOperator.EQ, gtk3_original);
            var settings = new KeyFile ();
            foreach (var filename in new string[] {gtk3_settings.get_path (), gtk3 + "/settings_trinity.ini"}) {
                settings.load_from_file (filename, KeyFileFlags.NONE);
                assert_cmpstr (settings.get_string ("Settings", "gtk-theme-name"), CompareOperator.EQ, "Q4OS02");
                assert_cmpstr (settings.get_string ("Settings", "gtk-font-name"), CompareOperator.EQ, interface_font + " 8");
            }
            settings.load_from_file (trinity + "/kdeglobals", KeyFileFlags.NONE);
            assert (settings.get_string ("General", "fixed").has_prefix (fixed_font + ",8,"));
            assert (settings.get_string ("WM", "activeFont").has_prefix (interface_font + ",10,-1,5,75,"));
            settings.load_from_file (trinity + "/kdesktoprc", KeyFileFlags.NONE);
            assert (settings.get_string ("FMSettings", "StandardFont").has_prefix (interface_font + ",8,"));
            assert_cmpint (settings.get_integer ("ScreenSaver", "Timeout"), CompareOperator.EQ, 1800);
            settings.load_from_file (trinity + "/konsolerc", KeyFileFlags.NONE);
            assert (settings.get_string ("Desktop Entry", "defaultfont").has_prefix (fixed_font + ",8,"));
            settings.load_from_file (tray_path, KeyFileFlags.NONE);
            foreach (var group in new string[] {"Plain", "Date"})
                assert (settings.get_string (group, "Font").has_prefix (interface_font + ",8,"));
            assert_cmpstr (settings.get_string ("Plain", "Foreground_Color"), CompareOperator.EQ, "255,255,255");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/system-dark-mode-reverts-to-light", () => {
        var previous_schemas = Environment.get_variable ("GSETTINGS_SCHEMA_DIR");
        try {
            var directory = workspace + "/dark-mode-schemas";
            compile_sandbox_schema (directory, """
                <schemalist>
                  <schema id="org.gnome.desktop.interface" path="/org/gnome/desktop/interface/">
                    <key name="color-scheme" type="s"><default>'default'</default></key>
                  </schema>
                </schemalist>
                """);
            Environment.set_variable ("GSETTINGS_SCHEMA_DIR", directory, true);
            var source = new SettingsSchemaSource.from_directory (directory, null, false);
            var settings = new Settings.full (source.lookup ("org.gnome.desktop.interface", false), null, null);
            var option = catalogue_option ("appearance-dark-mode");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert_cmpstr (settings.get_string ("color-scheme"), CompareOperator.EQ, "prefer-dark");
            assert (option.can_remove);
            apply_option (option, PlanAction.REMOVE);
            assert_cmpstr (settings.get_string ("color-scheme"), CompareOperator.EQ, "prefer-light");
            assert (option.state == OptionState.DIFFERENT);
            assert (!option.can_remove);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (previous_schemas != null)
                Environment.set_variable ("GSETTINGS_SCHEMA_DIR", previous_schemas, true);
            else
                Environment.unset_variable ("GSETTINGS_SCHEMA_DIR");
        }
    });

    Test.add_func ("/options/firefox-clean-profile", () => {
        try {
            FileUtils.remove (workspace + "/.mozilla/firefox/profiles.ini");
            var option = catalogue_option ("browsers-firefox");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            var profiles = new KeyFile ();
            profiles.load_from_file (workspace + "/.mozilla/firefox/profiles.ini", KeyFileFlags.NONE);
            assert_cmpstr (profiles.get_string ("Profile0", "Path"), CompareOperator.EQ, "winq4.default");
            assert (FileUtils.test (workspace + "/.mozilla/firefox/winq4.default/user.js", FileTest.EXISTS));
            assert (FileUtils.test (workspace + "/.mozilla/firefox/personal/places.sqlite", FileTest.EXISTS));
            assert (option.state == OptionState.MATCHING);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/theme-requires-the-real-addon", () => {
        try {
            var directory = workspace + "/.mozilla/firefox/winq4.default";
            DirUtils.create_with_parents (directory + "/extensions", 0700);
            FileUtils.set_contents (directory + "/user.js", "user_pref(\"extensions.activeThemeID\", \"{9e0d0c26-e659-4f2d-bbeb-25b86baae860}\");\n");
            FileUtils.set_contents (directory + "/extensions/{9e0d0c26-e659-4f2d-bbeb-25b86baae860}.xpi", "not the theme");
            var option = catalogue_option ("browsers-firefox-theme");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (!option.current.contains ("2 of 2"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-retains-existing-theme-addon", () => {
        try {
            var directory = workspace + "/.mozilla/firefox/winq4.default";
            var path = directory + "/extensions/{9e0d0c26-e659-4f2d-bbeb-25b86baae860}.xpi";
            var creator = new Subprocess.newv ({ "python3", "-c",
                "import json,sys,zipfile; manifest={'manifest_version':2,'name':'Existing Biscuit','version':'1.1','theme':{'colors':{'frame':'#000000','tab_background_text':'#ffffff'}},'browser_specific_settings':{'gecko':{'id':'{9e0d0c26-e659-4f2d-bbeb-25b86baae860}'}}}; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('manifest.json',json.dumps(manifest)); z.close()", path }, SubprocessFlags.NONE);
            creator.wait_check ();
            var before = Checksum.compute_for_bytes (ChecksumType.SHA256, File.new_for_path (path).load_bytes ());
            FileUtils.set_contents (directory + "/extensions/personal@example.test.xpi", "unrelated addon sentinel");
            FileUtils.set_contents (directory + "/user.js", "user_pref(\"personal.preference\", true);\n");
            var option = catalogue_option ("browsers-firefox-theme");
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            assert_cmpstr (Checksum.compute_for_bytes (ChecksumType.SHA256, File.new_for_path (path).load_bytes ()), CompareOperator.EQ, before);
            string content;
            FileUtils.get_contents (directory + "/extensions/personal@example.test.xpi", out content);
            assert_cmpstr (content, CompareOperator.EQ, "unrelated addon sentinel");
            FileUtils.get_contents (directory + "/user.js", out content);
            assert (content.contains ("personal.preference"));
            assert (content.contains ("extensions.activeThemeID"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/firefox-preferences-and-theme-retain-separate-blocks", () => {
        try {
            var directory = workspace + "/.mozilla/firefox/winq4.default";
            DirUtils.create_with_parents (directory + "/extensions", 0700);
            FileUtils.set_contents (workspace + "/.mozilla/firefox/profiles.ini", "[Profile0]\nName=Fixture\nIsRelative=1\nPath=winq4.default\nDefault=1\n");
            var path = directory + "/extensions/{9e0d0c26-e659-4f2d-bbeb-25b86baae860}.xpi";
            var creator = new Subprocess.newv ({ "python3", "-c",
                "import json,sys,zipfile; manifest={'manifest_version':2,'name':'Existing Biscuit','version':'1.1','theme':{'colors':{'frame':'#000000','tab_background_text':'#ffffff'}},'browser_specific_settings':{'gecko':{'id':'{9e0d0c26-e659-4f2d-bbeb-25b86baae860}'}}}; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('manifest.json',json.dumps(manifest)); z.close()", path }, SubprocessFlags.NONE);
            creator.wait_check ();
            var before = Checksum.compute_for_bytes (ChecksumType.SHA256, File.new_for_path (path).load_bytes ());
            var personal = "user_pref(\"personal.preference\", true);\n// Personal note: // BEGIN WinQ4 browsers-firefox\n-theme\n";
            FileUtils.set_contents (directory + "/user.js", personal);
            var theme = catalogue_option ("browsers-firefox-theme");
            var preferences = catalogue_option ("browsers-firefox");
            apply_option (theme);
            apply_option (preferences);
            inspect_option (theme);
            inspect_option (preferences);
            assert (theme.state == OptionState.MATCHING);
            assert (preferences.state == OptionState.MATCHING);
            string content;
            FileUtils.get_contents (directory + "/user.js", out content);
            assert (content.has_prefix (personal));
            foreach (var identity in new string[] { "browsers-firefox", "browsers-firefox-theme" }) {
                var beginning = new Regex ("^// BEGIN WinQ4 " + Regex.escape_string (identity) + "$", RegexCompileFlags.MULTILINE);
                var ending = new Regex ("^// END WinQ4 " + Regex.escape_string (identity) + "$", RegexCompileFlags.MULTILINE);
                assert (beginning.match (content));
                assert (ending.match (content));
            }
            var desired = resources_lookup_data ("/com/rispeng/WinQ4/payloads/firefox/user.js", ResourceLookupFlags.NONE);
            content = content.replace (((string) desired.get_data ()).substring (0, (int) desired.get_size ()), "user_pref(\"fixture.preference\", true);\n");
            FileUtils.set_contents (directory + "/user.js", content);
            apply_option (preferences);
            inspect_option (theme);
            assert (theme.state == OptionState.MATCHING);
            assert (preferences.state == OptionState.MATCHING);
            FileUtils.get_contents (directory + "/user.js", out content);
            assert (content.has_prefix (personal));
            assert (!content.contains ("fixture.preference"));
            assert_cmpstr (Checksum.compute_for_bytes (ChecksumType.SHA256, File.new_for_path (path).load_bytes ()), CompareOperator.EQ, before);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/vivaldi-preserves-personal-profile-and-launcher", () => {
        if (Environment.find_program_in_path ("vivaldi-stable") == null || Posix.getuid () == 0) {
            Test.skip ("Vivaldi's native profile settings require the browser and an unprivileged user.");
            return;
        }
        try {
            var directory = workspace + "/config/vivaldi";
            DirUtils.create_with_parents (directory + "/Default", 0700);
            DirUtils.create_with_parents (workspace + "/data/applications", 0700);
            var fixture = new Json.Parser ();
            fixture.load_from_data ("""
                {"account_info":[{"test_signin_marker":"retained"}],"default_search_provider":{"guid":"personal-search"},
                 "default_search_provider_data":{"template_url_data":{"url":"https://search.example.test/"}},
                 "vivaldi":{"dashboard":{"enabled":true,"widgets":[{"personal_widget":true}]},
                            "windows":{"use_native_decoration":false},
                            "bookmarks":{"confirm_opening":true,"open_in_new_tab":false,"personal_bookmark_setting":true},
                            "address_bar":{"inline_search":{"enabled":false}},
                            "startpage":{"navigation_shorcuts":true},
                            "panels":{"elements":[{"id":"PersonalWebPanel","personal_panel":true},{"id":"PanelBookmarks","personal_marker":true}]},
                            "toolbars":{"navigation":["PersonalToolbarControl","Back"],"panel":["personal-web-panel"]},
                            "startup":{"first_seen_version":"personal-first","last_seen_version":"personal-last"}}}
                """);
            var native = new Json.Parser ();
            native.load_from_file ("/opt/vivaldi/resources/vivaldi/prefs_definitions.json");
            var stock = native.get_root ().get_object ().get_object_member ("vivaldi").get_object_member ("panels")
                .get_object_member ("web").get_object_member ("elements").get_array_member ("default");
            var stock_panel = stock.get_object_element (0);
            var stock_id = stock_panel.get_string_member ("id");
            var edited_panel = stock.get_element (1).copy ();
            var edited_panel_id = edited_panel.get_object ().get_string_member ("id");
            edited_panel.get_object ().set_string_member ("title", "Personalized default panel");
            var fixture_vivaldi = fixture.get_root ().get_object ().get_object_member ("vivaldi");
            var fixture_web_panels = new Json.Object ();
            fixture_vivaldi.get_object_member ("panels").set_object_member ("web", fixture_web_panels);
            var fixture_web_panel_list = new Json.Array ();
            fixture_web_panel_list.add_element (stock.get_element (0).copy ());
            fixture_web_panel_list.add_element (edited_panel);
            var personal_web_panel = new Json.Object ();
            personal_web_panel.set_string_member ("id", "personal-web-panel");
            personal_web_panel.set_string_member ("url", "https://panel.example.test/");
            fixture_web_panel_list.add_object_element (personal_web_panel);
            fixture_web_panels.set_array_member ("elements", fixture_web_panel_list);
            var fixture_panel_toolbar = fixture_vivaldi.get_object_member ("toolbars").get_array_member ("panel");
            fixture_panel_toolbar.add_string_element (stock_id);
            fixture_panel_toolbar.add_string_element (edited_panel_id);
            FileUtils.set_contents (directory + "/Default/Preferences", Json.to_string (fixture.get_root (), true));
            FileUtils.set_contents (directory + "/Local State", "{\"profile\":{\"personal_identity\":true}}");
            FileUtils.set_contents (directory + "/Default/Bookmarks", """
                {"roots":{"bookmark_bar":{"children":[{"id":"10","type":"folder","name":"My links",
                  "meta_info":{"Speeddial":"true","Description":"Personal folder"},"children":[
                    {"id":"11","type":"url","name":"Example","url":"https://bookmark.example.test/"}
                  ]}]}}}
                """);
            foreach (var name in new string[] { "History", "Login Data", "Cookies", "Extension State" })
                FileUtils.set_contents (directory + "/Default/" + name, "personal database sentinel");
            var launcher_path = workspace + "/data/applications/vivaldi-stable.desktop";
            FileUtils.set_contents (launcher_path, "[Desktop Entry]\nType=Application\nName=Personal Vivaldi\nExec=/usr/bin/python3 \"" +
                workspace + "/data/winq4/helpers/trinity-shortcut-helper\" browser-tab /usr/bin/vivaldi-stable " +
                "--user-data-dir=\"/personal browser profile\" --profile-directory=Personal --enable-features=PersonalFeature -- %U\n");
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            Json.Object? definition = null;
            foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
                if (node.get_object ().get_string_member ("id") == "browsers-vivaldi")
                    definition = node.get_object ();
            }
            assert (definition != null);
            var option = new Option (definition);
            var lock = File.new_for_path (directory + "/SingletonLock");
            lock.make_symbolic_link ("test-active-profile");
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            lock.delete ();
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var preferences = new Json.Parser ();
            preferences.load_from_file (directory + "/Default/Preferences");
            var current = preferences.get_root ().get_object ();
            assert (current.has_member ("account_info"));
            var google = "485bf7d3-0215-45af-87dc-538868000001";
            foreach (var key in new string[] { "guid", "guid_private", "guid_search_field", "guid_search_field_private", "guid_speeddials", "guid_speeddials_private", "guid_image" })
                assert_cmpstr (current.get_object_member ("default_search_provider").get_string_member (key), CompareOperator.EQ, google);
            var vivaldi = current.get_object_member ("vivaldi");
            assert (vivaldi.get_object_member ("windows").get_boolean_member ("use_native_decoration"));
            var bookmark_preferences = vivaldi.get_object_member ("bookmarks");
            assert (!bookmark_preferences.get_boolean_member ("confirm_opening"));
            assert (bookmark_preferences.get_boolean_member ("open_in_new_tab"));
            assert (bookmark_preferences.get_boolean_member ("personal_bookmark_setting"));
            assert (vivaldi.get_object_member ("address_bar").get_object_member ("inline_search").get_boolean_member ("enabled"));
            assert (!vivaldi.get_object_member ("startpage").get_boolean_member ("navigation_shorcuts"));
            assert (!vivaldi.get_object_member ("dashboard").get_boolean_member ("enabled"));
            assert_cmpuint (vivaldi.get_object_member ("dashboard").get_array_member ("widgets").get_length (), CompareOperator.EQ, 0);
            var bookmarks = new Json.Parser ();
            bookmarks.load_from_file (directory + "/Default/Bookmarks");
            var folder = bookmarks.get_root ().get_object ().get_object_member ("roots").get_object_member ("bookmark_bar").get_array_member ("children").get_object_element (0);
            assert (!folder.get_object_member ("meta_info").has_member ("Speeddial"));
            assert_cmpstr (folder.get_object_member ("meta_info").get_string_member ("Description"), CompareOperator.EQ, "Personal folder");
            assert_cmpstr (folder.get_array_member ("children").get_object_element (0).get_string_member ("url"), CompareOperator.EQ, "https://bookmark.example.test/");
            bool panel_retained = false;
            bool panel_metadata_retained = false;
            foreach (var panel in vivaldi.get_object_member ("panels").get_array_member ("elements").get_elements ()) {
                panel_retained = panel_retained || panel.get_object ().get_string_member ("id") == "PersonalWebPanel";
                panel_metadata_retained = panel_metadata_retained || panel.get_object ().has_member ("personal_marker");
            }
            assert (panel_retained && panel_metadata_retained);
            var web_panels = vivaldi.get_object_member ("panels").get_object_member ("web");
            var active_web_panels = web_panels.get_array_member ("elements");
            assert_cmpuint (active_web_panels.get_length (), CompareOperator.EQ, 2);
            assert_cmpstr (active_web_panels.get_object_element (0).get_string_member ("id"), CompareOperator.EQ, edited_panel_id);
            assert_cmpstr (active_web_panels.get_object_element (1).get_string_member ("url"), CompareOperator.EQ, "https://panel.example.test/");
            var removed_web_panels = web_panels.get_array_member ("removed_elements");
            bool stock_panel_removed = false;
            foreach (var item in removed_web_panels.get_elements ())
                stock_panel_removed = stock_panel_removed || item.get_object ().get_string_member ("id") == stock_id;
            assert (stock_panel_removed);
            var panel_toolbar = vivaldi.get_object_member ("toolbars").get_array_member ("panel");
            bool edited_panel_retained = false;
            bool personal_panel_retained = false;
            foreach (var control in panel_toolbar.get_elements ()) {
                assert (control.get_string () != stock_id);
                edited_panel_retained = edited_panel_retained || control.get_string () == edited_panel_id;
                personal_panel_retained = personal_panel_retained || control.get_string () == "personal-web-panel";
            }
            assert (edited_panel_retained && personal_panel_retained);
            bool toolbar_retained = false;
            foreach (var control in vivaldi.get_object_member ("toolbars").get_array_member ("navigation").get_elements ())
                toolbar_retained = toolbar_retained || control.get_string () == "PersonalToolbarControl";
            assert (toolbar_retained);
            assert_cmpstr (vivaldi.get_object_member ("startup").get_string_member ("first_seen_version"), CompareOperator.EQ, "personal-first");
            assert_cmpstr (vivaldi.get_object_member ("startup").get_string_member ("last_seen_version"), CompareOperator.EQ, "personal-last");
            var launcher = new KeyFile ();
            launcher.load_from_file (launcher_path, KeyFileFlags.NONE);
            var command = launcher.get_string ("Desktop Entry", "Exec");
            string[] launch_arguments;
            Shell.parse_argv (command, out launch_arguments);
            assert_cmpstr (launch_arguments[0], CompareOperator.EQ, "/usr/bin/vivaldi-stable");
            assert ("%U" in launch_arguments);
            assert (!("--" in launch_arguments));
            assert (command.contains ("--user-data-dir=\"/personal browser profile\""));
            assert (command.contains ("--profile-directory=Personal"));
            assert (command.contains ("--enable-features=PersonalFeature,VivaldiCssMods"));
            assert (command.contains ("--ozone-platform=x11"));
            foreach (var name in new string[] { "History", "Login Data", "Cookies", "Extension State" }) {
                string content;
                FileUtils.get_contents (directory + "/Default/" + name, out content);
                assert_cmpstr (content, CompareOperator.EQ, "personal database sentinel");
            }
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });



    Test.add_func ("/options/nautilus-activation-preserves-window-rules", () => {
        try {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            Option? option = null;
            foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
                var definition = node.get_object ();
                if (definition.get_string_member ("id") != "files-nautilus-explorer")
                    continue;
                var operation = definition.get_object_member ("operation");
                var files = new Json.Array ();
                foreach (var entry in operation.get_array_member ("files").get_elements ()) {
                    var path = entry.get_object ().get_string_member ("path");
                    if (path == "$TDE_CONFIG/twinrulesrc" || path == "$DATA/applications/org.gnome.Nautilus.desktop")
                        files.add_element (entry.copy ());
                }
                assert_cmpuint (files.get_length (), CompareOperator.EQ, 2);
                operation.remove_member ("required_applications");
                operation.set_array_member ("files", files);
                option = new Option (definition);
                break;
            }
            assert (option != null);
            var directory = workspace + "/trinity/share/config";
            DirUtils.create_with_parents (directory, 0700);
            var applications = workspace + "/data/applications";
            DirUtils.create_with_parents (applications, 0700);
            var launcher_path = applications + "/org.gnome.Nautilus.desktop";
            FileUtils.set_contents (launcher_path, "[Desktop Entry]\nName=Files\nType=Application\nExec=nautilus --new-window %U\n" +
                "DBusActivatable=true\n\n[Desktop Action new-window]\nExec=nautilus --new-window\n");
            var path = directory + "/twinrulesrc";
            FileUtils.set_contents (path,
                "# Existing window rules\n[General]\ncount=2\nfaq=0\nXftAntialias[$d]\n\n" +
                "[1]\nDescription=User focus rule\nXftHintStyle[fr][$d]\nwmclass=example\nfsplevel=3\nfsplevelrule=2\n\n" +
                "[2]\nDescription=User placement rule\nposition=20,40\npositionrule=2\n");

            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            var launcher = new KeyFile ();
            launcher.load_from_file (launcher_path, KeyFileFlags.NONE);
            assert_cmpstr (launcher.get_string ("Desktop Entry", "Exec"), CompareOperator.EQ,
                workspace + "/data/winq4/helpers/winq4-nautilus %U");
            assert (!launcher.get_boolean ("Desktop Entry", "DBusActivatable"));
            assert_cmpstr (launcher.get_string ("Desktop Action new-window", "Exec"), CompareOperator.EQ, "nautilus --new-window");
            var rules = new KeyFile ();
            string content;
            FileUtils.get_contents (path, out content);
            assert (content.contains ("faq=0\nXftAntialias[$d]\n"));
            assert (content.contains ("[2]\nDescription=User focus rule\nXftHintStyle[fr][$d]\n"));
            var parsed = content.replace ("XftAntialias[$d]\n", "").replace ("XftHintStyle[fr][$d]\n", "");
            rules.load_from_data (parsed, parsed.length, KeyFileFlags.KEEP_COMMENTS);
            assert_cmpint (rules.get_integer ("General", "count"), CompareOperator.EQ, 3);
            assert_cmpint (rules.get_integer ("General", "faq"), CompareOperator.EQ, 0);
            assert_cmpstr (rules.get_string ("1", "wmclass"), CompareOperator.EQ, "org.gnome.nautilus");
            assert_cmpint (rules.get_integer ("1", "types"), CompareOperator.EQ, 1);
            assert_cmpint (rules.get_integer ("1", "fsplevel"), CompareOperator.EQ, 0);
            assert_cmpint (rules.get_integer ("2", "fsplevel"), CompareOperator.EQ, 3);
            assert_cmpstr (rules.get_string ("3", "position"), CompareOperator.EQ, "20,40");
            assert (rules.get_comment (null, null).contains ("Existing window rules"));

            FileUtils.set_contents (path, content.replace ("fsplevel=0\n", "fsplevel=4\ntitle=Stale rule filter\ntitlematch=1\n"));
            apply_option (option);
            FileUtils.get_contents (path, out content);
            assert (content.contains ("faq=0\nXftAntialias[$d]\n"));
            assert (content.contains ("[2]\nDescription=User focus rule\nXftHintStyle[fr][$d]\n"));
            parsed = content.replace ("XftAntialias[$d]\n", "").replace ("XftHintStyle[fr][$d]\n", "");
            rules.load_from_data (parsed, parsed.length, KeyFileFlags.NONE);
            assert_cmpint (rules.get_integer ("General", "count"), CompareOperator.EQ, 3);
            assert_cmpint (rules.get_integer ("1", "fsplevel"), CompareOperator.EQ, 0);
            assert (!rules.has_key ("1", "titlematch"));
            assert_cmpstr (rules.get_string ("2", "wmclass"), CompareOperator.EQ, "example");
            assert_cmpstr (rules.get_string ("3", "position"), CompareOperator.EQ, "20,40");

            var malformed = content.replace ("XftAntialias[$d]\n", "XftAntialias[bad=locale][$d]\n");
            FileUtils.set_contents (path, malformed);
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            FileUtils.get_contents (path, out content);
            assert_cmpstr (content, CompareOperator.EQ, malformed);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/window-placement-migrates-the-software-centre-position-and-preserves-other-rules", () => {
        if (!FileUtils.test ("/opt/trinity/bin/kreadconfig", FileTest.IS_EXECUTABLE) ||
            !FileUtils.test ("/opt/trinity/bin/kwriteconfig", FileTest.IS_EXECUTABLE) ||
            !FileUtils.test ("/usr/lib/python3/dist-packages/Xlib/display.py", FileTest.IS_REGULAR)) {
            Test.skip ("Trinity configuration tools and Python Xlib are required.");
            return;
        }
        var home = workspace + "/placement-tde";
        var directory = home + "/share/config";
        var settings_path = directory + "/twinrc";
        var rules_path = directory + "/twinrulesrc";
        var previous_home = Environment.get_variable ("TDEHOME");
        try {
            DirUtils.create_with_parents (directory, 0700);
            Environment.set_variable ("TDEHOME", home, true);
            FileUtils.set_contents (settings_path, "[Windows]\nPlacement=Smart\nMoveMode=Opaque\n");
            FileUtils.set_contents (rules_path, """
                [General]
                count=2

                [1]
                Description=WinQ4: Remember Software Centre position
                wmclass=swcentre.exu
                windowrole=software-centre
                position=300,220
                positionrule=4

                [2]
                Description=Personal window placement
                wmclass=personal-app
                position=20,40
                positionrule=2
                """);
            var option = catalogue_option ("desktop-window-placement");
            inspect_option (option);
            assert (option.state == OptionState.DIFFERENT);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);

            var settings = new KeyFile ();
            settings.load_from_file (settings_path, KeyFileFlags.NONE);
            assert_cmpstr (settings.get_string ("Windows", "Placement"), CompareOperator.EQ, "Centered");
            assert_cmpstr (settings.get_string ("Windows", "MoveMode"), CompareOperator.EQ, "Opaque");

            var rules = new KeyFile ();
            rules.load_from_file (rules_path, KeyFileFlags.NONE);
            assert_cmpint (rules.get_integer ("General", "count"), CompareOperator.EQ, 1);
            assert_cmpstr (rules.get_string ("1", "wmclass"), CompareOperator.EQ, "personal-app");
            assert_cmpstr (rules.get_string ("1", "position"), CompareOperator.EQ, "20,40");
            assert (!rules.has_group ("2"));

            var positions = Path.build_filename (Environment.get_user_state_dir (), "winq4", "window-positions.json");
            var migrated = new Json.Parser ();
            migrated.load_from_file (positions);
            var position = migrated.get_root ().get_object ().get_array_member ("swcentre.exu");
            assert_cmpint ((int) position.get_int_element (0), CompareOperator.EQ, 300);
            assert_cmpint ((int) position.get_int_element (1), CompareOperator.EQ, 220);
            inspect_option (option);
            assert (option.state == OptionState.MATCHING);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            if (previous_home == null)
                Environment.unset_variable ("TDEHOME");
            else
                Environment.set_variable ("TDEHOME", previous_home, true);
        }
    });

    Test.add_func ("/options/nautilus-actions-retire-the-terminal-tab-and-preserve-personal-actions", () => {
        try {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            Option? option = null;
            foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
                var definition = node.get_object ();
                if (definition.get_string_member ("id") != "files-nautilus-actions")
                    continue;
                var operation = definition.get_object_member ("operation");
                operation.set_string_member ("kind", "configuration");
                operation.remove_member ("required_programs");
                option = new Option (definition);
                break;
            }
            assert (option != null);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            assert (FileUtils.test (workspace + "/data/nautilus-python/extensions/winq4-command.py", FileTest.IS_REGULAR));
            var path = workspace + "/.local/share/actions-for-nautilus/config.json";
            parser.load_from_file (path);
            var actions = parser.get_root ().get_object ().get_array_member ("actions");
            var retired = new Json.Object ();
            retired.set_string_member ("id", "winq4-open-terminal");
            actions.add_object_element (retired);
            var personal = new Json.Object ();
            personal.set_string_member ("id", "personal-terminal-menu");
            var nested = new Json.Array ();
            nested.add_object_element (retired);
            var retained = new Json.Object ();
            retained.set_string_member ("id", "personal-open-terminal");
            retained.set_string_member ("command_line", "my-terminal %U");
            nested.add_object_element (retained);
            personal.set_array_member ("actions", nested);
            actions.add_object_element (personal);
            FileUtils.set_contents (path, Json.to_string (parser.get_root (), true));

            inspect_option (option);
            assert (option.state == OptionState.PARTIAL);
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            parser.load_from_file (path);
            var configured = Json.to_string (parser.get_root (), false);
            assert (!configured.contains ("winq4-open-terminal"));
            assert (configured.contains ("winq4-execute-command"));
            assert (configured.contains ("personal-open-terminal"));
            assert (configured.contains ("my-terminal %U"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/nautilus-sidebar-preserves-existing-bookmarks", () => {
        try {
            var documents = workspace + "/records/Customer #1";
            var downloads = workspace + "/Incoming";
            DirUtils.create_with_parents (documents, 0700);
            DirUtils.create_with_parents (downloads, 0700);
            FileUtils.set_contents (workspace + "/config/user-dirs.dirs", """
                XDG_DOCUMENTS_DIR="$HOME/records/Customer #1"
                XDG_DOWNLOAD_DIR="$HOME/Incoming"
                XDG_MUSIC_DIR="$HOME/"
                XDG_PICTURES_DIR="$HOME/NotCreated"
                XDG_VIDEOS_DIR="$HOME/Incoming"
                """);
            var documents_uri = File.new_for_path (documents).get_uri ();
            var downloads_uri = File.new_for_path (downloads).get_uri ();
            var existing = documents_uri + " Work records\nsftp://files.example.org/team Team Files";
            var path = workspace + "/config/gtk-3.0/bookmarks";
            DirUtils.create_with_parents (Path.get_dirname (path), 0700);
            FileUtils.set_contents (path, existing);

            var option = catalogue_option ("files-nautilus-places");
            apply_option (option);
            assert (option.state == OptionState.MATCHING);
            string bookmarks;
            FileUtils.get_contents (path, out bookmarks);
            assert_cmpstr (bookmarks, CompareOperator.EQ, existing + "\n" + downloads_uri + "\ncomputer:/// Computer\n");

            apply_option (option);
            FileUtils.get_contents (path, out bookmarks);
            assert_cmpstr (bookmarks, CompareOperator.EQ, existing + "\n" + downloads_uri + "\ncomputer:/// Computer\n");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/readonly-config-is-unavailable", () => {
        try {
            var path = workspace + "/config/mpv/mpv.conf";
            FileUtils.set_contents (path, "keep-open=no\n");
            Posix.chmod (path, 0400);
            var option = catalogue_option ("applications-mpv");
            option.action = PlanAction.APPLY;
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (option.current.contains ("read-only"));
            assert (option.action == PlanAction.APPLY);
            Posix.chmod (path, 0600);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/options/invalid-json-does-not-overwrite", () => {
        try {
            var directory = workspace + "/invalid-json";
            DirUtils.create_with_parents (directory, 0700);
            var path = directory + "/config.json";
            FileUtils.set_contents (path, "[]");
            var definition = new Json.Parser ();
            definition.load_from_data ("{\"id\":\"test\",\"title\":\"JSON\",\"description\":\"JSON\",\"category\":\"files\",\"scope\":\"Your account\",\"risk\":\"Low\",\"desired\":\"Object\",\"details\":\"\",\"requires_admin\":false,\"dependencies\":[],\"operation\":{\"kind\":\"configuration\",\"files\":[{\"path\":\"" + path + "\",\"format\":\"json\",\"payload\":\"vivaldi/Preferences\"}]}}");
            var option = new Option (definition.get_root ().get_object ());
            inspect_option (option);
            assert (option.state == OptionState.UNAVAILABLE);
            assert (option.current.contains ("must contain an object"));
            string content;
            FileUtils.get_contents (path, out content);
            assert_cmpstr (content, CompareOperator.EQ, "[]");
            FileUtils.remove (path);
            DirUtils.remove (directory);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    int result = Test.run ();
    try {
        var cleanup = new Subprocess.newv ({ "rm", "-rf", "--", workspace }, SubprocessFlags.NONE);
        cleanup.wait_check ();
    } catch (Error error) {
        warning ("Could not remove test workspace: %s", error.message);
    }
    return result;
}
