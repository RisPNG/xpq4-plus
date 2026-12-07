using WinQ4;

private Option preference (string id, string key, string value, string dependencies = "[]", bool requires_admin = false) throws Error {
    var parser = new Json.Parser ();
    parser.load_from_data ("""
        {"id":"%s","title":"%s","description":"Test preference","category":"desktop",
         "scope":"Your account","risk":"Memory backend","desired":"Test value","details":"Test fixture",
         "requires_admin":%s,"dependencies":%s,
         "operation":{"kind":"settings","settings":[{"schema":"com.rispeng.WinQ4","key":"%s","value":"%s"}]}}
    """.printf (id, id, requires_admin ? "true" : "false", dependencies, key, value));
    return new Option (parser.get_root ().get_object ());
}

private void detect (Option option) throws Error {
    var loop = new MainLoop ();
    Error? failure = null;
    option.detect.begin (null, (object, result) => {
        try { option.detect.end (result); } catch (Error error) { failure = error; }
        loop.quit ();
    });
    loop.run ();
    if (failure != null) throw failure;
}

private Catalogue fixture () throws Error {
    var settings = new Settings ("com.rispeng.WinQ4");
    settings.reset ("window-width");
    settings.reset ("window-height");
    settings.reset ("window-maximised");
    var catalogue = new Catalogue ();
    catalogue.options.remove_all ();
    return catalogue;
}

private const string FAKE_PKEXEC = """#!/bin/sh
set -eu
test "${1##*/}" = winq4-helper
test "$2" = --apply
test "$3" = --session
shift 3
printf 'approved %s\n' "$*" >> "$WINQ4_TEST_AUTH_LOG"
if [ -f "$WINQ4_TEST_AUTH_LOG.cancel" ]; then
    exit 126
fi
printf '%s\n' '{"ok":true}'
state=different
while IFS= read -r request; do
    printf '%s\n' "$request" >> "$WINQ4_TEST_AUTH_LOG"
    case "$request" in
        'inspect system-passwordless-admin')
            printf '{"ok":true,"result":{"state":"%s"}}\n' "$state"
            ;;
        'apply apps-copyq')
            printf 'Installing CopyQ\n' >&2
            printf '%s\n' '{"ok":true}'
            ;;
        'apply system-passwordless-admin')
            state=matching
            printf '%s\n' '{"ok":true}'
            ;;
        *)
            printf '%s\n' '{"ok":false,"error":"Unexpected test request"}'
            exit 1
            ;;
    esac
done
printf 'closed\n' >> "$WINQ4_TEST_AUTH_LOG"
""";

private class AuthorizationFixture : Object {
    private string directory;
    private string executable;
    private string? original_path;
    private string? original_log;
    public string log_path { get; private set; }

    public AuthorizationFixture () throws Error {
        original_path = Environment.get_variable ("PATH");
        original_log = Environment.get_variable ("WINQ4_TEST_AUTH_LOG");
        directory = DirUtils.make_tmp ("winq4-auth-test-XXXXXX");
        executable = Path.build_filename (directory, "pkexec");
        log_path = Path.build_filename (directory, "authorization.log");
        FileUtils.set_contents (executable, FAKE_PKEXEC);
        assert (Posix.chmod (executable, 0755) == 0);
        Environment.set_variable ("PATH", directory + ":" + original_path, true);
        Environment.set_variable ("WINQ4_TEST_AUTH_LOG", log_path, true);
    }

    ~AuthorizationFixture () {
        if (original_path == null)
            Environment.unset_variable ("PATH");
        else
            Environment.set_variable ("PATH", original_path, true);
        if (original_log == null)
            Environment.unset_variable ("WINQ4_TEST_AUTH_LOG");
        else
            Environment.set_variable ("WINQ4_TEST_AUTH_LOG", original_log, true);
        FileUtils.unlink (executable);
        FileUtils.unlink (log_path);
        FileUtils.unlink (log_path + ".cancel");
        DirUtils.remove (directory);
    }
}

private async void reuse_authorization () throws Error {
    var fixture = new AuthorizationFixture ();
    var administrator = new AdministratorSession ({ "apps-copyq", "system-passwordless-admin" });
    bool reported_progress = false;
    administrator.output.connect ((line) => {
        if (line == "Installing CopyQ")
            reported_progress = true;
    });
    assert (!FileUtils.test (fixture.log_path, FileTest.EXISTS));
    try {
        yield administrator.request ("apply", "apps-copyq");
        var report = new Json.Parser ();
        report.load_from_data (yield administrator.request ("inspect", "system-passwordless-admin"));
        assert_cmpstr (report.get_root ().get_object ().get_string_member ("state"), CompareOperator.EQ, "different");
        yield administrator.request ("apply", "system-passwordless-admin");
        report.load_from_data (yield administrator.request ("inspect", "system-passwordless-admin"));
        assert_cmpstr (report.get_root ().get_object ().get_string_member ("state"), CompareOperator.EQ, "matching");
    } finally {
        yield administrator.close ();
    }
    assert (reported_progress);
    string log;
    FileUtils.get_contents (fixture.log_path, out log);
    assert_cmpstr (log, CompareOperator.EQ,
        "approved apps-copyq system-passwordless-admin\napply apps-copyq\ninspect system-passwordless-admin\n" +
        "apply system-passwordless-admin\ninspect system-passwordless-admin\nclosed\n");
}

