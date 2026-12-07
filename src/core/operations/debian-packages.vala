namespace WinQ4 {
    public delegate string DebianPackageQuery (string[] arguments, bool report, bool require_success) throws Error;

    public class DebianPackages : Object {
        public string[] requested { get; private set; }
        public string[] supported { get; private set; }
        public string[] omitted { get; private set; }
        public string[] missing { get; private set; }
        public string[] install_command { get; private set; }
        public string[] remove_command { get; private set; }
        public string removal_state { get; private set; default = "blocked"; }
        public string removal_details { get; private set; default = ""; }
        public uint installed_count { get; private set; }
        public string state { get; private set; }
        public string current { get; private set; }
        public string details { get; private set; }

        public DebianPackages (Json.Object specification, DebianPackageQuery query) throws Error {
            remove_command = {};
            string[] apt_install = { "/usr/bin/apt-get", "--yes", "--no-remove", "-o", "Dpkg::Options::=--force-confold" };
            if (specification.has_member ("no_recommends") && specification.get_boolean_member ("no_recommends"))
                apt_install += "--no-install-recommends";
            if (specification.has_member ("no_suggests") && specification.get_boolean_member ("no_suggests"))
                apt_install += "--no-install-suggests";
            apt_install += "install";
            if (specification.has_member ("package_prefix")) {
                var prefix = specification.get_string_member ("package_prefix");
                if (!Regex.match_simple ("^[a-z0-9][a-z0-9+.-]*-$", prefix) || specification.has_member ("packages"))
                    throw new IOError.INVALID_DATA ("Invalid Debian package prefix in the catalogue: %s", prefix);
                string[] simulate = { apt_install[0], "--simulate" };
                for (int index = 1; index < apt_install.length; index++)
                    simulate += apt_install[index];
                var selector = prefix + "*";
                simulate += selector;
                apt_install += selector;
                string[] changes = {};
                string[] manual = {};
                var seen = new HashTable<string, bool> (str_hash, str_equal);
                foreach (var line in query (simulate, false, true).split ("\n")) {
                    if (line.has_prefix ("Remv ") || line.has_prefix ("Purg "))
                        throw new IOError.NOT_SUPPORTED ("Installing the selected packages would remove another package: %s", line);
                    if (line.has_suffix (" set to manually installed."))
                        manual += line.split (" ")[0];
                    if (!line.has_prefix ("Inst ") && !line.has_prefix ("Conf "))
                        continue;
                    var name = line.substring (5).split (" ")[0];
                    if (!seen.contains (name)) {
                        seen.insert (name, true);
                        changes += name;
                    }
                }
                requested = { selector };
                supported = { selector };
                omitted = {};
                missing = changes;
                install_command = apt_install;
                int pending = changes.length + manual.length;
                state = pending == 0 ? "matching" : "different";
                current = pending == 0 ? "APT reports no pending changes for the selected packages." :
                    "%u package changes planned by APT".printf (pending);
                details = changes.length == 0 ? "" : "Packages APT will install, upgrade, or configure\n" + string.joinv (", ", changes);
                if (manual.length > 0)
                    details += (details == "" ? "" : "\n\n") + "Installed packages APT will mark as manual\n" + string.joinv (", ", manual);
                return;
            }
            string[] requested_names = {};
            string[] supported_names = {};
            string[] omitted_names = {};
            string[] missing_names = {};
            bool removable = specification.get_boolean_member_with_default ("removable", false);
            string[] command = { "/usr/bin/dpkg-query", "--show",
                "--showformat=${binary:Package}\t${db:Status-Status}\t${db:Status-Want}\t${db:Status-Eflag}\n" };
            foreach (var node in specification.get_array_member ("packages").get_elements ()) {
                var name = node.get_string ();
                if (!Regex.match_simple ("^[a-z0-9][a-z0-9+.-]*$", name))
                    throw new IOError.INVALID_DATA ("Invalid Debian package name in the catalogue: %s", name);
                requested_names += name;
                if (!removable)
                    command += name;
            }
            var installed = new HashTable<string, bool> (str_hash, str_equal);
            string[] removable_packages = {};
            if (requested_names.length > 0) {
                foreach (var line in query (command, false, removable).split ("\n")) {
                    var columns = line.split ("\t");
                    if (columns.length < 2)
                        continue;
                    var name = columns[0].split (":")[0];
                    if (!(name in requested_names))
                        continue;
                    if (columns[1] == "installed")
                        installed.insert (name, true);
                    if (!removable || columns[1] == "not-installed" || columns[1] == "config-files")
                        continue;
                    if (columns.length != 4 || columns[1] != "installed" || columns[2] == "hold" || columns[3] != "ok") {
                        removal_details = "A package is held or not fully installed: %s".printf (columns[0]);
                        continue;
                    }
                    if (!Regex.match_simple ("^[a-z0-9][a-z0-9+.-]*(:[a-z0-9][a-z0-9-]*)?$", columns[0])) {
                        removal_details = "Debian did not report a valid package name for removal.";
                        continue;
                    }
                    removable_packages += columns[0];
                }
            }
            if (removable && removal_details == "") {
                if (removable_packages.length == 0) {
                    removal_state = "absent";
                    removal_details = "The listed Debian packages are already absent.";
                } else {
                    string[] simulate = { "/usr/bin/dpkg", "--no-act", "--log=/dev/null", "--remove", "--" };
                    string[] remove = { "/usr/bin/dpkg", "--remove", "--" };
                    foreach (var name in removable_packages) {
                        simulate += name;
                        remove += name;
                    }
                    try {
                        query (simulate, false, true);
                        remove_command = remove;
                        removal_state = "available";
                        removal_details = "Remove any installed packages in this Debian group: %s. Keep their configuration files.".printf (
                            string.joinv (", ", requested_names));
                    } catch (Error error) {
                        removal_details = "Debian's dependency check blocked this removal. %s".printf (error.message);
                    }
                }
            }
            string[] candidates_needed = {};
            foreach (var name in requested_names) {
                if (!installed.contains (name))
                    candidates_needed += name;
            }
            var candidates = new HashTable<string, bool> (str_hash, str_equal);
            for (int offset = 0; offset < candidates_needed.length; offset += 32) {
                command = new string[] { "/usr/bin/env", "LC_ALL=C", "/usr/bin/apt-cache", "policy" };
                for (int index = offset; index < int.min (offset + 32, candidates_needed.length); index++)
                    command += candidates_needed[index];
                string package = "";
                foreach (var line in query (command, false, false).split ("\n")) {
                    if (line.has_suffix (":") && !line.has_prefix (" "))
                        package = line.substring (0, line.length - 1).split (":")[0];
                    else if (line.strip ().has_prefix ("Candidate:") && line.strip ().substring ("Candidate:".length).strip () != "(none)")
                        candidates.insert (package, true);
                }
            }
            foreach (var name in requested_names) {
                if (installed.contains (name)) {
                    supported_names += name;
                    installed_count++;
                } else if (candidates.contains (name)) {
                    supported_names += name;
                    missing_names += name;
                } else
                    omitted_names += name;
            }
            requested = requested_names;
            supported = supported_names;
            omitted = omitted_names;
            missing = missing_names;
            bool available_only = specification.has_member ("available_only") && specification.get_boolean_member ("available_only");
            if ((!available_only && omitted_names.length > 0) || supported_names.length == 0) {
                state = "unavailable";
                current = "Required packages are not provided by the configured Debian repositories.";
            } else {
                state = missing_names.length == 0 ? "matching" : installed_count == 0 ? "different" : "partial";
                current = "%u of %u supported packages installed".printf (installed_count, supported_names.length);
                if (omitted_names.length > 0)
                    current += "; %u unavailable in these repositories".printf (omitted_names.length);
            }
            details = missing_names.length == 0 ? "" : "Packages to install: " + string.joinv (", ", missing_names);
            if (omitted_names.length > 0)
                details += (details == "" ? "" : "\n\n") + "Not provided by the configured repositories: " + string.joinv (", ", omitted_names);
            foreach (var name in missing_names)
                apt_install += name;
            install_command = apt_install;
        }
    }
}
