void rejects_untrusted_identifiers () {
    foreach (var id in new string[] {"../../etc/sudoers", "apps-copyq;touch /tmp/winq4-test", "--shell", "not-an-option"}) {
        bool rejected = false;
        try {
            new WinQ4.PrivilegedChange (id);
        } catch (Error error) {
            rejected = true;
        }
        assert (rejected);
    }
}

void rejects_user_operations () {
    bool rejected = false;
    try {
        var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
        var parser = new Json.Parser ();
        parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
        foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
            var definition = node.get_object ();
            if (definition.get_object_member ("operation").get_string_member ("kind") == "settings") {
                try {
                    new WinQ4.PrivilegedChange (definition.get_string_member ("id"));
                } catch (IOError.PERMISSION_DENIED error) {
                    rejected = true;
                }
                break;
            }
        }
    } catch (Error error) {
        critical ("%s", error.message);
    }
    assert (rejected);
}

void describes_fixed_package_install () {
    try {
        var change = new WinQ4.PrivilegedChange ("apps-copyq");
        var plan = change.plan ();
        assert (plan.get_boolean_member ("requires_admin"));
        assert (plan.get_array_member ("requested_packages").get_string_element (0) == "copyq");
        var packages = plan.get_array_member ("packages");
        var omissions = plan.get_array_member ("omitted_packages");
        assert (packages.get_length () + omissions.get_length () == plan.get_array_member ("requested_packages").get_length ());
        var assessment = change.inspect ();
        assert (plan.get_string_member ("state") == assessment.get_string_member ("state"));
        assert (plan.get_string_member ("details") == assessment.get_string_member ("details"));
        assert (plan.get_array_member ("files").get_length () == 0);
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void rejects_unapproved_upstream_operations () {
    try {
        var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
        var parser = new Json.Parser ();
        parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
        foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
            var definition = node.get_object ();
            var id = definition.get_string_member ("id");
            if (definition.get_object_member ("operation").get_string_member ("kind") != "upstream" ||
                id == "development-homebrew")
                continue;
            bool rejected = false;
            try {
                new WinQ4.PrivilegedChange (id);
            } catch (IOError.PERMISSION_DENIED error) {
                rejected = true;
            }
            assert (rejected);
        }
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void describes_recovery_without_mutation () {
    try {
        var plan = new WinQ4.PrivilegedChange ("recovery-timeshift").plan ();
        assert (plan.get_array_member ("packages").get_string_element (0) == "timeshift");
        assert (plan.get_array_member ("files").get_string_element (0) == "/etc/timeshift/timeshift.json");
        string[] timeshift_files = {};
        foreach (var node in plan.get_array_member ("files").get_elements ())
            timeshift_files += node.get_string ();
        assert ("/usr/local/libexec/winq4-recovery/apt-pre-snapshot" in timeshift_files);
        assert ("/usr/local/libexec/winq4-recovery/recovery-start" in timeshift_files);
        var preview = new WinQ4.PrivilegedChange ("recovery-grub-snapshots").plan ();
        assert (preview.get_array_member ("packages").get_string_element (0) == "overlayroot");
        string[] preview_files = {};
        foreach (var node in preview.get_array_member ("files").get_elements ())
            preview_files += node.get_string ();
        assert ("/usr/local/libexec/winq4-recovery/grub-btrfsd" in preview_files);
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void private_assessments_require_authorisation () {
    if (Posix.geteuid () == 0)
        return;
    foreach (var id in new string[] {"system-passwordless-admin", "system-root-mc-skin"}) {
        bool rejected = false;
        try {
            new WinQ4.PrivilegedChange (id).inspect ();
        } catch (IOError.PERMISSION_DENIED error) {
            rejected = true;
        } catch (Error error) {
            critical ("%s", error.message);
        }
        assert (rejected);
    }
}

void package_queries_preserve_stdout_and_drain_stderr () {
    try {
        var output = WinQ4.PrivilegedChange.execute ({"/usr/bin/python3", "-c",
            "import os; os.write(1, b'font-candidate\\n' * 6000); os.write(2, b'diagnostic' * 20000 + b'\\n'); os.write(1, b'fonts-last\\tinstalled\\n')"}, false, true);
        assert (output.length > 65536);
        assert (output.has_suffix ("fonts-last\tinstalled\n"));
        output = WinQ4.PrivilegedChange.execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${binary:Package}\t${db:Status-Status}\n",
            "dpkg", "winq4-regression-package-does-not-exist"}, false, false);
        assert (output == "dpkg\tinstalled\n");
        assert (!output.contains ("no packages found"));
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void failed_commands_keep_bounded_diagnostics () {
    bool rejected = false;
    try {
        WinQ4.PrivilegedChange.execute ({"/usr/bin/python3", "-c",
            "import os; os.write(1, b'o' * 200000 + b'\\n'); os.write(2, b'e' * 200000 + b'\\n'); raise SystemExit(1)"}, false, true);
    } catch (IOError.FAILED error) {
        rejected = true;
        assert (error.message.length < 131200);
        assert (error.message.contains ("ooo"));
        assert (error.message.contains ("eee"));
    } catch (Error error) {
        critical ("%s", error.message);
    }
    assert (rejected);
}

void running_services_require_persistent_enablement_and_activity () {
    try {
        foreach (var properties in new string[] {
            "LoadState=loaded\nUnitFileState=enabled\nActiveState=inactive\n",
            "LoadState=loaded\nUnitFileState=enabled\nActiveState=failed\n",
            "LoadState=loaded\nUnitFileState=disabled\nActiveState=active\n",
            "LoadState=masked\nUnitFileState=masked\nActiveState=inactive\n",
            "LoadState=not-found\nUnitFileState=\nActiveState=inactive\n"
        }) {
            assert (!WinQ4.PrivilegedChange.services_ready ({"cron.service"}, {"cron.service"}, (arguments, report, require_success) => {
                assert (arguments[0] == "/usr/bin/systemctl");
                assert (arguments[3] == "cron.service");
                assert (!report && !require_success);
                return properties;
            }));
        }
        assert (WinQ4.PrivilegedChange.services_ready ({"winq4-grub-btrfsd.service"}, {"winq4-grub-btrfsd.service"}, (arguments, report, require_success) => {
            return "LoadState=loaded\nUnitFileState=enabled\nActiveState=active\n";
        }));
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void boot_oneshot_requires_enablement_without_running_immediately () {
    try {
        assert (WinQ4.PrivilegedChange.services_ready ({"winq4-recovery-start.service"}, {}, (arguments, report, require_success) => {
            return "LoadState=loaded\nUnitFileState=enabled\nActiveState=inactive\n";
        }));
        assert (!WinQ4.PrivilegedChange.services_ready ({"winq4-recovery-start.service"}, {}, (arguments, report, require_success) => {
            return "LoadState=loaded\nUnitFileState=disabled\nActiveState=inactive\n";
        }));
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void time_sync_preserves_the_active_provider_while_the_clock_waits () {
    try {
        foreach (var chrony_mode in new string[] {"enabled", "disabled"}) {
            var status = WinQ4.PrivilegedChange.time_synchronization_status ((arguments, report, require_success) => {
                if (arguments[0] == "/usr/bin/timedatectl")
                    return "CanNTP=yes\nNTP=yes\nNTPSynchronized=no\n";
                if ("--property=Environment" in arguments)
                    return "SYSTEMD_TIMEDATED_NTP_SERVICES=systemd-timesyncd.service:chrony.service\n";
                assert (arguments[0] == "/usr/bin/systemctl");
                if ("chrony.service" in arguments)
                    return "Id=chrony.service\nLoadState=loaded\nActiveState=active\nUnitFileState=%s\n".printf (chrony_mode);
                return "Id=systemd-timesyncd.service\nLoadState=loaded\nActiveState=inactive\nUnitFileState=disabled\n";
            });
            assert (status.get_string_member ("provider") == "chrony.service");
            assert (status.get_string_member ("state") == (chrony_mode == "enabled" ? "matching" : "different"));
            assert (status.get_string_member ("details").contains ("not synchronized yet"));
            assert (!status.get_boolean_member ("install_provider"));
        }
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void time_sync_reports_competing_enabled_providers () {
    try {
        var status = WinQ4.PrivilegedChange.time_synchronization_status ((arguments, report, require_success) => {
            if (arguments[0] == "/usr/bin/timedatectl")
                return "CanNTP=yes\nNTP=yes\nNTPSynchronized=yes\n";
            if (arguments[0] == "/usr/bin/systemd-analyze")
                return "# /usr/lib/systemd/ntp-units.d/50-chrony.list\nchrony.service\n\n" +
                       "# /usr/lib/systemd/ntp-units.d/80-systemd-timesync.list\nsystemd-timesyncd.service\n";
            if ("--property=Environment" in arguments)
                return "";
            if ("chrony.service" in arguments)
                return "Id=chrony.service\nLoadState=loaded\nActiveState=active\nUnitFileState=enabled\n";
            assert ("systemd-timesyncd.service" in arguments);
            return "Id=systemd-timesyncd.service\nLoadState=loaded\nActiveState=inactive\nUnitFileState=enabled\n";
        });
        assert (status.get_string_member ("state") == "unavailable");
        assert (status.get_string_member ("details").contains ("chrony.service"));
        assert (status.get_string_member ("details").contains ("systemd-timesyncd.service"));
        assert (!status.get_boolean_member ("install_provider"));
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

void wifi_reconnect_targets_saved_network_profiles () {
    try {
        string shared_manual = "91c29710-386c-4a4c-8c56-c980a74c190a";
        string personal_manual = "a6b38908-3dd1-4d65-ad46-d0d928f0c810";
        string already_automatic = "04e9c746-e42c-4b01-aefe-9f593c4563dc";
        string hotspot = "65141f6a-a7e6-4764-a4ff-a65a92c4e6e6";
        string other_user = "a9955696-1f28-49c1-bd42-72eb0abc982d";
        string temporary = "54dca81a-c842-4541-821a-2adc81bf54aa";
        string ethernet = "e8b64fb1-4466-40a3-9338-758b8332bbde";
        uint saved;
        var targets = WinQ4.PrivilegedChange.saved_wifi_reconnect_targets (
            "alex", (arguments, report, require_success) => {
                if ("UUID,TYPE,AUTOCONNECT,FILENAME" in arguments) {
                    return "%s:802-11-wireless:no:/etc/NetworkManager/system-connections/Home:5GHz.nmconnection\n".printf (shared_manual) +
                           "%s:802-11-wireless:no:/etc/NetworkManager/system-connections/Personal.nmconnection\n".printf (personal_manual) +
                           "%s:802-11-wireless:yes:/etc/NetworkManager/system-connections/Office.nmconnection\n".printf (already_automatic) +
                           "%s:802-11-wireless:no:/etc/NetworkManager/system-connections/Hotspot.nmconnection\n".printf (hotspot) +
                           "%s:802-11-wireless:no:/etc/NetworkManager/system-connections/Other.nmconnection\n".printf (other_user) +
                           "%s:802-11-wireless:no:/run/NetworkManager/system-connections/Temporary.nmconnection\n".printf (temporary) +
                           "%s:802-3-ethernet:no:/etc/NetworkManager/system-connections/Ethernet.nmconnection\n".printf (ethernet);
                }
                var uuid = arguments[arguments.length - 1];
                if (uuid == shared_manual)
                    return "\n\n";
                if (uuid == personal_manual)
                    return "user:sam,user:alex:\ninfrastructure\n";
                if (uuid == already_automatic)
                    return "\ninfrastructure\n";
                if (uuid == hotspot)
                    return "\nap\n";
                if (uuid == other_user)
                    return "user:sam:\ninfrastructure\n";
                throw new IOError.INVALID_ARGUMENT ("An ineligible profile was queried.");
            }, out saved);
        assert_cmpuint (saved, CompareOperator.EQ, 3);
        assert_cmpint (targets.length, CompareOperator.EQ, 2);
        assert (shared_manual in targets && personal_manual in targets);
    } catch (Error error) {
        critical ("%s", error.message);
    }
}

int main (string[] arguments) {
    Test.init (ref arguments);
    Test.add_func ("/helper/rejects-untrusted-identifiers", rejects_untrusted_identifiers);
    Test.add_func ("/helper/rejects-user-operations", rejects_user_operations);
    Test.add_func ("/helper/describes-fixed-package-install", describes_fixed_package_install);
    Test.add_func ("/helper/rejects-unapproved-upstream-operations", rejects_unapproved_upstream_operations);
    Test.add_func ("/helper/describes-recovery-without-mutation", describes_recovery_without_mutation);
    Test.add_func ("/helper/private-assessments-require-authorisation", private_assessments_require_authorisation);
    Test.add_func ("/helper/package-queries-preserve-stdout-and-drain-stderr", package_queries_preserve_stdout_and_drain_stderr);
    Test.add_func ("/helper/failed-commands-keep-bounded-diagnostics", failed_commands_keep_bounded_diagnostics);
    Test.add_func ("/helper/running-services-require-enablement-and-activity", running_services_require_persistent_enablement_and_activity);
    Test.add_func ("/helper/boot-oneshot-requires-enablement-without-running", boot_oneshot_requires_enablement_without_running_immediately);
    Test.add_func ("/helper/time-sync-preserves-active-provider", time_sync_preserves_the_active_provider_while_the_clock_waits);
    Test.add_func ("/helper/time-sync-reports-competing-providers", time_sync_reports_competing_enabled_providers);
    Test.add_func ("/helper/wifi-reconnect-targets-saved-network-profiles", wifi_reconnect_targets_saved_network_profiles);
    return Test.run ();
}