private async void cancel_authorization () throws Error {
    var fixture = new AuthorizationFixture ();
    FileUtils.set_contents (fixture.log_path + ".cancel", "");
    var administrator = new AdministratorSession ({ "apps-copyq", "system-passwordless-admin" });
    try {
        yield administrator.request ("apply", "apps-copyq");
        Test.fail ();
    } catch (IOError.CANCELLED error) {
        try {
            yield administrator.request ("apply", "system-passwordless-admin");
            Test.fail ();
        } catch (IOError.CLOSED closed) {}
    } finally {
        yield administrator.close ();
    }
    string log;
    FileUtils.get_contents (fixture.log_path, out log);
    assert_cmpstr (log, CompareOperator.EQ, "approved apps-copyq system-passwordless-admin\n");
}

private async void account_setup_without_authorization (bool stop_after_account) throws Error {
    var authorization = new AuthorizationFixture ();
    var catalogue = fixture ();
    var first = preference ("first", "window-width", "1111");
    var last = preference ("last", "window-height", "999", "[]", stop_after_account);
    foreach (var option in new Option[] { first, last }) {
        catalogue.options.append (option);
        yield option.detect ();
        option.selected = true;
    }
    var plan = new ChangePlan (catalogue);
    assert (plan.requires_admin == stop_after_account);
    var session = new SetupSession ();
    if (stop_after_account)
        session.completed.connect (() => { session.stop_requested = true; });
    yield session.execute (plan);
    assert (first.state == OptionState.MATCHING && !first.selected);
    if (stop_after_account)
        assert (last.state == OptionState.DIFFERENT && last.selected);
    else
        assert (last.state == OptionState.MATCHING && !last.selected);
    assert (!FileUtils.test (authorization.log_path, FileTest.EXISTS));
}

