using WinQ4;

private Json.Object packages_specification (string[] names, bool available_only = false, bool removable = false) {
    var specification = new Json.Object ();
    var packages = new Json.Array ();
    foreach (var name in names)
        packages.add_string_element (name);
    specification.set_array_member ("packages", packages);
    specification.set_boolean_member ("available_only", available_only);
    specification.set_boolean_member ("removable", removable);
    return specification;
}

int main (string[] arguments) {
    Test.init (ref arguments);
    Test.add_func ("/packages/installed-multiarch-without-candidate", () => {
        try {
            uint queries = 0;
            var selection = new DebianPackages (packages_specification ({ "fonts-installed" }), (command, report, require_success) => {
                queries++;
                assert_cmpstr (command[0], CompareOperator.EQ, "/usr/bin/dpkg-query");
                return "fonts-installed:amd64\tinstalled\n";
            });
            assert_cmpuint (queries, CompareOperator.EQ, 1);
            assert_cmpstr (selection.state, CompareOperator.EQ, "matching");
            assert_cmpuint (selection.supported.length, CompareOperator.EQ, 1);
            assert_cmpuint (selection.missing.length, CompareOperator.EQ, 0);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/removal-uses-only-installed-listed-packages-with-native-checks", () => {
        try {
            string[] preview = {};
            var specification = packages_specification ({ "fixture-app", "fixture-plugin", "fixture-docs" }, false, true);
            var selection = new DebianPackages (specification, (command, report, require_success) => {
                switch (command[0]) {
                    case "/usr/bin/dpkg-query":
                        return "fixture-app:amd64\tinstalled\tinstall\tok\nfixture-plugin\tinstalled\tinstall\tok\n" +
                            "fixture-docs\tconfig-files\tdeinstall\tok\nother-app\tinstalled\tinstall\tok\n";
                    case "/usr/bin/dpkg":
                        assert (!report && require_success);
                        preview = command;
                        return "";
                    default:
                        assert_cmpstr (command[2], CompareOperator.EQ, "/usr/bin/apt-cache");
                        return "fixture-docs:\n  Installed: (none)\n  Candidate: 1.0\n";
                }
            });
            assert_cmpstr (selection.removal_state, CompareOperator.EQ, "available");
            assert_cmpstr (string.joinv (" ", preview), CompareOperator.EQ,
                "/usr/bin/dpkg --no-act --log=/dev/null --remove -- fixture-app:amd64 fixture-plugin");
            assert_cmpstr (string.joinv (" ", selection.remove_command), CompareOperator.EQ,
                "/usr/bin/dpkg --remove -- fixture-app:amd64 fixture-plugin");
            assert (selection.removal_details.contains ("fixture-app, fixture-plugin, fixture-docs"));
            assert (selection.removal_details.contains ("configuration") && !selection.removal_details.contains ("other-app"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/dependent-packages-block-removal", () => {
        try {
            var selection = new DebianPackages (packages_specification ({ "fixture-app" }, false, true),
                (command, report, require_success) => {
                    if (command[0] == "/usr/bin/dpkg-query")
                        return "fixture-app\tinstalled\tinstall\tok\n";
                    assert_cmpstr (command[0], CompareOperator.EQ, "/usr/bin/dpkg");
                    assert ("--no-act" in command);
                    throw new IOError.FAILED ("Other packages depend on fixture-app");
                });
            assert_cmpstr (selection.removal_state, CompareOperator.EQ, "blocked");
            assert_cmpuint (selection.remove_command.length, CompareOperator.EQ, 0);
            assert (selection.removal_details.contains ("Other packages depend"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/held-or-absent-package-does-not-offer-removal", () => {
        try {
            var specification = packages_specification ({ "fixture-app" }, false, true);
            foreach (var held in new bool[] { true, false }) {
                var selection = new DebianPackages (specification, (command, report, require_success) => {
                    assert (!("--remove" in command));
                    if (command[0] == "/usr/bin/dpkg-query")
                        return held ? "fixture-app\tinstalled\thold\tok\n" : "fixture-app\tconfig-files\tdeinstall\tok\n";
                    return "fixture-app:\n  Installed: (none)\n  Candidate: 1.0\n";
                });
                assert_cmpstr (selection.removal_state, CompareOperator.EQ, held ? "blocked" : "absent");
                assert_cmpuint (selection.remove_command.length, CompareOperator.EQ, 0);
            }
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/available-font-subset-lists-omissions", () => {
        try {
            var selection = new DebianPackages (packages_specification ({ "fonts-installed", "fonts-ready", "fonts-unavailable" }, true), (command, report, require_success) => {
                return command[0] == "/usr/bin/dpkg-query" ? "fonts-installed\tinstalled\n" :
                    "fonts-ready:\n  Installed: (none)\n  Candidate: 1.2\nfonts-unavailable:\n  Installed: (none)\n  Candidate: (none)\n";
            });
            assert_cmpstr (selection.state, CompareOperator.EQ, "partial");
            assert_cmpuint (selection.requested.length, CompareOperator.EQ, 3);
            assert_cmpuint (selection.supported.length, CompareOperator.EQ, 2);
            assert_cmpuint (selection.omitted.length, CompareOperator.EQ, 1);
            assert_cmpstr (selection.missing[0], CompareOperator.EQ, "fonts-ready");
            assert (selection.current.contains ("1 unavailable"));
            assert (selection.details.contains ("fonts-unavailable"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/required-missing-candidate-is-unavailable", () => {
        try {
            var selection = new DebianPackages (packages_specification ({ "native-present", "native-required" }), (command, report, require_success) => {
                return command[0] == "/usr/bin/dpkg-query" ? "native-present\tinstalled\n" : "";
            });
            assert_cmpstr (selection.state, CompareOperator.EQ, "unavailable");
            assert_cmpstr (selection.omitted[0], CompareOperator.EQ, "native-required");
            assert (selection.details.contains ("native-required"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/no-supported-fonts-is-unavailable", () => {
        try {
            var selection = new DebianPackages (packages_specification ({ "fonts-unavailable" }, true), (command, report, require_success) => {
                return "";
            });
            assert_cmpstr (selection.state, CompareOperator.EQ, "unavailable");
            assert_cmpuint (selection.supported.length, CompareOperator.EQ, 0);
            assert_cmpuint (selection.omitted.length, CompareOperator.EQ, 1);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/candidate-queries-are-batched", () => {
        try {
            string[] names = {};
            for (uint index = 0; index < 65; index++)
                names += "fonts-example-%u".printf (index);
            uint candidate_queries = 0;
            var selection = new DebianPackages (packages_specification (names, true), (command, report, require_success) => {
                if (command[0] == "/usr/bin/dpkg-query")
                    return "";
                assert_cmpstr (command[0], CompareOperator.EQ, "/usr/bin/env");
                assert_cmpstr (command[1], CompareOperator.EQ, "LC_ALL=C");
                assert_cmpstr (command[2], CompareOperator.EQ, "/usr/bin/apt-cache");
                assert_cmpstr (command[3], CompareOperator.EQ, "policy");
                assert_cmpuint (command.length, CompareOperator.LE, 36);
                candidate_queries++;
                var response = new StringBuilder ();
                for (int index = 4; index < command.length; index++)
                    response.append (command[index] + ":amd64:\n  Installed: (none)\n  Candidate: 1.0\n");
                return response.str;
            });
            assert_cmpuint (candidate_queries, CompareOperator.EQ, 3);
            assert_cmpstr (selection.state, CompareOperator.EQ, "different");
            assert_cmpuint (selection.supported.length, CompareOperator.EQ, 65);
            assert_cmpuint (selection.missing.length, CompareOperator.EQ, 65);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/config-files-state-needs-installation", () => {
        try {
            var selection = new DebianPackages (packages_specification ({ "native-required" }), (command, report, require_success) => {
                return command[0] == "/usr/bin/dpkg-query" ? "native-required\tconfig-files\n" :
                    "native-required:\n  Installed: (none)\n  Candidate: 1.0\n";
            });
            assert_cmpstr (selection.state, CompareOperator.EQ, "different");
            assert_cmpuint (selection.installed_count, CompareOperator.EQ, 0);
            assert_cmpstr (selection.missing[0], CompareOperator.EQ, "native-required");
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/invalid-name-never-runs-package-tools", () => {
        bool queried = false;
        try {
            new DebianPackages (packages_specification ({ "--arbitrary-option" }), (command, report, require_success) => {
                queried = true;
                return "";
            });
            Test.fail ();
        } catch (IOError.INVALID_DATA error) {
            assert (!queried);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/font-prefix-uses-the-same-apt-selection-for-planning-and-installation", () => {
        try {
            var specification = new Json.Object ();
            specification.set_string_member ("package_prefix", "fonts-");
            specification.set_boolean_member ("no_recommends", true);
            specification.set_boolean_member ("no_suggests", true);
            string[] simulated = {};
            var selection = new DebianPackages (specification, (command, report, require_success) => {
                assert (!report && require_success);
                foreach (var argument in command)
                    simulated += argument;
                return "fonts-installed set to manually installed.\nInst fonts-example (1.0)\nConf fonts-example (1.0)\n";
            });
            assert_cmpstr (selection.state, CompareOperator.EQ, "different");
            assert ("fonts-example" in selection.missing);
            assert (selection.details.contains ("fonts-installed"));
            assert_cmpuint (selection.missing.length, CompareOperator.EQ, 1);
            assert_cmpstr (simulated[0], CompareOperator.EQ, "/usr/bin/apt-get");
            assert ("--simulate" in simulated);
            assert (!("--simulate" in selection.install_command));
            assert ("--no-remove" in selection.install_command);
            assert ("--no-install-recommends" in selection.install_command);
            assert ("--no-install-suggests" in selection.install_command);
            assert_cmpstr (selection.install_command[selection.install_command.length - 1], CompareOperator.EQ, "fonts-*");
            foreach (var argument in selection.install_command)
                assert (argument in simulated);
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });

    Test.add_func ("/packages/font-prefix-refuses-a-plan-with-removals", () => {
        try {
            var specification = new Json.Object ();
            specification.set_string_member ("package_prefix", "fonts-");
            new DebianPackages (specification, (command, report, require_success) => {
                return "Inst fonts-example (1.0)\nRemv existing-package [2.0]\n";
            });
            Test.fail ();
        } catch (IOError.NOT_SUPPORTED error) {
            assert (error.message.contains ("existing-package"));
        } catch (Error error) {
            Test.message (error.message);
            Test.fail ();
        }
    });
    return Test.run ();
}
