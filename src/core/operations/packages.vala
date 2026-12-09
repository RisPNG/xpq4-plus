namespace WinQ4 {
    public class PackageOperation : Operation {
        private string identity;
        private Json.Object specification;

        public PackageOperation (string identity, Json.Object specification) {
            this.identity = identity;
            this.specification = specification;
        }

        public override bool supports_removal {
            get {
                var kind = specification.get_string_member ("kind");
                return kind == "flatpak" || (kind == "apt" && specification.get_boolean_member_with_default ("removable", false));
            }
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            var kind = specification.get_string_member ("kind");
            if (kind == "apt" || kind == "system") {
                if (!FileUtils.test (Config.HELPER_PATH, FileTest.IS_EXECUTABLE))
                    return new Assessment (OptionState.UNAVAILABLE, "Install XPQ4+'s administrator helper to manage this system option.");
                string report;
                if (identity == "system-root-mc-skin" || identity == "system-passwordless-admin")
                    report = yield run_administrator ("inspect", identity, cancellable);
                else
                    report = yield run_process ({ Config.HELPER_PATH, "--inspect", identity }, cancellable, true, false);
                var parser = new Json.Parser ();
                parser.load_from_data (report);
                var result = parser.get_root ().get_object ();
                OptionState state;
                switch (result.get_string_member ("state")) {
                    case "matching": state = OptionState.MATCHING; break;
                    case "different": state = OptionState.DIFFERENT; break;
                    case "partial": state = OptionState.PARTIAL; break;
                    default: state = OptionState.UNAVAILABLE; break;
                }
                var removal_state = result.get_string_member_with_default ("removal_state", "");
                return new Assessment (state, result.get_string_member ("current"), result.get_string_member ("details"),
                    false, removal_state == "available" ? RemovalState.AVAILABLE :
                    removal_state == "absent" ? RemovalState.ABSENT : RemovalState.BLOCKED,
                    result.get_string_member_with_default ("removal_details", ""));
            }
            if (Environment.find_program_in_path ("flatpak") == null)
                return new Assessment (OptionState.UNAVAILABLE, "Install Flatpak support before selecting this application.", "", true);
            var installed = yield run_process ({ "flatpak", "list", "--app", "--columns=application" }, cancellable, true, false);
            var application = specification.get_string_member ("application");
            bool present = application in installed.strip ().split ("\n");
            string[] user_refs = {};
            if (present)
                user_refs = yield user_flatpak_refs (cancellable);
            else {
                var remotes = yield run_process ({ "flatpak", "remotes", "--user", "--columns=name,url" }, cancellable, true, false);
                foreach (var line in remotes.split ("\n")) {
                    var columns = line.split ("\t");
                    if (columns.length == 2 && columns[0].strip () == "flathub" && columns[1].strip () != "https://dl.flathub.org/repo/")
                        return new Assessment (OptionState.UNAVAILABLE,
                            "Your user remote named flathub does not point to the official Flathub repository.",
                            "", false, RemovalState.ABSENT, "This app is already absent from your account.");
                }
            }
            return new Assessment (present ? OptionState.MATCHING : OptionState.DIFFERENT,
                user_refs.length > 0 ? "Installed for your account" : present ? "Installed system-wide" : "Not installed",
                "Installs from Flathub for your account. Existing system installations also count as installed.",
                false, user_refs.length > 0 ? RemovalState.AVAILABLE : RemovalState.ABSENT,
                user_refs.length > 0 ? "Remove this app from your account. Keep its data, any system-wide copy, and its runtimes."
                    : present ? "Only a system-wide copy is installed." : "This app is already absent from your account.");
        }

        private async string[] user_flatpak_refs (Cancellable? cancellable) throws Error {
            var output = yield run_process ({ "flatpak", "list", "--user", "--app", "--columns=ref" }, cancellable, true, false);
            var application = specification.get_string_member ("application");
            string[] refs = {};
            foreach (var line in output.split ("\n")) {
                var reference = line.strip ();
                if (reference.has_prefix ("app/"))
                    reference = reference.substring (4);
                var components = reference.split ("/");
                if (components.length == 3 && components[0] == application)
                    refs += "app/" + reference;
            }
            return refs;
        }

        public override async void remove (Cancellable? cancellable) throws Error {
            if (!supports_removal)
                throw new IOError.NOT_SUPPORTED ("Removal is unavailable for this option.");
            if (specification.get_string_member ("kind") == "apt") {
                yield run_administrator ("remove", identity, cancellable);
                return;
            }
            var refs = yield user_flatpak_refs (cancellable);
            if (refs.length == 0)
                return;
            string[] arguments = { "flatpak", "uninstall", "--user", "--app", "--noninteractive",
                "--assumeyes", "--no-related", "--" };
            foreach (var reference in refs)
                arguments += reference;
            yield run_process (arguments, cancellable);
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var kind = specification.get_string_member ("kind");
            if (kind == "apt" || kind == "system") {
                yield run_administrator ("apply", identity, null);
                return;
            }
            yield run_process ({ "flatpak", "remote-add", "--user", "--if-not-exists", "flathub", "https://dl.flathub.org/repo/flathub.flatpakrepo" }, cancellable);
            yield run_process ({ "flatpak", "install", "--user", "--noninteractive", "--assumeyes", "flathub", specification.get_string_member ("application") }, null);
        }
    }
}
