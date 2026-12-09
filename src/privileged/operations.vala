namespace WinQ4 {
    public class PrivilegedChange : Object {
        private const string RECOVERY_LIBEXEC = "/usr/local/libexec/winq4-recovery";
        private const string[] ENGLISH_LOCALES = { "en_GB", "en_US" };
        private const string LOCALE_GENERATION = "/etc/locale.gen";
        private const string NMCLI = "/usr/bin/nmcli";
        private const string XORG_INPUT_PREFIX = "/etc/X11/xorg.conf.d/90-winq4-";
        private const string LIBINPUT_PACKAGE = "xserver-xorg-input-libinput";
        private const string APT_SNAPSHOT_HOOK = "DPkg::Pre-Install-Pkgs { \"%s\"; };\nDPkg::Tools::Options::%s::Version \"2\";\n";
        private const string RECOVERY_START_UNIT = "[Unit]\nDescription=Initialise Timeshift scheduling\nConditionPathExists=/etc/timeshift/timeshift.json\nConditionKernelCommandLine=!boot=live\nConditionKernelCommandLine=!boot=casper\nBefore=cron.service\n\n[Service]\nType=oneshot\nExecStart=%s\nRemainAfterExit=yes\n\n[Install]\nWantedBy=multi-user.target\n";
        private const string GRUB_SNAPSHOT_UNIT = "[Unit]\nDescription=Update GRUB Timeshift snapshot entries\nConditionPathExists=/etc/timeshift/timeshift.json\nConditionKernelCommandLine=!boot=live\nConditionKernelCommandLine=!boot=casper\nConditionKernelCommandLine=!overlayroot=tmpfs:recurse=0\nAfter=winq4-recovery-start.service\n\n[Service]\nType=simple\nTimeoutStartSec=5min\nEnvironment=\"PATH=/usr/sbin:/usr/bin:/sbin:/bin\"\nEnvironmentFile=/etc/default/grub-btrfs/config\nExecStart=%s --syslog --timeshift-auto\nRestart=on-failure\nRestartSec=5\n\n[Install]\nWantedBy=multi-user.target\n";
        public string id { get; private set; }
        public Json.Object definition { get; private set; }
        public Json.Object specification { get; private set; }
        public bool supports_removal {
            get {
                return specification.get_string_member ("kind") == "apt" && !specification.has_member ("package_prefix") &&
                    specification.get_boolean_member_with_default ("removable", false);
            }
        }

        public PrivilegedChange (string id) throws Error {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/catalogue.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            foreach (var node in parser.get_root ().get_object ().get_array_member ("options").get_elements ()) {
                var candidate = node.get_object ();
                if (candidate.get_string_member ("id") != id)
                    continue;
                var operation = candidate.get_object_member ("operation");
                var kind = operation.get_string_member ("kind");
                if (kind != "apt" && kind != "system" && !(kind == "upstream" &&
                    id == "development-homebrew" && operation.get_string_member ("upstream") == "homebrew") &&
                    !(kind == "xpq4-preset" && id == "desktop-xpq4-luna"))
                    throw new IOError.PERMISSION_DENIED ("%s is a user operation, not an administrator operation", id);
                if (kind == "system") {
                    switch (id) {
                        case "system-zram":
                        case "system-timesync":
                        case "system-wifi-autoconnect":
                        case "system-en-locales":
                        case "system-mouse-flat":
                        case "system-touchpad-two-finger":
                        case "system-monitor-controls":
                        case "system-passwordless-admin":
                        case "recovery-timeshift":
                        case "recovery-grub-snapshots":
                        case "browsers-vivaldi-install":
                        case "development-vscode":
                        case "development-sublime-text":
                        case "development-pacstall":
                        case "apps-shotcake":
                        case "apps-sunshine-package":
                        case "apps-zerotier":
                        case "apps-porthouse":
                        case "system-default-browser":
                        case "system-default-terminal":
                        case "system-default-editor":
                        case "system-root-mc-skin":
                            break;
                        default:
                            throw new IOError.NOT_SUPPORTED ("Unknown administrator operation: %s", id);
                    }
                }
                this.id = id;
                definition = candidate;
                specification = operation;
                return;
            }
            throw new IOError.NOT_FOUND ("Unknown setup option: %s", id);
        }

        public Json.Object plan () throws Error {
            var plan = new Json.Object ();
            plan.set_string_member ("id", id);
            plan.set_string_member ("title", definition.get_string_member ("title"));
            var packages = new Json.Array ();
            var files = new Json.Array ();
            var services = new Json.Array ();
            if (specification.get_string_member ("kind") == "apt") {
                var selection = new DebianPackages (specification, execute);
                var requested_packages = new Json.Array ();
                foreach (var name in selection.requested)
                    requested_packages.add_string_element (name);
                foreach (var name in selection.supported)
                    packages.add_string_element (name);
                var install_packages = new Json.Array ();
                foreach (var name in selection.missing)
                    install_packages.add_string_element (name);
                var omitted_packages = new Json.Array ();
                foreach (var name in selection.omitted)
                    omitted_packages.add_string_element (name);
                plan.set_array_member ("requested_packages", requested_packages);
                plan.set_array_member ("install_packages", install_packages);
                plan.set_array_member ("omitted_packages", omitted_packages);
                plan.set_string_member ("state", selection.state);
                plan.set_string_member ("current", selection.current);
                plan.set_string_member ("details", selection.details);
            } else if (specification.has_member ("xorg_input")) {
                if (execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}", LIBINPUT_PACKAGE}, false, false).strip () != "installed")
                    packages.add_string_element (LIBINPUT_PACKAGE);
                files.add_string_element (XORG_INPUT_PREFIX + specification.get_string_member ("xorg_input") + ".conf");
            } else if (specification.has_member ("apt_repository")) {
                var repository = specification.get_object_member ("apt_repository");
                packages.add_string_element (repository.get_string_member ("package"));
                if (!apt_repository_configured (repository)) {
                    files.add_string_element ("/etc/apt/keyrings/winq4-%s.asc".printf (repository.get_string_member ("key")));
                    files.add_string_element ("/etc/apt/sources.list.d/%s.sources".printf (repository.get_string_member ("source")));
                }
            } else if (specification.get_string_member ("kind") == "system" && specification.has_member ("upstream")) {
                var artifact = upstream_release (specification.get_string_member ("upstream"));
                if (!release_package_installed (artifact)) {
                    packages.add_string_element ("curl");
                    packages.add_string_element ("ca-certificates");
                    services.add_string_element ("Install verified %s %s package".printf (artifact.get_string_member ("package"),
                        artifact.get_string_member ("package_version")));
                }
                if (artifact.has_member ("services")) {
                    foreach (var unit in artifact.get_array_member ("services").get_elements ())
                        services.add_string_element ("Enable and start " + unit.get_string ());
                }
            } else {
                switch (id) {
                    case "system-zram":
                        packages.add_string_element ("systemd-zram-generator");
                        files.add_string_element ("/etc/systemd/zram-generator.conf.d/50-winq4.conf");
                        services.add_string_element ("Persist zram configuration; restart if systemd does not activate it during reload");
                        break;
                    case "system-timesync":
                        var time = time_synchronization_status (execute);
                        if (time.get_boolean_member ("install_provider"))
                            packages.add_string_element ("systemd-timesyncd");
                        if (time.get_string_member ("state") == "different")
                            services.add_string_element ("Enable and start %s".printf (time.get_string_member ("provider")));
                        plan.set_string_member ("state", time.get_string_member ("state"));
                        plan.set_string_member ("current", time.get_string_member ("current"));
                        plan.set_string_member ("details", time.get_string_member ("details"));
                        break;
                    case "system-wifi-autoconnect":
                        services.add_string_element ("Enable NetworkManager autoconnect for saved Wi-Fi networks");
                        break;
                    case "system-en-locales":
                        if (!FileUtils.test ("/usr/sbin/locale-gen", FileTest.IS_EXECUTABLE))
                            packages.add_string_element ("locales");
                        files.add_string_element (LOCALE_GENERATION);
                        services.add_string_element ("Generate the British and American English UTF-8 locales");
                        break;
                    case "system-monitor-controls":
                        packages.add_string_element ("ddcutil");
                        packages.add_string_element ("i2c-tools");
                        files.add_string_element ("/etc/modules-load.d/winq4-i2c.conf");
                        services.add_string_element ("Load i2c-dev and add the calling account to i2c; sign out afterwards");
                        break;
                    case "system-passwordless-admin":
                        packages.add_string_element ("sudo");
                        files.add_string_element ("/etc/sudoers.d/99-winq4-admin");
                        files.add_string_element ("/etc/polkit-1/rules.d/00-winq4-admin.rules");
                        break;
                    case "recovery-timeshift":
                        packages.add_string_element ("timeshift");
                        packages.add_string_element ("btrfs-progs");
                        packages.add_string_element ("cron");
                        files.add_string_element ("/etc/timeshift/timeshift.json");
                        files.add_string_element (RECOVERY_LIBEXEC + "/apt-pre-snapshot");
                        files.add_string_element (RECOVERY_LIBEXEC + "/recovery-start");
                        files.add_string_element ("/etc/apt/apt.conf.d/80-winq4-snapshots");
                        files.add_string_element ("/etc/systemd/system/winq4-recovery-start.service");
                        services.add_string_element ("Enable Timeshift boot scheduling; retain existing GRUB recovery integration");
                        break;
                    case "recovery-grub-snapshots":
                        packages.add_string_element ("overlayroot");
                        packages.add_string_element ("inotify-tools");
                        packages.add_string_element ("initramfs-tools");
                        packages.add_string_element ("grub2-common");
                        files.add_string_element ("/etc/grub.d/41_snapshots-btrfs");
                        files.add_string_element (RECOVERY_LIBEXEC + "/grub-btrfsd");
                        files.add_string_element ("/etc/default/grub-btrfs/config");
                        files.add_string_element ("/etc/default/grub.d/99-winq4-snapshots.cfg");
                        files.add_string_element ("/etc/systemd/system/winq4-grub-btrfsd.service");
                        services.add_string_element ("Rebuild initramfs and GRUB; keep Timeshift snapshot entries updated");
                        break;
                    case "desktop-xpq4-luna":
                        services.add_string_element ("Install XPQ4 through Q4OS Setup if it is absent");
                        break;
                    case "development-pacstall":
                        packages.add_string_element ("curl");
                        packages.add_string_element ("ca-certificates");
                        services.add_string_element ("Install verified official Pacstall 6.4.2 release package");
                        break;
                    case "development-homebrew":
                        packages.add_string_element ("build-essential");
                        packages.add_string_element ("procps");
                        packages.add_string_element ("curl");
                        packages.add_string_element ("git");
                        packages.add_string_element ("file");
                        packages.add_string_element ("ca-certificates");
                        files.add_string_element ("/home/linuxbrew/.linuxbrew");
                        services.add_string_element ("Prepare the standard prefix for the calling account; install Homebrew and GCC in that user's session");
                        break;
                    case "system-default-terminal":
                        packages.add_string_element ("gnome-console");
                        packages.add_string_element ("xdg-terminal-exec");
                        services.add_string_element ("Set x-terminal-emulator to the Console tab preference through xdg-terminal-exec and update-alternatives");
                        break;
                    case "system-default-browser":
                        packages.add_string_element ("vivaldi-stable");
                        services.add_string_element ("Set x-www-browser and gnome-www-browser to Vivaldi through update-alternatives");
                        break;
                    case "system-default-editor":
                        packages.add_string_element ("mc");
                        services.add_string_element ("Set the native terminal editor alternative to mcedit");
                        break;
                    case "system-root-mc-skin":
                        packages.add_string_element ("mc");
                        files.add_string_element ("/root/.config/mc/ini");
                        break;
                }
            }
            plan.set_array_member ("packages", packages);
            plan.set_array_member ("files", files);
            plan.set_array_member ("services", services);
            plan.set_boolean_member ("requires_admin", true);
            return plan;
        }

        public Json.Object inspect () throws Error {
            var result = new Json.Object ();
            result.set_string_member ("state", "different");
            result.set_string_member ("current", "Not configured");
            result.set_string_member ("details", "");
            if (!is_debian ()) {
                result.set_string_member ("state", "unavailable");
                result.set_string_member ("current", "This administrator operation requires Debian or a Debian-based distribution");
                return result;
            }
            if (id == "system-zram" || id == "system-monitor-controls") {
                var module = id == "system-zram" ? "zram" : "i2c-dev";
                if (!kernel_supports (module)) {
                    result.set_string_member ("state", "unavailable");
                    result.set_string_member ("current", "The running kernel does not provide %s support".printf (module));
                    return result;
                }
            }
            if (specification.get_string_member ("kind") == "apt") {
                var selection = new DebianPackages (specification, execute);
                result.set_string_member ("state", selection.state);
                result.set_string_member ("current", selection.current);
                result.set_string_member ("details", selection.details);
                result.set_string_member ("removal_state", selection.removal_state);
                result.set_string_member ("removal_details", selection.removal_details);
                return result;
            }
            if (specification.has_member ("xorg_input")) {
                var name = specification.get_string_member ("xorg_input") + ".conf";
                var path = XORG_INPUT_PREFIX + name;
                var desired = resources_lookup_data ("/com/rispeng/WinQ4/input/" + name, ResourceLookupFlags.NONE);
                bool configured = FileUtils.test (path, FileTest.IS_REGULAR) &&
                    File.new_for_path (path).load_bytes ().compare (desired) == 0 &&
                    execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}", LIBINPUT_PACKAGE}, false, false).strip () == "installed";
                result.set_string_member ("state", configured ? "matching" : "different");
                result.set_string_member ("current", configured ? "Xorg input defaults are saved" : "The Xorg input defaults are not configured");
                result.set_string_member ("details", "Restart the X session to apply the defaults to currently connected devices.");
                return result;
            }
            if (specification.has_member ("apt_repository")) {
                var repository = specification.get_object_member ("apt_repository");
                var package = repository.get_string_member ("package");
                bool installed = execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}", package}, false, false).strip () == "installed";
                bool configured = installed && apt_repository_configured (repository);
                result.set_string_member ("state", configured ? "matching" : installed ? "partial" : "different");
                result.set_string_member ("current", configured ? "Installed" : installed ? "Installed; the vendor APT source is missing" : "Not installed");
                result.set_string_member ("details", "Installs from the vendor's signed APT repository, which remains available for normal updates.");
                return result;
            }
            if (specification.get_string_member ("kind") == "system" && specification.has_member ("upstream")) {
                if (!supports_trixie_amd64 ()) {
                    result.set_string_member ("state", "unavailable");
                    result.set_string_member ("current", "The verified package requires Debian 13 or Q4OS based on Debian 13 on x86-64");
                    return result;
                }
                var artifact = upstream_release (specification.get_string_member ("upstream"));
                var installed = release_package_installed (artifact);
                string[] units = {};
                if (artifact.has_member ("services")) {
                    foreach (var unit in artifact.get_array_member ("services").get_elements ())
                        units += unit.get_string ();
                }
                var configured = installed && services_ready (units, units, execute);
                result.set_string_member ("state", configured ? "matching" : installed ? "partial" : "different");
                result.set_string_member ("current", configured ? "Installed and configured" : installed ? "Installed; autostart needs configuring" : "The verified release is not installed");
                return result;
            }
            bool matching = false;
            string[] configuration_paths = {};
            switch (id) {
                case "system-zram":
                    configuration_paths = {"/etc/systemd/zram-generator.conf.d/50-winq4.conf"};
                    break;
                case "system-monitor-controls":
                    configuration_paths = {"/etc/modules-load.d/winq4-i2c.conf"};
                    break;
                case "system-passwordless-admin":
                    if (Posix.geteuid () != 0)
                        throw new IOError.PERMISSION_DENIED ("Use the read-only authorised inspector for administrator rules");
                    configuration_paths = {"/etc/polkit-1/rules.d/00-winq4-admin.rules", "/etc/sudoers.d/99-winq4-admin"};
                    break;
                case "recovery-timeshift":
                    configuration_paths = {"/etc/apt/apt.conf.d/80-winq4-snapshots", "/etc/systemd/system/winq4-recovery-start.service"};
                    break;
                case "recovery-grub-snapshots":
                    configuration_paths = {"/etc/default/grub-btrfs/config", "/etc/default/grub.d/99-winq4-snapshots.cfg",
                                           "/etc/systemd/system/winq4-grub-btrfsd.service"};
                    break;
            }
            var configurations = new HashTable<string, string> (str_hash, str_equal);
            foreach (var path in configuration_paths) {
                string contents = "";
                try {
                    FileUtils.get_contents (path, out contents);
                } catch (FileError error) {
                    if (!(error is FileError.NOENT))
                        throw error;
                    contents = "";
                }
                configurations.insert (path, contents);
            }
            switch (id) {
                case "system-zram":
                    matching = configurations.lookup ("/etc/systemd/zram-generator.conf.d/50-winq4.conf").contains ("[zram0]");
                    var swap = execute ({"/usr/sbin/swapon", "--show", "--noheadings", "--output=NAME"}, false, false).strip ().split ("\n");
                    result.set_string_member ("details", "/dev/zram0" in swap
                        ? "zram is active and configured for future boots. Existing disk swap is preserved."
                        : "Configuration is saved for future boots. Restart if zram remains inactive. Existing disk swap is preserved.");
                    break;
                case "system-timesync":
                    return time_synchronization_status (execute);
                case "system-wifi-autoconnect":
                    if (!FileUtils.test (NMCLI, FileTest.IS_EXECUTABLE) ||
                        execute ({ NMCLI, "--wait", "10", "--get-values", "RUNNING", "general", "status" },
                            false, false).strip () != "running") {
                        result.set_string_member ("state", "unavailable");
                        result.set_string_member ("current", "NetworkManager must be running to configure Wi-Fi profiles.");
                        return result;
                    }
                    var user = Posix.geteuid () == 0 && Environment.get_variable ("PKEXEC_UID") != null
                        ? authorized_account ().pw_name : Environment.get_user_name ();
                    uint saved_count;
                    var manual = saved_wifi_reconnect_targets (user, execute, out saved_count);
                    if (saved_count == 0) {
                        result.set_string_member ("state", "unavailable");
                        result.set_string_member ("current", "Save a Wi-Fi network profile in NetworkManager first.");
                        return result;
                    }
                    result.set_string_member ("state", manual.length == 0 ? "matching" : "different");
                    result.set_string_member ("current", "%u of %u saved Wi-Fi profiles have autoconnect enabled.".printf (
                        saved_count - manual.length, saved_count));
                    return result;
                case "system-en-locales":
                    string[] locales = execute ({ "/usr/bin/locale", "-a" }, false, true).split ("\n");
                    matching = true;
                    foreach (var locale in ENGLISH_LOCALES)
                        matching = matching && locale + ".utf8" in locales;
                    result.set_string_member ("details", "British and American English UTF-8 locales support the account's regional settings.");
                    break;
                case "system-monitor-controls":
                    matching = configurations.lookup ("/etc/modules-load.d/winq4-i2c.conf").contains ("i2c-dev");
                    var account = Posix.geteuid () == 0 && Environment.get_variable ("PKEXEC_UID") != null
                        ? authorized_account ().pw_name : Environment.get_user_name ();
                    var groups = execute ({"/usr/bin/id", "--groups", "--name", account}, false, false);
                    matching = matching && (" " + groups.strip () + " ").contains (" i2c ");
                    result.set_string_member ("details", "Sign out after adding the account to i2c. Monitor DDC/CI support is still required.");
                    break;
                case "system-passwordless-admin":
                    var rule = configurations.lookup ("/etc/polkit-1/rules.d/00-winq4-admin.rules");
                    matching = configurations.lookup ("/etc/sudoers.d/99-winq4-admin").strip () == "%sudo ALL=(ALL:ALL) NOPASSWD: ALL" &&
                        rule.contains ("subject.isInGroup(\"sudo\")") && rule.contains ("subject.local") && rule.contains ("subject.active") &&
                        rule.contains ("return polkit.Result.YES;");
                    result.set_string_member ("details", "Members of sudo in an active local session can obtain administrator access without another password prompt.");
                    break;
                case "recovery-timeshift":
                    string filesystem_uuid;
                    try {
                        filesystem_uuid = recovery_filesystem ();
                    } catch (Error error) {
                        result.set_string_member ("state", "unavailable");
                        result.set_string_member ("current", error.message);
                        return result;
                    }
                    if (FileUtils.test ("/etc/timeshift/timeshift.json", FileTest.EXISTS)) {
                        var parser = new Json.Parser ();
                        parser.load_from_file ("/etc/timeshift/timeshift.json");
                        var settings = parser.get_root ().get_object ();
                        matching = settings.has_member ("btrfs_mode") && settings.get_string_member ("btrfs_mode") == "true" &&
                                   settings.get_string_member ("backup_device_uuid") == filesystem_uuid &&
                                   settings.get_string_member ("include_btrfs_home_for_backup") == "false" &&
                                   settings.get_string_member ("include_btrfs_home_for_restore") == "false" &&
                                   settings.get_string_member ("count_weekly") == "7" && settings.get_string_member ("count_daily") == "8" &&
                                   settings.get_string_member ("count_boot") == "2" &&
                                   settings.get_string_member ("schedule_weekly") == "true" && settings.get_string_member ("schedule_daily") == "true" &&
                                   settings.get_string_member ("schedule_boot") == "true" && settings.get_string_member ("schedule_hourly") == "false" &&
                                   settings.get_string_member ("schedule_monthly") == "false";
                    }
                    var hook = RECOVERY_LIBEXEC + "/apt-pre-snapshot";
                    var start = RECOVERY_LIBEXEC + "/recovery-start";
                    bool hook_ready = recovery_script_ready (hook) &&
                        configurations.lookup ("/etc/apt/apt.conf.d/80-winq4-snapshots").strip () == APT_SNAPSHOT_HOOK.printf (hook, hook).strip ();
                    bool startup_ready = recovery_script_ready (start) &&
                        configurations.lookup ("/etc/systemd/system/winq4-recovery-start.service").strip () == RECOVERY_START_UNIT.printf (start).strip () &&
                        services_ready ({"winq4-recovery-start.service"}, {}, execute);
                    matching = matching && hook_ready && startup_ready && services_ready ({"cron.service"}, {"cron.service"}, execute);
                    result.set_string_member ("details", FileUtils.test ("/etc/systemd/system/winq4-grub-btrfsd.service", FileTest.IS_REGULAR) ||
                        FileUtils.test ("/usr/bin/grub-btrfsd", FileTest.IS_EXECUTABLE)
                        ? "Existing grub-btrfs integration is retained. Home remains outside system restoration."
                        : "Timeshift scheduling and APT snapshots are supported. GRUB snapshot previews can be installed with the separate recovery option.");
                    break;
                case "recovery-grub-snapshots":
                    try {
                        recovery_filesystem ();
                        var boot = execute ({"/usr/bin/findmnt", "--noheadings", "--output", "FSROOT", "--target", "/boot"}, false, true).strip ();
                        if (boot != "/@" || !FileUtils.test ("/boot/grub/grub.cfg", FileTest.EXISTS) ||
                            !FileUtils.test ("/usr/sbin/update-grub", FileTest.IS_EXECUTABLE))
                            throw new IOError.NOT_SUPPORTED ("Snapshot previews require GRUB with /boot inside the Btrfs @ root");
                    } catch (Error error) {
                        result.set_string_member ("state", "unavailable");
                        result.set_string_member ("current", error.message);
                        return result;
                    }
                    var daemon = RECOVERY_LIBEXEC + "/grub-btrfsd";
                    matching = recovery_script_ready ("/etc/grub.d/41_snapshots-btrfs") && recovery_script_ready (daemon) &&
                               configurations.lookup ("/etc/default/grub-btrfs/config").contains ("overlayroot=tmpfs:recurse=0") &&
                               configurations.lookup ("/etc/default/grub.d/99-winq4-snapshots.cfg").contains ("GRUB_TIMEOUT=5") &&
                               configurations.lookup ("/etc/systemd/system/winq4-grub-btrfsd.service").strip () == GRUB_SNAPSHOT_UNIT.printf (daemon).strip () &&
                               services_ready ({"winq4-grub-btrfsd.service"}, {"winq4-grub-btrfsd.service"}, execute);
                    result.set_string_member ("details", "Root writes in a snapshot preview stay in RAM. Separately mounted home, EFI, logs and caches remain writable; use Timeshift Restore for a permanent rollback.");
                    break;
                case "desktop-xpq4-luna":
                    matching = xpq4_installed ();
                    if (!matching && !xpq4_install_supported ()) {
                        result.set_string_member ("state", "unavailable");
                        result.set_string_member ("current", "Q4OS Trinity and Q4OS Setup are required to install XPQ4");
                        return result;
                    }
                    result.set_string_member ("details", "Installs the verified official XPQ4 package through Q4OS Setup.");
                    break;
                case "development-pacstall":
                    matching = execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}", "pacstall"}, false, false).strip () == "installed" ||
                               FileUtils.test ("/usr/bin/pacstall", FileTest.IS_EXECUTABLE);
                    result.set_string_member ("details", "Installs the verified official Pacstall 6.4.2 release package through APT.");
                    break;
                case "development-homebrew":
                    matching = FileUtils.test ("/home/linuxbrew/.linuxbrew/bin/brew", FileTest.IS_EXECUTABLE);
                    result.set_string_member ("details", "Homebrew and GCC are installed as the signed-in user after the standard prefix is prepared.");
                    break;
                case "system-default-terminal":
                    matching = execute ({"/usr/bin/update-alternatives", "--query", "x-terminal-emulator"}, false, false).contains ("\nValue: /usr/bin/xdg-terminal-exec\n");
                    break;
                case "system-default-browser":
                    matching = true;
                    foreach (var alternative in new string[] { "x-www-browser", "gnome-www-browser" })
                        matching = execute ({"/usr/bin/update-alternatives", "--query", alternative}, false, false).contains ("\nValue: /usr/bin/vivaldi-stable\n") && matching;
                    break;
                case "system-default-editor":
                    matching = execute ({"/usr/bin/update-alternatives", "--query", "editor"}, false, false).contains ("\nValue: /usr/bin/mcedit\n");
                    break;
                case "system-root-mc-skin":
                    if (Posix.geteuid () != 0)
                        throw new IOError.PERMISSION_DENIED ("Use the read-only authorised inspector for root's Midnight Commander preferences");
                    if (FileUtils.test ("/root/.config/mc/ini", FileTest.EXISTS)) {
                        var preferences = new KeyFile ();
                        preferences.load_from_file ("/root/.config/mc/ini", KeyFileFlags.NONE);
                        matching = preferences.has_group ("Midnight-Commander") && preferences.has_key ("Midnight-Commander", "skin") &&
                                   preferences.get_string ("Midnight-Commander", "skin") == "yadt256-defbg";
                    }
                    result.set_string_member ("details", "The inspector returns only whether root's skin matches; it does not expose other root preferences.");
                    break;
            }
            result.set_string_member ("state", matching ? "matching" : "different");
            result.set_string_member ("current", matching ? "Desired system setup is present" : "Desired system setup is not fully configured");
            return result;
        }

        public void apply (bool removing = false) throws Error {
            if (Posix.geteuid () != 0)
                throw new IOError.PERMISSION_DENIED ("Administrator authorisation is required");
            if (removing && !supports_removal)
                throw new IOError.NOT_SUPPORTED ("Removal is unavailable for this option.");
            if (!is_debian ())
                throw new IOError.NOT_SUPPORTED ("This operation requires Debian or a Debian-based distribution");
            if (!FileUtils.test ("/run/systemd/system", FileTest.IS_DIR))
                throw new IOError.NOT_SUPPORTED ("Administrator operations require an installed systemd system");
            string command_line;
            FileUtils.get_contents ("/proc/cmdline", out command_line);
            if (command_line.contains ("boot=live") || command_line.contains ("boot=casper") || command_line.contains ("overlayroot="))
                throw new IOError.NOT_SUPPORTED ("Boot the installed system before applying administrator operations");
            if (specification.get_string_member ("kind") == "system" && specification.has_member ("upstream")) {
                if (!supports_trixie_amd64 ())
                    throw new IOError.NOT_SUPPORTED ("The verified package requires Debian 13 or Q4OS based on Debian 13 on x86-64");
                var artifact = upstream_release (specification.get_string_member ("upstream"));
                if (!release_package_installed (artifact)) {
                    install_system_packages ({"curl", "ca-certificates"});
                    install_verified_release (artifact, false);
                }
                if (artifact.has_member ("services")) {
                    string[] command = {"/usr/bin/systemctl", "enable", "--now"};
                    foreach (var unit in artifact.get_array_member ("services").get_elements ())
                        command += unit.get_string ();
                    execute (command, true, true);
                }
                return;
            }
            if (specification.get_string_member ("kind") == "apt") {
                var selection = new DebianPackages (specification, execute);
                if (removing) {
                    if (selection.removal_state == "blocked")
                        throw new IOError.NOT_SUPPORTED ("%s", selection.removal_details);
                    stdout.printf ("%s\n", selection.removal_details);
                    stdout.flush ();
                    if (selection.removal_state == "available")
                        execute (selection.remove_command, true, true);
                    return;
                }
                if (selection.state == "unavailable")
                    throw new IOError.NOT_SUPPORTED ("%s\n%s", selection.current, selection.details);
                if (selection.state != "matching") {
                    execute ({"/usr/bin/apt-get", "update"}, true, true);
                    selection = new DebianPackages (specification, execute);
                    if (selection.state == "unavailable")
                        throw new IOError.NOT_SUPPORTED ("%s\n%s", selection.current, selection.details);
                }
                stdout.printf ("%s\n%s\n", selection.current, selection.details);
                if (selection.state != "matching")
                    execute (selection.install_command, true, true);
                return;
            }
            if (id == "system-timesync") {
                var time = time_synchronization_status (execute);
                if (time.get_string_member ("state") == "unavailable")
                    throw new IOError.NOT_SUPPORTED ("%s\n%s", time.get_string_member ("current"), time.get_string_member ("details"));
                if (time.get_string_member ("state") == "matching")
                    return;
                if (time.get_boolean_member ("install_provider"))
                    install_system_packages ({"systemd-timesyncd"});
                var provider = time.get_string_member ("provider");
                if (time.get_boolean_member ("enabled"))
                    execute ({"/usr/bin/systemctl", "start", provider}, true, true);
                else
                    execute ({"/usr/bin/systemctl", "enable", "--now", provider}, true, true);
                return;
            }
            if (id == "system-wifi-autoconnect") {
                uint saved_count;
                var manual = saved_wifi_reconnect_targets (authorized_account ().pw_name, execute, out saved_count);
                if (saved_count == 0)
                    throw new IOError.NOT_SUPPORTED ("Save a Wi-Fi network profile in NetworkManager first.");
                uint applied = 0;
                foreach (var uuid in manual) {
                    execute ({ NMCLI, "--wait", "10", "connection", "modify", "uuid", uuid,
                        "connection.autoconnect", "yes" }, false, true);
                    stdout.printf ("Enabled autoconnect for %u of %u Wi-Fi profiles that needed it.\n", ++applied, manual.length);
                    stdout.flush ();
                }
                return;
            }
            if (id == "system-zram" || id == "system-monitor-controls") {
                var module = id == "system-zram" ? "zram" : "i2c-dev";
                if (!kernel_supports (module))
                    throw new IOError.NOT_SUPPORTED ("The running kernel does not provide %s support", module);
            }
            string? uuid = null;
            if (id == "recovery-timeshift")
                uuid = recovery_filesystem ();
            if (id == "recovery-grub-snapshots") {
                recovery_filesystem ();
                var boot = execute ({"/usr/bin/findmnt", "--noheadings", "--output", "FSROOT", "--target", "/boot"}, false, true).strip ();
                if (boot != "/@" || !FileUtils.test ("/boot/grub/grub.cfg", FileTest.EXISTS) ||
                    !FileUtils.test ("/usr/sbin/update-grub", FileTest.IS_EXECUTABLE))
                    throw new IOError.NOT_SUPPORTED ("Snapshot previews require existing GRUB with /boot inside the Btrfs @ root");
                var timeshift = new PrivilegedChange ("recovery-timeshift");
                if (timeshift.inspect ().get_string_member ("state") != "matching")
                    throw new IOError.NOT_SUPPORTED ("Configure Timeshift recovery before enabling snapshot previews");
            }
            if (id == "recovery-timeshift" || id == "recovery-grub-snapshots")
                prepare_recovery_directory (File.new_for_path (RECOVERY_LIBEXEC), true);
            if (id == "desktop-xpq4-luna") {
                if (xpq4_installed ())
                    return;
                if (!xpq4_install_supported ())
                    throw new IOError.NOT_SUPPORTED ("Q4OS Trinity and Q4OS Setup are required to install XPQ4");
            }
            string? caller = null;
            Posix.uid_t caller_uid = 0;
            Posix.gid_t caller_gid = 0;
            if (id == "system-monitor-controls" || id == "development-homebrew") {
                unowned Posix.Passwd account = authorized_account ();
                caller = account.pw_name;
                caller_uid = account.pw_uid;
                caller_gid = account.pw_gid;
                if (id == "development-homebrew") {
                    var prefix = File.new_for_path ("/home/linuxbrew/.linuxbrew");
                    if (prefix.query_exists ()) {
                        var information = prefix.query_info ("standard::type,unix::uid", FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                        if (information.get_file_type () != FileType.DIRECTORY || information.get_attribute_uint32 ("unix::uid") != caller_uid)
                            throw new IOError.PERMISSION_DENIED ("The Homebrew prefix belongs to another account or is not a directory; existing installations are preserved");
                    }
                }
            }
            var plan = plan ();
            if (specification.has_member ("apt_repository")) {
                var repository = specification.get_object_member ("apt_repository");
                var vendor = repository.get_string_member ("key");
                var source = repository.get_string_member ("source");
                var address = repository.get_string_member ("uri");
                if (!apt_repository_configured (repository)) {
                    var bytes = resources_lookup_data ("/com/rispeng/WinQ4/keys/%s.asc".printf (vendor), ResourceLookupFlags.NONE);
                    var key_path = "/etc/apt/keyrings/winq4-%s.asc".printf (vendor);
                    var suite = repository.get_string_member ("suite");
                    var components = repository.get_string_member_with_default ("components", "");
                    replace_configuration (key_path, (string) bytes.get_data (), 0644);
                    replace_configuration ("/etc/apt/sources.list.d/%s.sources".printf (source),
                        "Types: deb\nURIs: %s\nSuites: %s\n%sSigned-By: %s\n".printf (address, suite,
                            components == "" ? "" : "Components: %s\n".printf (components), key_path), 0644);
                }
            }
            string[] packages = {};
            foreach (var node in plan.get_array_member ("packages").get_elements ())
                packages += node.get_string ();
            if (packages.length > 0)
                install_system_packages (packages);
            if (specification.has_member ("xorg_input")) {
                var name = specification.get_string_member ("xorg_input") + ".conf";
                var contents = resources_lookup_data ("/com/rispeng/WinQ4/input/" + name, ResourceLookupFlags.NONE);
                replace_configuration (XORG_INPUT_PREFIX + name, (string) contents.get_data (), 0644);
                stdout.printf ("Xorg input defaults saved. Restart the X session to apply them to connected devices.\n");
                return;
            }
            switch (id) {
                case "system-zram":
                    replace_configuration ("/etc/systemd/zram-generator.conf.d/50-winq4.conf", "[zram0]\n", 0644);
                    execute ({"/usr/bin/systemctl", "daemon-reload"}, true, true);
                    stdout.printf ("zram configuration saved. Restart the computer if zram remains inactive.\n");
                    break;
                case "system-en-locales":
                    string locale_configuration;
                    FileUtils.get_contents (LOCALE_GENERATION, out locale_configuration);
                    var configured = locale_configuration;
                    foreach (var locale in ENGLISH_LOCALES) {
                        var definition = Regex.escape_string (locale + ".UTF-8") + "[\t ]+UTF-8[\t ]*$";
                        if (Regex.match_simple ("^[\t ]*" + definition, configured, RegexCompileFlags.MULTILINE))
                            continue;
                        var disabled = new Regex ("^[\t ]*#[\t ]*" + definition, RegexCompileFlags.MULTILINE);
                        var entry = locale + ".UTF-8 UTF-8";
                        if (disabled.match (configured))
                            configured = disabled.replace_literal (configured, -1, 0, entry);
                        else
                            configured += (configured == "" || configured.has_suffix ("\n") ? "" : "\n") + entry + "\n";
                    }
                    if (configured != locale_configuration)
                        replace_configuration (LOCALE_GENERATION, configured, 0644);
                    execute ({ "/usr/sbin/locale-gen", "--keep-existing" }, true, true);
                    break;
                case "system-monitor-controls":
                    replace_configuration ("/etc/modules-load.d/winq4-i2c.conf", "i2c-dev\n", 0644);
                    execute ({"/usr/sbin/modprobe", "i2c-dev"}, true, true);
                    if (Posix.getgrnam ("i2c") == null)
                        execute ({"/usr/sbin/groupadd", "--system", "i2c"}, true, true);
                    execute ({"/usr/sbin/usermod", "--append", "--groups", "i2c", caller}, true, true);
                    stdout.printf ("Monitor permissions saved. Sign out and sign in to use the new group.\n");
                    break;
                case "system-passwordless-admin":
                    replace_configuration ("/etc/sudoers.d/99-winq4-admin", "%sudo ALL=(ALL:ALL) NOPASSWD: ALL\n", 0440);
                    execute ({"/usr/sbin/visudo", "--check", "--file", "/etc/sudoers.d/99-winq4-admin"}, true, true);
                    replace_configuration ("/etc/polkit-1/rules.d/00-winq4-admin.rules",
                        "polkit.addRule(function(action, subject) {\n    if (subject.isInGroup(\"sudo\") && subject.local && subject.active) {\n        return polkit.Result.YES;\n    }\n});\n", 0644);
                    break;
                case "recovery-timeshift":
                    var packaged_hook = Path.build_filename (Config.LIBEXEC_DIR, "apt-pre-snapshot");
                    var packaged_start = Path.build_filename (Config.LIBEXEC_DIR, "recovery-start");
                    foreach (var script in new string[] {packaged_hook, packaged_start}) {
                        if (!recovery_script_ready (script))
                            throw new IOError.PERMISSION_DENIED ("Reinstall XPQ4+ to restore the packaged recovery script: %s", script);
                    }
                    string hook_script, boot_script;
                    FileUtils.get_contents (packaged_hook, out hook_script);
                    FileUtils.get_contents (packaged_start, out boot_script);
                    var hook = RECOVERY_LIBEXEC + "/apt-pre-snapshot";
                    var start = RECOVERY_LIBEXEC + "/recovery-start";
                    replace_configuration (hook, hook_script, 0755);
                    replace_configuration (start, boot_script, 0755);
                    var settings = new Json.Object ();
                    if (FileUtils.test ("/etc/timeshift/timeshift.json", FileTest.EXISTS)) {
                        var parser = new Json.Parser ();
                        parser.load_from_file ("/etc/timeshift/timeshift.json");
                        settings = parser.get_root ().get_object ();
                    }
                    settings.set_string_member ("backup_device_uuid", uuid);
                    settings.set_string_member ("parent_device_uuid", "");
                    settings.set_string_member ("do_first_run", "false");
                    settings.set_string_member ("btrfs_mode", "true");
                    settings.set_string_member ("include_btrfs_home_for_backup", "false");
                    settings.set_string_member ("include_btrfs_home_for_restore", "false");
                    settings.set_string_member ("stop_cron_emails", "true");
                    settings.set_string_member ("schedule_monthly", "false");
                    settings.set_string_member ("schedule_weekly", "true");
                    settings.set_string_member ("schedule_daily", "true");
                    settings.set_string_member ("schedule_hourly", "false");
                    settings.set_string_member ("schedule_boot", "true");
                    settings.set_string_member ("count_weekly", "7");
                    settings.set_string_member ("count_daily", "8");
                    settings.set_string_member ("count_boot", "2");
                    if (!settings.has_member ("exclude"))
                        settings.set_array_member ("exclude", new Json.Array ());
                    if (!settings.has_member ("exclude-apps"))
                        settings.set_array_member ("exclude-apps", new Json.Array ());
                    var node = new Json.Node (Json.NodeType.OBJECT);
                    node.set_object (settings);
                    replace_configuration ("/etc/timeshift/timeshift.json", Json.to_string (node, true) + "\n", 0644);
                    replace_configuration ("/etc/apt/apt.conf.d/80-winq4-snapshots", APT_SNAPSHOT_HOOK.printf (hook, hook), 0644);
                    replace_configuration ("/etc/systemd/system/winq4-recovery-start.service", RECOVERY_START_UNIT.printf (start), 0644);
                    execute ({"/usr/bin/systemctl", "daemon-reload"}, true, true);
                    execute ({"/usr/bin/systemctl", "enable", "winq4-recovery-start.service"}, true, true);
                    execute ({"/usr/bin/systemctl", "enable", "--now", "cron.service"}, true, true);
                    stdout.printf ("Timeshift schedule saved. Initial and due snapshots use Timeshift's normal scheduling.\n");
                    break;
                case "recovery-grub-snapshots":
                    var menu_script = resources_lookup_data ("/com/rispeng/WinQ4/recovery/grub-btrfs/41_snapshots-btrfs", ResourceLookupFlags.NONE);
                    replace_configuration ("/etc/grub.d/41_snapshots-btrfs", (string) menu_script.get_data (), 0755);
                    var monitor_script = resources_lookup_data ("/com/rispeng/WinQ4/recovery/grub-btrfs/grub-btrfsd", ResourceLookupFlags.NONE);
                    var daemon = RECOVERY_LIBEXEC + "/grub-btrfsd";
                    replace_configuration (daemon, (string) monitor_script.get_data (), 0755);
                    var recovery_config = resources_lookup_data ("/com/rispeng/WinQ4/recovery/grub-btrfs/config", ResourceLookupFlags.NONE);
                    replace_configuration ("/etc/default/grub-btrfs/config", (string) recovery_config.get_data (), 0644);
                    replace_configuration ("/etc/default/grub.d/99-winq4-snapshots.cfg", "GRUB_TIMEOUT_STYLE=menu\nGRUB_TIMEOUT=5\n", 0644);
                    replace_configuration ("/etc/systemd/system/winq4-grub-btrfsd.service", GRUB_SNAPSHOT_UNIT.printf (daemon), 0644);
                    execute ({"/usr/sbin/update-initramfs", "-u", "-k", "all"}, true, true);
                    execute ({"/usr/sbin/update-grub"}, true, true);
                    execute ({"/usr/bin/systemctl", "daemon-reload"}, true, true);
                    execute ({"/usr/bin/systemctl", "enable", "--now", "winq4-grub-btrfsd.service"}, true, true);
                    if (FileUtils.test ("/usr/lib/systemd/system/grub-btrfsd.service", FileTest.EXISTS) ||
                        FileUtils.test ("/etc/systemd/system/grub-btrfsd.service", FileTest.EXISTS))
                        execute ({"/usr/bin/systemctl", "disable", "--now", "grub-btrfsd.service"}, true, true);
                    stdout.printf ("GRUB snapshot previews configured. Use Timeshift Restore for a permanent rollback.\n");
                    break;
                case "desktop-xpq4-luna":
                case "development-pacstall":
                    var xpq4 = id == "desktop-xpq4-luna";
                    install_verified_release (upstream_release (xpq4 ? "xpq4-trinity" : "pacstall"), xpq4);
                    if (xpq4 && !xpq4_installed ())
                        throw new IOError.FAILED ("Q4OS Setup did not install XPQ4 Windows XP Luna");
                    break;
                case "development-homebrew":
                    var prefix = File.new_for_path ("/home/linuxbrew/.linuxbrew");
                    if (!prefix.query_exists ()) {
                        var parent = File.new_for_path ("/home/linuxbrew");
                        if (!parent.query_exists ()) {
                            parent.make_directory ();
                            Posix.chmod (parent.get_path (), 0755);
                        }
                        var information = parent.query_info ("standard::type,unix::uid,unix::mode", FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                        if (information.get_file_type () != FileType.DIRECTORY || information.get_attribute_uint32 ("unix::uid") != 0 ||
                            (information.get_attribute_uint32 ("unix::mode") & 0022) != 0)
                            throw new IOError.PERMISSION_DENIED ("The Homebrew parent directory must be a root-owned directory without group or other write access");
                        prefix.make_directory ();
                        if (Posix.chown (prefix.get_path (), caller_uid, caller_gid) != 0 || Posix.chmod (prefix.get_path (), 0755) != 0)
                            throw new IOError.FAILED ("Cannot prepare the Homebrew prefix for %s", caller);
                    }
                    stdout.printf ("Homebrew's standard prefix is ready for %s. Installation continues as that account.\n", caller);
                    break;
                case "system-default-terminal":
                case "system-default-editor":
                case "system-default-browser":
                    string[] alternatives = id == "system-default-browser" ? new string[] { "x-www-browser", "gnome-www-browser" } :
                        id == "system-default-terminal" ? new string[] { "x-terminal-emulator" } : new string[] { "editor" };
                    var destination = id == "system-default-browser" ? "/usr/bin/vivaldi-stable" :
                        id == "system-default-terminal" ? "/usr/bin/xdg-terminal-exec" : "/usr/bin/mcedit";
                    foreach (var alternative in alternatives) {
                        var registered = execute ({"/usr/bin/update-alternatives", "--query", alternative}, false, false);
                        if (!registered.contains ("\nAlternative: " + destination + "\n"))
                            execute ({"/usr/bin/update-alternatives", "--install", "/usr/bin/" + alternative, alternative, destination, "40"}, true, true);
                        execute ({"/usr/bin/update-alternatives", "--set", alternative, destination}, true, true);
                    }
                    break;
                case "system-root-mc-skin":
                    var preferences = new KeyFile ();
                    if (FileUtils.test ("/root/.config/mc/ini", FileTest.EXISTS))
                        preferences.load_from_file ("/root/.config/mc/ini", KeyFileFlags.KEEP_COMMENTS);
                    preferences.set_string ("Midnight-Commander", "skin", "yadt256-defbg");
                    replace_configuration ("/root/.config/mc/ini", preferences.to_data (), 0600);
                    break;
            }
        }

        private static unowned Posix.Passwd authorized_account () throws Error {
            uint64 uid = 0;
            var identity = Environment.get_variable ("PKEXEC_UID");
            if (identity == null || !uint64.try_parse (identity, out uid) || uid == 0 || uid > uint32.MAX)
                throw new IOError.PERMISSION_DENIED ("This operation requires the account authorized by pkexec");
            unowned Posix.Passwd? account = Posix.getpwuid ((Posix.uid_t) uid);
            if (account == null)
                throw new IOError.NOT_FOUND ("The authorized account no longer exists");
            return account;
        }

        private static bool xpq4_installed () throws Error {
            return FileUtils.test ("/opt/trinity/share/apps/kthememanager/themes/30_WindowsXP_Luna/30_WindowsXP_Luna.xml", FileTest.IS_REGULAR) &&
                execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}", "xpq4-trinity"}, false, false).strip () == "installed";
        }

        private static bool xpq4_install_supported () {
            return FileUtils.test ("/etc/q4os/q4base.conf", FileTest.IS_REGULAR) &&
                FileUtils.test ("/usr/bin/qsinst", FileTest.IS_EXECUTABLE) &&
                FileUtils.test ("/opt/trinity/bin/ktheme_setter", FileTest.IS_EXECUTABLE);
        }

        private static Json.Object upstream_release (string name) throws Error {
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/upstreams.json", ResourceLookupFlags.NONE);
            var manifest = new Json.Parser ();
            manifest.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            return manifest.get_root ().get_object ().get_object_member ("artifacts").get_object_member (name);
        }

        private static bool apt_repository_configured (Json.Object repository) throws Error {
            var address = repository.get_string_member ("uri");
            var suite = repository.get_string_member ("suite");
            var index_base = address + (suite.has_suffix ("/") ? "/" + suite : "/dists/" + suite + "/");
            var sources = execute ({"/usr/bin/apt-get", "indextargets", "--no-release-info", "--format", "$(BASE_URI)",
                "Identifier: Packages"}, false, true);
            return index_base in sources.split ("\n");
        }

        private static bool supports_trixie_amd64 () throws Error {
            string release;
            FileUtils.get_contents ("/etc/os-release", out release);
            return Regex.match_simple ("^VERSION_CODENAME=(?:trixie|\"trixie\"|'trixie')$", release, RegexCompileFlags.MULTILINE) &&
                execute ({"/usr/bin/dpkg", "--print-architecture"}, false, true).strip () == "amd64";
        }

        private static bool release_package_installed (Json.Object artifact) throws Error {
            var status = execute ({"/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}\t${Version}",
                artifact.get_string_member ("package")}, false, false).strip ().split ("\t", 2);
            if (status.length != 2 || status[0] != "installed")
                return false;
            var comparison = new Subprocess.newv ({"/usr/bin/dpkg", "--compare-versions", status[1], "ge",
                artifact.get_string_member ("package_version")}, SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
            comparison.wait ();
            return comparison.get_successful ();
        }

        private static void install_verified_release (Json.Object artifact, bool xpq4) throws Error {
            var temporary = DirUtils.make_tmp ("winq4-installer-XXXXXX");
            var archive = Path.build_filename (temporary, xpq4 ? "setup_xpq4-trinity.qsi" : "release.deb");
            try {
                execute ({"/usr/bin/curl", "--fail", "--location", "--proto", "=https", "--tlsv1.2",
                    "--connect-timeout", "15", "--max-time", "90", "--max-filesize", artifact.get_int_member ("bytes").to_string (),
                    "--output", archive, artifact.get_string_member ("url")}, true, true);
                var file = File.new_for_path (archive);
                uint8[] contents;
                file.load_contents (null, out contents, null);
                if (Checksum.compute_for_data (ChecksumType.SHA256, contents) != artifact.get_string_member ("sha256"))
                    throw new IOError.INVALID_DATA ("The upstream installer failed SHA-256 verification");
                if (xpq4)
                    execute ({"/usr/bin/qsinst", archive}, true, true);
                else
                    execute ({"/usr/bin/apt-get", "--yes", "--no-remove", "-o", "Dpkg::Options::=--force-confold", "install", archive}, true, true);
            } finally {
                FileUtils.unlink (archive);
                DirUtils.remove (temporary);
            }
        }

        public static bool services_ready (string[] enabled_units, string[] active_units, DebianPackageQuery query) throws Error {
            foreach (var unit in enabled_units) {
                var response = query ({"/usr/bin/systemctl", "show", "--property=LoadState,UnitFileState,ActiveState", unit}, false, false);
                var properties = response.strip ().split ("\n");
                if (!("LoadState=loaded" in properties) || !("UnitFileState=enabled" in properties) ||
                    (unit in active_units && !("ActiveState=active" in properties)))
                    return false;
            }
            return true;
        }

        public static string[] saved_wifi_reconnect_targets (string user, DebianPackageQuery query,
                                                             out uint saved_count) throws Error {
            saved_count = 0;
            string[] manual = {};
            var profiles = query ({ NMCLI, "--wait", "10", "--escape", "no", "--get-values",
                "UUID,TYPE,AUTOCONNECT,FILENAME", "connection", "show" }, false, true);
            foreach (var line in profiles.split ("\n")) {
                var fields = line.split (":", 4);
                if (fields.length != 4 || fields[1] != "802-11-wireless" || !Uuid.string_is_valid (fields[0]) ||
                    !fields[3].has_prefix ("/") || fields[3].has_prefix ("/run/") || fields[3].has_prefix ("/var/run/"))
                    continue;
                var profile = query ({ NMCLI, "--wait", "10", "--escape", "no", "--get-values",
                    "connection.permissions,802-11-wireless.mode", "connection", "show", "uuid", fields[0] },
                    false, true).split ("\n");
                if (profile.length < 2 || (profile[1] != "" && profile[1] != "infrastructure"))
                    continue;
                bool accessible = profile[0] == "";
                foreach (var permission in profile[0].split (",")) {
                    var identity = permission.strip ().split (":", 3);
                    if (identity.length >= 2 && identity[0] == "user" && identity[1] == user)
                        accessible = true;
                }
                if (!accessible)
                    continue;
                saved_count++;
                if (fields[2] == "no")
                    manual += fields[0];
            }
            return manual;
        }

        public static Json.Object time_synchronization_status (DebianPackageQuery query) throws Error {
            var status = query ({"/usr/bin/timedatectl", "show", "--property=CanNTP", "--property=NTP", "--property=NTPSynchronized"},
                false, false).strip ().split ("\n");
            var environment = query ({"/usr/bin/systemctl", "show", "--property=Environment", "--value", "systemd-timedated.service"}, false, false);
            MatchInfo override_match;
            var override_pattern = new Regex ("(?:^|[\\s\"])SYSTEMD_TIMEDATED_NTP_SERVICES=([^\\s\"]*)");
            bool overridden = override_pattern.match (environment, 0, out override_match);
            var candidates = overridden ? override_match.fetch (1).split (":") :
                query ({"/usr/bin/systemd-analyze", "cat-config", "systemd/ntp-units.d"}, false, false).split ("\n");
            string provider = "";
            string[] known = {};
            string[] in_use = {};
            bool active = false;
            bool enabled = false;
            bool default_masked = false;
            foreach (var candidate in candidates) {
                var unit = candidate.strip ();
                if (!Regex.match_simple ("^[a-zA-Z0-9_:.@\\\\-]+\\.service$", unit))
                    continue;
                var properties = query ({"/usr/bin/systemctl", "show", "--property=Id,LoadState,UnitFileState,ActiveState", "--", unit},
                    false, false).strip ().split ("\n");
                if (unit == "systemd-timesyncd.service" && "LoadState=masked" in properties)
                    default_masked = true;
                if (!("LoadState=loaded" in properties))
                    continue;
                foreach (var property in properties) {
                    if (property.has_prefix ("Id="))
                        unit = property.substring (3);
                }
                if (unit in known)
                    continue;
                known += unit;
                bool unit_active = "ActiveState=active" in properties || "ActiveState=activating" in properties;
                bool unit_enabled = "UnitFileState=enabled" in properties;
                if (unit_active || unit_enabled)
                    in_use += unit;
                if (provider == "" || (!active && !enabled && (unit_active || unit_enabled))) {
                    provider = unit;
                    active = unit_active;
                    enabled = unit_enabled;
                }
            }

            var result = new Json.Object ();
            bool install_provider = provider == "" && "CanNTP=no" in status && !overridden && !default_masked;
            result.set_string_member ("provider", install_provider ? "systemd-timesyncd.service" : provider);
            result.set_boolean_member ("install_provider", install_provider);
            result.set_boolean_member ("enabled", enabled);
            var clock = "NTPSynchronized=yes" in status ? "The clock is synchronized." : "The clock has not synchronized yet.";
            if (in_use.length > 1) {
                result.set_string_member ("state", "unavailable");
                result.set_string_member ("current", "Multiple network time providers are active or enabled");
                result.set_string_member ("details", string.joinv (", ", in_use) + ". Keep one provider before changing network time synchronization.");
            } else if (provider != "") {
                result.set_string_member ("state", enabled && active ? "matching" : "different");
                result.set_string_member ("current", "%s is %s and %s".printf (provider, enabled ? "enabled" : "not enabled at boot", active ? "active" : "inactive"));
                result.set_string_member ("details", clock);
            } else if (install_provider) {
                result.set_string_member ("state", "different");
                result.set_string_member ("current", "No network time provider is installed");
                result.set_string_member ("details", "Installs and enables systemd-timesyncd.");
            } else if ("NTP=yes" in status) {
                result.set_string_member ("state", "matching");
                result.set_string_member ("current", "Network time synchronization is active");
                result.set_string_member ("details", "systemd did not identify the active provider. " + clock);
            } else {
                result.set_string_member ("state", "unavailable");
                result.set_string_member ("current", "No available network time provider could be identified");
                result.set_string_member ("details", default_masked ? "systemd-timesyncd is masked." : "Check systemd's network time provider configuration.");
            }
            return result;
        }

        private static void install_system_packages (string[] names) throws Error {
            string[] command = {"/usr/bin/apt-get", "--yes", "--no-remove", "-o", "Dpkg::Options::=--force-confold", "install"};
            execute ({"/usr/bin/apt-get", "update"}, true, true);
            foreach (var name in names)
                command += name;
            execute (command, true, true);
        }

        private static bool is_debian () throws Error {
            string release;
            FileUtils.get_contents ("/etc/os-release", out release);
            foreach (var line in release.split ("\n")) {
                var assignment = line.split ("=", 2);
                if (assignment.length != 2 || (assignment[0] != "ID" && assignment[0] != "ID_LIKE"))
                    continue;
                var identity = assignment[1].strip ().replace ("\"", "").replace ("'", "");
                foreach (var parent in identity.split (" ")) {
                    if (parent == "debian")
                        return true;
                }
            }
            return false;
        }

        private static bool kernel_supports (string module) throws Error {
            var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
            launcher.set_environ ({"PATH=/usr/sbin:/usr/bin:/sbin:/bin", "LANG=C.UTF-8", "LC_ALL=C.UTF-8"});
            var process = launcher.spawnv ({"/usr/sbin/modprobe", "--dry-run", "--quiet", module});
            process.wait ();
            return process.get_successful ();
        }

        private static string recovery_filesystem () throws Error {
            var root = execute ({"/usr/bin/findmnt", "--noheadings", "--output", "FSTYPE,FSROOT,UUID", "--target", "/"}, false, true);
            var home = execute ({"/usr/bin/findmnt", "--noheadings", "--output", "FSTYPE,FSROOT,UUID", "--target", "/home"}, false, true);
            var root_fields = Regex.split_simple ("\\s+", root.strip ());
            var home_fields = Regex.split_simple ("\\s+", home.strip ());
            if (root_fields.length != 3 || home_fields.length != 3 || root_fields[0] != "btrfs" || home_fields[0] != "btrfs" ||
                root_fields[1] != "/@" || home_fields[1] != "/@home" || root_fields[2] != home_fields[2])
                throw new IOError.NOT_SUPPORTED ("Timeshift requires an existing Btrfs @ root and separate @home on the same filesystem");
            return root_fields[2];
        }

        public static string execute (string[] arguments, bool report, bool require_success) throws Error {
            var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            launcher.set_environ ({"PATH=/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "USER=root", "LOGNAME=root", "LANG=C.UTF-8", "LC_ALL=C.UTF-8", "DEBIAN_FRONTEND=noninteractive"});
            var process = launcher.spawnv (arguments);
            var stream = new DataInputStream (process.get_stdout_pipe ());
            var captured = new StringBuilder ();
            var diagnostics = new StringBuilder ();
            Error? diagnostic_error = null;
            var diagnostic_reader = new Thread<void*> ("winq4-helper-stderr", () => {
                try {
                    var errors = new DataInputStream (process.get_stderr_pipe ());
                    string? line;
                    while ((line = errors.read_line ()) != null) {
                        if (report) {
                            stdout.printf ("%s\n", line);
                            stdout.flush ();
                        }
                        if (diagnostics.len < 65536)
                            diagnostics.append_len (line + "\n", (ssize_t) size_t.min ((line + "\n").length, 65536 - diagnostics.len));
                    }
                } catch (Error error) {
                    diagnostic_error = error;
                    process.force_exit ();
                }
                return null;
            });
            try {
                string? line;
                while ((line = stream.read_line ()) != null) {
                    if (report) {
                        stdout.printf ("%s\n", line);
                        stdout.flush ();
                    }
                    if (!report)
                        captured.append (line + "\n");
                    else if (captured.len < 65536)
                        captured.append_len (line + "\n", (ssize_t) size_t.min ((line + "\n").length, 65536 - captured.len));
                }
            } catch (Error error) {
                process.force_exit ();
                diagnostic_reader.join ();
                process.wait ();
                throw error;
            }
            diagnostic_reader.join ();
            process.wait ();
            if (diagnostic_error != null)
                throw diagnostic_error;
            if (require_success && !process.get_successful ()) {
                captured.truncate (size_t.min (captured.len, 65536));
                throw new IOError.FAILED ("%s failed: %s\n%s", arguments[0], captured.str.strip (), diagnostics.str.strip ());
            }
            return captured.str;
        }

        private static bool recovery_script_ready (string path) throws Error {
            var file = File.new_for_path (path);
            if (!file.query_exists ())
                return false;
            try {
                prepare_recovery_directory (file.get_parent (), false);
            } catch (Error error) {
                return false;
            }
            var information = file.query_info ("standard::type,unix::uid,unix::mode", FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            return information.get_file_type () == FileType.REGULAR && information.get_attribute_uint32 ("unix::uid") == 0 &&
                (information.get_attribute_uint32 ("unix::mode") & 07777) == 0755;
        }

        private static void prepare_recovery_directory (File directory, bool create) throws Error {
            var parent = directory.get_parent ();
            if (parent != null)
                prepare_recovery_directory (parent, create);

            var path = directory.get_path ();
            if (create && !directory.query_exists () && Posix.mkdir (path, 0755) != 0 && Posix.errno != Posix.EEXIST) {
                int error = Posix.errno;
                throw new IOError.FAILED ("Cannot create the recovery script directory %s: %s", path, Posix.strerror (error));
            }
            var information = directory.query_info ("standard::type,unix::uid,unix::mode", FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            if (information.get_file_type () != FileType.DIRECTORY || information.get_attribute_uint32 ("unix::uid") != 0 ||
                (information.get_attribute_uint32 ("unix::mode") & 0022) != 0)
                throw new IOError.PERMISSION_DENIED ("Recovery scripts require a root-owned directory without group or other write access: %s", path);
        }

        private static void replace_configuration (string path, string contents, uint mode) throws Error {
            var parent = File.new_for_path (Path.get_dirname (path));
            if (!parent.query_exists ())
                parent.make_directory_with_parents ();
            var destination = File.new_for_path (path);
            destination.replace_contents (contents.data, null, true, FileCreateFlags.REPLACE_DESTINATION, null, null);
            if (Posix.chmod (path, (Posix.mode_t) mode) != 0)
                throw new IOError.FAILED ("Cannot set permissions for %s", path);
        }
    }
}