int main (string[] arguments) {
    Test.init (ref arguments);
    Test.add_func ("/plan/orders-shared-dependencies-once", () => {
        try {
            var catalogue = fixture ();
            var parent = preference ("parent", "window-height", "999", "[\"base\"]");
            var sibling = preference ("sibling", "window-maximised", "true", "[\"base\"]");
            var prerequisite = preference ("base", "window-width", "1111");
            foreach (var option in new Option[] { parent, sibling, prerequisite }) {
                catalogue.options.append (option);
                detect (option);
            }
            parent.selected = sibling.selected = true;
            var plan = new ChangePlan (catalogue);
            assert_cmpuint (plan.options.get_n_items (), CompareOperator.EQ, 3);
            assert (((Option) plan.options.get_item (0)).id == "base");
            assert (((Option) plan.options.get_item (1)).id == "parent");
            assert (((Option) plan.options.get_item (2)).id == "sibling");
            assert (!prerequisite.selected);
        } catch (Error error) { Test.message (error.message); Test.fail (); }
    });
    Test.add_func ("/plan/omits-matching-dependencies", () => {
        try {
            var catalogue = fixture ();
            var width = new Settings ("com.rispeng.WinQ4").get_int ("window-width").to_string ();
            var parent = preference ("parent", "window-height", "999", "[\"base\"]");
            var prerequisite = preference ("base", "window-width", width);
            foreach (var option in new Option[] { parent, prerequisite }) {
                catalogue.options.append (option);
                detect (option);
            }
            parent.selected = true;
            var plan = new ChangePlan (catalogue);
            assert_cmpuint (plan.options.get_n_items (), CompareOperator.EQ, 1);
            assert (((Option) plan.options.get_item (0)).id == "parent");
        } catch (Error error) { Test.message (error.message); Test.fail (); }
    });
    Test.add_func ("/plan/rejects-cycle", () => {
        try {
            var catalogue = fixture ();
            var first = preference ("first", "window-width", "1111", "[\"second\"]");
            catalogue.options.append (first);
            catalogue.options.append (preference ("second", "window-height", "999", "[\"first\"]"));
            first.selected = true;
            new ChangePlan (catalogue);
            Test.fail ();
        } catch (SetupError.INVALID_PLAN error) { assert (error.message.contains ("cycle")); }
        catch (Error error) { Test.message (error.message); Test.fail (); }
    });
    Test.add_func ("/plan/rejects-missing-dependency", () => {
        try {
            var catalogue = fixture ();
            var option = preference ("first", "window-width", "1111", "[\"missing\"]");
            catalogue.options.append (option);
            option.selected = true;
            new ChangePlan (catalogue);
            Test.fail ();
        } catch (SetupError.INVALID_PLAN error) { assert (error.message.contains ("missing")); }
        catch (Error error) { Test.message (error.message); Test.fail (); }
    });
    Test.add_func ("/plan/rejects-unavailable-and-empty", () => {
        try {
            var catalogue = fixture ();
            bool rejected = false;
            try { new ChangePlan (catalogue); }
            catch (SetupError.INVALID_PLAN error) { rejected = true; }
            assert (rejected);
            var option = preference ("first", "window-width", "1111");
            catalogue.options.append (option);
            option.selected = true;
            new ChangePlan (catalogue);
            Test.fail ();
        } catch (SetupError.INVALID_PLAN error) { assert (error.message.contains ("unavailable")); }
        catch (Error error) { Test.message (error.message); Test.fail (); }
    });
    Test.add_func ("/session/reuses-one-authorization-until-closed", () => {
        var loop = new MainLoop ();
        reuse_authorization.begin ((object, result) => {
            try { reuse_authorization.end (result); }
            catch (Error error) { Test.message (error.message); Test.fail (); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/session/canceled-authorization-does-not-start-another-helper", () => {
        var loop = new MainLoop ();
        cancel_authorization.begin ((object, result) => {
            try { cancel_authorization.end (result); }
            catch (Error error) { Test.message (error.message); Test.fail (); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/session/account-only-setup-does-not-authorize", () => {
        var loop = new MainLoop ();
        account_setup_without_authorization.begin (false, (object, result) => {
            try { account_setup_without_authorization.end (result); }
            catch (Error error) { Test.message (error.message); Test.fail (); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/session/stopping-before-administrator-work-does-not-authorize", () => {
        var loop = new MainLoop ();
        account_setup_without_authorization.begin (true, (object, result) => {
            try { account_setup_without_authorization.end (result); }
            catch (Error error) { Test.message (error.message); Test.fail (); }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/session/failure-preserves-remaining-and-rejects-concurrency", () => {
        string? workspace = null;
        var original_path = Environment.get_variable ("PATH");
        try {
            workspace = DirUtils.make_tmp ("winq4-session-test-XXXXXX");
            var curl = Path.build_filename (workspace, "curl");
            FileUtils.set_contents (curl, "#!/bin/sh\nwhile [ \"$#\" -gt 0 ]; do\nif [ \"$1\" = --output ]; then printf corrupted > \"$2\"; exit 0; fi\nshift\ndone\nexit 1\n");
            Posix.chmod (curl, 0755);
            Environment.set_variable ("PATH", workspace + ":" + original_path, true);
            var catalogue = fixture ();
            var first = preference ("first", "window-width", "1111");
            var parser = new Json.Parser ();
            parser.load_from_data ("""
                {"id":"failing","title":"Fetch","description":"Test download","category":"development",
                 "scope":"Your account","risk":"Test corrupt bytes","desired":"Verified fetch","details":"Test fixture",
                 "requires_admin":false,"dependencies":[],"operation":{"kind":"upstream","upstream":"fetch"}}
            """);
            var failing = new Option (parser.get_root ().get_object ());
            var last = preference ("last", "window-height", "999");
            foreach (var option in new Option[] { first, failing, last }) {
                catalogue.options.append (option);
                detect (option);
                option.selected = true;
            }
            var plan = new ChangePlan (catalogue);
            var session = new SetupSession ();
            var loop = new MainLoop ();
            uint successes = 0;
            uint failures = 0;
            bool rejected_parallel = false;
            bool parallel_done = false;
            bool primary_done = false;
            session.completed.connect ((option, success) => {
                if (success) successes++; else failures++;
            });
            session.execute.begin (plan, (object, result) => {
                try { session.execute.end (result); Test.fail (); }
                catch (IOError.INVALID_DATA error) { assert (error.message.contains ("SHA-256")); }
                catch (Error error) { Test.message (error.message); Test.fail (); }
                primary_done = true;
                if (parallel_done) loop.quit ();
            });
            session.execute.begin (plan, (object, result) => {
                try { session.execute.end (result); Test.fail (); }
                catch (SetupError.BUSY error) { rejected_parallel = true; }
                catch (Error error) { Test.message (error.message); Test.fail (); }
                parallel_done = true;
                if (primary_done) loop.quit ();
            });
            loop.run ();
            assert (rejected_parallel && !session.running);
            assert_cmpuint (successes, CompareOperator.EQ, 1);
            assert_cmpuint (failures, CompareOperator.EQ, 1);
            assert (first.state == OptionState.MATCHING && !first.selected);
            assert (failing.selected && last.selected);
            assert (last.state == OptionState.DIFFERENT);
            var retry = new ChangePlan (catalogue);
            assert_cmpuint (retry.options.get_n_items (), CompareOperator.EQ, 2);
        } catch (Error error) { Test.message (error.message); Test.fail (); }
        finally {
            Environment.set_variable ("PATH", original_path, true);
            if (workspace != null) {
                try { new Subprocess.newv ({ "rm", "-rf", "--", workspace }, SubprocessFlags.NONE).wait_check (); }
                catch (Error error) { Test.message (error.message); Test.fail (); }
            }
        }
    });
    return Test.run ();
}
