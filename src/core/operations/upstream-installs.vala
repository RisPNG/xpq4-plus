namespace WinQ4 {
    public class UpstreamOperation : Operation {
        private string identity;
        private string upstream;
        private Json.Object manifest;
        private ConfigurationOperation? installation_files;
        private TrinitySuperMenuOperation? super_menu;

        public UpstreamOperation (string identity, Json.Object specification) throws Error {
            this.identity = identity;
            upstream = specification.get_string_member ("upstream");
            if (upstream == "moonlight")
                super_menu = new TrinitySuperMenuOperation ();
            var bytes = resources_lookup_data ("/com/rispeng/WinQ4/upstreams.json", ResourceLookupFlags.NONE);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            manifest = parser.get_root ().get_object ();
            if (specification.has_member ("files")) {
                installation_files = new ConfigurationOperation (identity, specification);
                Signal.connect_object (installation_files, "output", (Callback) relay_output, this, ConnectFlags.SWAPPED);
            }
        }

        private static void relay_output (UpstreamOperation operation, string text) {
            operation.output (text);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            var installation = yield inspect_installation (cancellable);
            if (installation.state != OptionState.MATCHING)
                return installation;
            var files = installation_files == null ? new Assessment (OptionState.MATCHING, "") :
                yield installation_files.inspect (cancellable);
            if (files.state == OptionState.UNAVAILABLE)
                return files;
            if (files.state == OptionState.MATCHING && super_menu != null && (yield super_menu.managed_helper_needs_update (cancellable)))
                return new Assessment (OptionState.PARTIAL, "Moonlight is installed; the XPQ4+ Super key helper needs updating for streaming.");
            return new Assessment (files.state == OptionState.MATCHING ? OptionState.MATCHING : OptionState.PARTIAL,
                files.state == OptionState.MATCHING ? installation.current : "Installed; account files need updating.", files.details);
        }

        private async Assessment inspect_installation (Cancellable? cancellable) throws Error {
            if (upstream == "fetch" && Environment.find_program_in_path ("fastfetch") == null)
                return new Assessment (OptionState.UNAVAILABLE, "Fetch requires Fastfetch to load distribution logos.",
                    "The prerequisite will be included in Review.", true);
            var home = Environment.get_home_dir ();
            var data = Environment.get_user_data_dir ();
            var config = Environment.get_user_config_dir ();
            string? installed_path = null;
            string? program = null;
            switch (upstream) {
                case "blesh":
                    if (FileUtils.test ("/usr/share/blesh/ble.sh", FileTest.EXISTS))
                        return new Assessment (OptionState.MATCHING, "ble.sh is installed system-wide.");
                    installed_path = Path.build_filename (data, "blesh", "ble.sh");
                    break;
                case "modernz": case "thumbfast":
                    installed_path = Path.build_filename (config, "mpv", "scripts", upstream + ".lua");
                    break;
                case "monaspace-krypton": case "atkinson-next":
                    if (Environment.find_program_in_path ("fc-list") == null)
                        return new Assessment (OptionState.UNAVAILABLE, "Fontconfig is required to verify the installed font family.");
                    var family = manifest.get_object_member ("artifacts").get_object_member (upstream).get_string_member ("font_family");
                    var listing = new Subprocess.newv ({ "fc-list", "--quiet", family }, SubprocessFlags.NONE);
                    yield listing.wait_async (cancellable);
                    if (listing.get_successful ())
                        return new Assessment (OptionState.MATCHING, "%s is available.".printf (family));
                    break;
                case "qview": case "moonlight":
                    installed_path = Path.build_filename (home, "AppImages", upstream + ".appimage");
                    if (upstream == "qview" && FileUtils.test (installed_path, FileTest.IS_EXECUTABLE) &&
                        !FileUtils.test (Path.build_filename (data, "applications", "qview.desktop"), FileTest.IS_REGULAR))
                        return new Assessment (OptionState.PARTIAL, "qView is installed; its desktop entry is missing.");
                    break;
                case "openmouse-desktop":
                    installed_path = Path.build_filename (data, "openmouse-desktop", "openmouse-desktop");
                    if (FileUtils.test (installed_path, FileTest.IS_EXECUTABLE) &&
                        (!FileUtils.test (Path.build_filename (home, ".local", "bin", "openmouse-desktop"), FileTest.IS_EXECUTABLE) ||
                         !FileUtils.test (Path.build_filename (data, "applications", "app.openmouse.desktop.desktop"), FileTest.IS_REGULAR)))
                        return new Assessment (OptionState.PARTIAL, "OpenMouse Desktop is installed; its command or desktop entry is missing.");
                    break;
                case "nautilus-actions":
                    string[] extension_directories = { data, "/usr/share", "/usr/local/share" };
                    foreach (var directory in Environment.get_system_data_dirs ())
                        extension_directories += directory;
                    foreach (var directory in extension_directories) {
                        var extensions = Path.build_filename (directory, "nautilus-python", "extensions");
                        if (FileUtils.test (Path.build_filename (extensions, "actions-for-nautilus.py"), FileTest.IS_REGULAR) &&
                            FileUtils.test (Path.build_filename (extensions, "actions-for-nautilus", "actions_for_nautilus.py"), FileTest.IS_REGULAR))
                            return new Assessment (OptionState.MATCHING, "Actions for Nautilus is installed.");
                    }
                    break;
                case "homebrew":
                    installed_path = "/home/linuxbrew/.linuxbrew/bin/brew";
                    if (FileUtils.test (installed_path, FileTest.IS_EXECUTABLE)) {
                        var gcc = yield run_process ({ installed_path, "list", "--formula", "gcc" }, cancellable, false);
                        return new Assessment (gcc.strip () != "" ? OptionState.MATCHING : OptionState.PARTIAL,
                            gcc.strip () != "" ? "Homebrew and GCC are installed." : "Homebrew is installed; GCC is missing.");
                    }
                    if (!FileUtils.test (Config.HELPER_PATH, FileTest.IS_EXECUTABLE))
                        return new Assessment (OptionState.UNAVAILABLE, "Install XPQ4+'s administrator helper to prepare Homebrew's standard prefix.");
                    break;
                case "rustup":
                    program = "rustup";
                    installed_path = Path.build_filename (home, ".cargo", "bin", "rustup");
                    break;
                case "starship": case "mise": case "easyvenv": case "fetch":
                    program = upstream;
                    break;
                default:
                    return new Assessment (OptionState.UNAVAILABLE, "This upstream installer is not supported.");
            }
            bool executable_install = program != null || upstream == "qview" || upstream == "moonlight" || upstream == "openmouse-desktop";
            bool installed = (installed_path != null && FileUtils.test (installed_path, executable_install ? FileTest.IS_EXECUTABLE : FileTest.EXISTS)) ||
                (program != null && account_program_available (program));
            if (upstream == "modernz")
                installed = installed && FileUtils.test (Path.build_filename (config, "mpv", "fonts", "modernz-icons.ttf"), FileTest.EXISTS);
            if (installed)
                return new Assessment (OptionState.MATCHING, "Already installed.");
            if (executable_install && upstream != "fetch") {
                var architecture = (yield run_process ({ "uname", "-m" }, cancellable)).strip ();
                if (architecture != "x86_64")
                    return new Assessment (OptionState.UNAVAILABLE, "This verified binary release supports x86-64 systems.");
            }
            if (Environment.find_program_in_path ("curl") == null || Environment.find_program_in_path ("tar") == null)
                return new Assessment (OptionState.PARTIAL, "Installation tools must be installed first.", "The prerequisite will be included in Review.", true);
            return new Assessment (OptionState.DIFFERENT, "Not installed.",
                "Downloads an official upstream artifact and checks its SHA-256 before installation. Existing installations are preserved.");
        }

        private void register_qview (string appimage) throws Error {
            var data = Environment.get_user_data_dir ();
            var launchers = Path.build_filename (data, "applications");
            DirUtils.create_with_parents (launchers, 0755);
            var launcher = new KeyFile ();
            launcher.set_string ("Desktop Entry", "Type", "Application");
            launcher.set_string ("Desktop Entry", "Name", "qView");
            launcher.set_string ("Desktop Entry", "Exec", "\"" + appimage.replace ("%", "%%").replace ("\\", "\\\\").replace ("\"", "\\\"").replace ("$", "\\$").replace ("`", "\\`") + "\" %F");
            launcher.set_string ("Desktop Entry", "Categories", "Graphics;Viewer;");
            launcher.set_string ("Desktop Entry", "MimeType", "image/bmp;image/x-win-bitmap;image/gif;image/icns;image/x-icon;image/jpeg;image/jpg;image/x-portable-bitmap;image/x-portable-graymap;image/png;image/x-portable-pixmap;image/svg+xml;image/tiff;image/vnd.wap.wbmp;image/webp;image/x-xbitmap;image/x-xpixmap;application/x-navi-animation;image/apng;image/avif;image/avif-sequence;image/x-sgi-bw;image/aces;image/x-exr;image/vnd.radiance;image/heic;image/heif;image/jxl;application/x-krita;image/openraster;image/vnd.zbrush.pcx;image/x-pcx;image/x-pic;image/vnd.adobe.photoshop;application/x-photoshop;application/photoshop;application/psd;image/psd;image/x-sun-raster;image/x-rgb;image/x-sgi-rgba;image/sgi;image/x-tga;image/x-xcf;");
            FileUtils.set_contents (Path.build_filename (launchers, "qview.desktop"), launcher.to_data ());
        }

        private async void download_verified (string url, string destination, string sha256, Cancellable? cancellable) throws Error {
            yield run_process ({ "curl", "--fail", "--location", "--proto", "=https", "--tlsv1.2",
                "--output", destination, url }, cancellable);
            var checksum = new Checksum (ChecksumType.SHA256);
            var stream = yield File.new_for_path (destination).read_async (Priority.DEFAULT, cancellable);
            while (true) {
                var block = yield stream.read_bytes_async (1024 * 1024, Priority.DEFAULT, cancellable);
                if (block.get_size () == 0)
                    break;
                checksum.update (block.get_data (), block.get_size ());
            }
            yield stream.close_async (Priority.DEFAULT, cancellable);
            if (checksum.get_string () != sha256)
                throw new IOError.INVALID_DATA ("The downloaded release does not match its recorded SHA-256.");
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            var data = Environment.get_user_data_dir ();
            var config = Environment.get_user_config_dir ();
            var installation = yield inspect_installation (cancellable);
            if (installation.state == OptionState.UNAVAILABLE)
                throw new IOError.NOT_SUPPORTED (installation.current);
            if (super_menu != null && (yield super_menu.managed_helper_needs_update (cancellable)))
                yield super_menu.apply (cancellable);
            bool repair_qview_launcher = upstream == "qview" && installation.state == OptionState.PARTIAL && !installation.dependency_blocked;
            if (repair_qview_launcher)
                register_qview (Path.build_filename (Environment.get_home_dir (), "AppImages", "qview.appimage"));
            if (installation.state == OptionState.MATCHING || repair_qview_launcher) {
                if (installation_files != null && (yield installation_files.inspect (cancellable)).state != OptionState.MATCHING)
                    yield installation_files.apply (cancellable);
                return;
            }
            var artifact = manifest.get_object_member ("artifacts").get_object_member (upstream);
            var workspace = DirUtils.make_tmp ("winq4-install-XXXXXX");
            var archive = Path.build_filename (workspace, upstream == "rustup" ? "rustup-init" : "release");
            var source = Path.build_filename (workspace, "source");
            var home = Environment.get_home_dir ();
            var bin = Path.build_filename (home, ".local", "bin");
            string? font_stage = null;
            try {
                output ("Downloading the verified upstream release %s...".printf (artifact.get_string_member ("version")));
                var format = artifact.get_string_member ("format");
                var url = artifact.get_string_member ("url");
                if (format == "files") {
                    var files = artifact.get_object_member ("files");
                    foreach (var path in files.get_members ()) {
                        var destination = Path.build_filename (source, path);
                        DirUtils.create_with_parents (Path.get_dirname (destination), 0700);
                        yield download_verified (url + Uri.escape_string (path, "/", false), destination, files.get_string_member (path), cancellable);
                    }
                } else {
                    yield download_verified (url, archive, artifact.get_string_member ("sha256"), cancellable);
                }
                output ("Download verified.");
                DirUtils.create_with_parents (source, 0700);
                if (format == "tar-source" || format == "tar-prebuilt")
                    yield run_process ({ "tar", "--extract", "--file", archive, "--directory", source, "--strip-components=1" }, cancellable);
                else if (format == "tar-binary")
                    yield run_process ({ "tar", "--extract", "--file", archive, "--directory", source }, cancellable);
                else if (format == "zip")
                    yield run_process ({ "unzip", "-q", archive, "-d", source }, cancellable);

                switch (upstream) {
                    case "monaspace-krypton": case "atkinson-next":
                        var fonts = Path.build_filename (data, "fonts", "winq4");
                        DirUtils.create_with_parents (fonts, 0755);
                        font_stage = DirUtils.mkdtemp (Path.build_filename (fonts, ".winq4-XXXXXX"));
                        if (font_stage == null)
                            throw new IOError.FAILED ("Could not stage the font installation.");
                        yield run_process ({ "cp", "-a", "--", Path.build_filename (source, artifact.get_string_member ("font_directory")) + "/.",
                            font_stage }, cancellable);
                        var license = artifact.get_string_member ("font_license");
                        yield File.new_for_path (Path.build_filename (source, license)).copy_async (
                            File.new_for_path (Path.build_filename (font_stage, license)), FileCopyFlags.NONE, Priority.DEFAULT, cancellable, null);
                        try {
                            File.new_for_path (font_stage).move (File.new_for_path (Path.build_filename (fonts, upstream)),
                                FileCopyFlags.NO_FALLBACK_FOR_MOVE, cancellable);
                        } catch (IOError.EXISTS error) {
                            output ("Retained the existing XPQ4+ font directory.");
                        }
                        yield run_process ({ "fc-cache", fonts }, cancellable);
                        break;
                    case "blesh":
                        var blesh = Path.build_filename (data, "blesh");
                        DirUtils.create_with_parents (blesh, 0755);
                        yield run_process ({ "cp", "-a", source + "/.", blesh }, cancellable);
                        break;
                    case "starship": case "easyvenv": case "mise":
                        DirUtils.create_with_parents (bin, 0755);
                        var executable = upstream == "mise" ? Path.build_filename (source, "mise", "bin", "mise") : Path.build_filename (source, upstream);
                        var target = Path.build_filename (bin, upstream);
                        yield File.new_for_path (executable).copy_async (File.new_for_path (target), FileCopyFlags.OVERWRITE, Priority.DEFAULT, cancellable, null);
                        File.new_for_path (target).set_attribute_uint32 (FileAttribute.UNIX_MODE, 0755, FileQueryInfoFlags.NONE);
                        break;
                    case "qview": case "moonlight":
                        var appimages = Path.build_filename (home, "AppImages");
                        DirUtils.create_with_parents (appimages, 0755);
                        var appimage = Path.build_filename (appimages, upstream + ".appimage");
                        yield File.new_for_path (archive).copy_async (File.new_for_path (appimage), FileCopyFlags.OVERWRITE, Priority.DEFAULT, cancellable, null);
                        File.new_for_path (appimage).set_attribute_uint32 (FileAttribute.UNIX_MODE, 0755, FileQueryInfoFlags.NONE);
                        if (upstream == "qview")
                            register_qview (appimage);
                        break;
                    case "openmouse-desktop":
                        if (DirUtils.create_with_parents (data, 0755) != 0 || DirUtils.create_with_parents (bin, 0755) != 0 ||
                            Posix.access (data, Posix.W_OK) != 0 || Posix.access (Path.get_dirname (bin), Posix.W_OK) != 0 ||
                            Posix.access (bin, Posix.W_OK) != 0)
                            throw new IOError.PERMISSION_DENIED ("OpenMouse Desktop requires writable data and command directories in your account.");
                        yield run_process ({ "/usr/bin/bash", archive, "--tag", artifact.get_string_member ("version"),
                            "--yes", "--no-deps", "--no-udev", "--autostart" }, cancellable);
                        break;
                    case "modernz": case "thumbfast":
                        var mpv = Path.build_filename (config, "mpv");
                        var scripts = Path.build_filename (mpv, "scripts");
                        DirUtils.create_with_parents (scripts, 0755);
                        var script = Path.build_filename (scripts, upstream + ".lua");
                        if (!FileUtils.test (script, FileTest.EXISTS))
                            yield File.new_for_path (Path.build_filename (source, upstream + ".lua")).copy_async (
                                File.new_for_path (script), FileCopyFlags.NONE, Priority.DEFAULT, cancellable, null);
                        if (upstream == "modernz") {
                            var fonts = Path.build_filename (mpv, "fonts");
                            DirUtils.create_with_parents (fonts, 0755);
                            var font = Path.build_filename (fonts, "modernz-icons.ttf");
                            if (!FileUtils.test (font, FileTest.EXISTS))
                                yield File.new_for_path (Path.build_filename (source, "modernz-icons.ttf")).copy_async (
                                    File.new_for_path (font), FileCopyFlags.NONE, Priority.DEFAULT, cancellable, null);
                        }
                        break;
                    case "fetch":
                        yield run_process ({ "make", "-C", source, "-j2" }, cancellable);
                        yield run_process ({ "make", "-C", source, "PREFIX=" + Path.build_filename (home, ".local"), "install" }, cancellable);
                        break;
                    case "nautilus-actions":
                        var extensions = File.new_for_path (Path.build_filename (data, "nautilus-python", "extensions"));
                        if (!extensions.query_exists (cancellable))
                            extensions.make_directory_with_parents (cancellable);
                        yield run_process ({ "cp", "-a", "--", Path.build_filename (source, "extensions", "actions-for-nautilus"),
                            extensions.get_path () }, cancellable);
                        yield File.new_for_path (Path.build_filename (source, "extensions", "actions-for-nautilus.py")).copy_async (
                            extensions.get_child ("actions-for-nautilus.py"), FileCopyFlags.OVERWRITE, Priority.DEFAULT, cancellable, null);
                        output ("Restart Files to load Actions for Nautilus.");
                        break;
                    case "rustup":
                        File.new_for_path (archive).set_attribute_uint32 (FileAttribute.UNIX_MODE, 0755, FileQueryInfoFlags.NONE);
                        yield run_process ({ archive, "--yes", "--no-modify-path", "--profile", "minimal" }, cancellable);
                        break;
                    case "homebrew":
                        yield run_administrator ("apply", identity, null);
                        var prefix = "/home/linuxbrew/.linuxbrew";
                        var brew = Path.build_filename (prefix, "bin", "brew");
                        if (!FileUtils.test (brew, FileTest.IS_EXECUTABLE)) {
                            DirUtils.create_with_parents (Path.build_filename (prefix, "bin"), 0755);
                            var repository = Path.build_filename (prefix, "Homebrew");
                            var checkout = Path.build_filename (workspace, "Homebrew");
                            if (!FileUtils.test (repository, FileTest.IS_DIR)) {
                                yield run_process ({ "git", "clone", "--depth=1", "--branch", artifact.get_string_member ("version"),
                                    "https://github.com/Homebrew/brew.git", checkout }, cancellable);
                            } else {
                                checkout = repository;
                            }
                            var revision = (yield run_process ({ "git", "-C", checkout, "rev-parse", "HEAD" }, cancellable)).strip ();
                            if (revision != artifact.get_string_member ("commit"))
                                throw new IOError.INVALID_DATA ("The Homebrew checkout does not match its recorded commit.");
                            if (checkout != repository)
                                yield run_process ({ "mv", "--", checkout, repository }, cancellable);
                            File.new_for_path (brew).make_symbolic_link ("../Homebrew/bin/brew");
                        }
                        yield run_process ({ brew, "install", "gcc" }, null);
                        break;
                }
                if (installation_files != null)
                    yield installation_files.apply (cancellable);
            } finally {
                try {
                    string[] paths = { "rm", "-rf", "--", workspace };
                    if (font_stage != null)
                        paths += font_stage;
                    var cleanup = new Subprocess.newv (paths, SubprocessFlags.NONE);
                    cleanup.wait ();
                } catch (Error error) {
                    warning ("Could not remove installation staging %s: %s", workspace, error.message);
                }
            }
        }
    }
}
