using WinQ4;

private string test_home;

int main (string[] arguments) {
    Test.init (ref arguments);
    try {
        test_home = DirUtils.make_tmp ("winq4-upstream-home-XXXXXX");
    } catch (Error error) {
        critical ("%s", error.message);
        return 1;
    }
    Environment.set_variable ("HOME", test_home, true);
    Environment.set_variable ("XDG_CONFIG_HOME", test_home + "/config", true);
    Environment.set_variable ("XDG_DATA_HOME", test_home + "/data", true);
    Environment.set_variable ("XDG_STATE_HOME", test_home + "/state", true);
    Environment.set_variable ("XDG_DATA_DIRS", test_home + "/system-high:" + test_home + "/system-low", true);
    Test.add_func ("/upstream/immutable-artifacts", () => {
        try {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/upstreams.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            var root = parser.get_root ().get_object ();
            var artifacts = root.get_object_member ("artifacts");
            assert_cmpuint (artifacts.get_size (), CompareOperator.GT, 0);
            foreach (var name in artifacts.get_members ()) {
                var artifact = artifacts.get_object_member (name);
                assert (artifact.get_string_member ("url").has_prefix ("https://"));
                if (artifact.get_string_member ("format") == "files") {
                    var files = artifact.get_object_member ("files");
                    assert_cmpuint (files.get_size (), CompareOperator.GT, 0);
                    foreach (var path in files.get_members ())
                        assert_cmpuint (files.get_string_member (path).length, CompareOperator.EQ, 64);
                } else {
                    assert_cmpuint (artifact.get_string_member ("sha256").length, CompareOperator.EQ, 64);
                }
                assert (artifact.get_string_member ("version") != "");
                assert (!artifact.get_string_member ("url").contains ("/latest/"));
            }
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/upstream/rejects-download-before-install", () => {
        string? workspace = null;
        var original_path = Environment.get_variable ("PATH");
        try {
            workspace = DirUtils.make_tmp ("winq4-upstream-test-XXXXXX");
            var fake_download = Path.build_filename (workspace, "curl");
            FileUtils.set_contents (fake_download,
                "#!/bin/sh\nwhile [ \"$#\" -gt 0 ]; do\n" +
                "  if [ \"$1\" = --output ]; then printf 'corrupted artifact' > \"$2\"; exit 0; fi\n" +
                "  shift\ndone\nexit 1\n");
            File.new_for_path (fake_download).set_attribute_uint32 (FileAttribute.UNIX_MODE, 0755, FileQueryInfoFlags.NONE);
            Environment.set_variable ("PATH", workspace + ":" + original_path, true);
            var specification = new Json.Object ();
            specification.set_string_member ("kind", "upstream");
            specification.set_string_member ("upstream", "modernz");
            var operation = new UpstreamOperation ("applications-modernz", specification);
            var loop = new MainLoop ();
            bool rejected = false;
            operation.apply.begin (null, (object, result) => {
                try {
                    operation.apply.end (result);
                    Test.fail ();
                } catch (IOError.INVALID_DATA error) {
                    rejected = error.message.contains ("SHA-256");
                } catch (Error error) {
                    Test.message (error.message);
                    Test.fail ();
                }
                loop.quit ();
            });
            loop.run ();
            assert (rejected);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        } finally {
            Environment.set_variable ("PATH", original_path, true);
            if (workspace != null) {
                try {
                    var cleanup = new Subprocess.newv ({ "rm", "-rf", "--", workspace }, SubprocessFlags.NONE);
                    cleanup.wait ();
                } catch (Error error) {
                    Test.message (error.message);
                    Test.fail ();
                }
            }
        }
    });

    int result = Test.run ();
    try {
        var cleanup = new Subprocess.newv ({ "rm", "-rf", "--", test_home }, SubprocessFlags.NONE);
        cleanup.wait_check ();
    } catch (Error error) {
        warning ("Could not remove upstream test workspace: %s", error.message);
    }
    return result;
}
