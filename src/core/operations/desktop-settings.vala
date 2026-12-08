namespace WinQ4 {
    public class SettingsOperation : Operation {
        private Json.Object specification;

        public SettingsOperation (Json.Object specification) {
            this.specification = specification;
        }

        public override bool supports_removal {
            get { return specification.get_boolean_member_with_default ("reversible", false); }
        }

        public Settings open_settings (Json.Object entry) throws Error {
            var schema_id = entry.get_string_member ("schema");
            SettingsSchemaSource? source = null;
            var data_directories = Environment.get_system_data_dirs ();
            for (int index = data_directories.length - 1; index >= 0; index--) {
                var directory = Path.build_filename (data_directories[index], "glib-2.0", "schemas");
                if (FileUtils.test (Path.build_filename (directory, "gschemas.compiled"), FileTest.EXISTS))
                    source = new SettingsSchemaSource.from_directory (directory, source, false);
            }
            var user_directory = Path.build_filename (Environment.get_user_data_dir (), "glib-2.0", "schemas");
            if (FileUtils.test (Path.build_filename (user_directory, "gschemas.compiled"), FileTest.EXISTS))
                source = new SettingsSchemaSource.from_directory (user_directory, source, false);
            var extra_path = Environment.get_variable ("GSETTINGS_SCHEMA_DIR");
            if (extra_path != null) {
                var extra_directories = extra_path.split (Path.SEARCHPATH_SEPARATOR_S);
                for (int index = extra_directories.length - 1; index >= 0; index--) {
                    if (FileUtils.test (Path.build_filename (extra_directories[index], "gschemas.compiled"), FileTest.EXISTS))
                        source = new SettingsSchemaSource.from_directory (extra_directories[index], source, false);
                }
            }
            SettingsSchema? schema = source == null ? null : source.lookup (schema_id, true);
            if (schema == null)
                throw new IOError.NOT_FOUND ("The settings schema %s is not installed.", schema_id);
            var key = entry.get_string_member ("key");
            if (!schema.has_key (key))
                throw new IOError.NOT_SUPPORTED ("This version of %s does not provide %s.", schema_id, key);
            var schema_key = schema.get_key (key);
            var desired = Variant.parse (schema_key.get_value_type (), entry.get_string_member ("value"));
            if (!schema_key.range_check (desired))
                throw new IOError.NOT_SUPPORTED ("This version of %s does not accept the requested value of %s.", schema_id, key);
            if (supports_removal) {
                var reverted = Variant.parse (schema_key.get_value_type (), entry.get_string_member ("revert"));
                if (!schema_key.range_check (reverted))
                    throw new IOError.NOT_SUPPORTED ("This version of %s does not accept the revert value of %s.", schema_id, key);
            }
            return new Settings.full (schema, null, null);
        }

        public override async Assessment inspect (Cancellable? cancellable) throws Error {
            uint matches = 0;
            uint reverted = 0;
            bool can_revert = supports_removal;
            string[] observed = {};
            var entries = specification.get_array_member ("settings");
            try {
                foreach (var node in entries.get_elements ()) {
                    if (cancellable != null)
                        cancellable.set_error_if_cancelled ();
                    var entry = node.get_object ();
                    var settings = open_settings (entry);
                    var key = entry.get_string_member ("key");
                    var existing = settings.get_value (key);
                    var desired = Variant.parse (existing.get_type (), entry.get_string_member ("value"));
                    if (existing.equal (desired))
                        matches++;
                    else if (!settings.is_writable (key))
                        return new Assessment (OptionState.UNAVAILABLE, "The administrator has locked %s.".printf (key));
                    if (supports_removal) {
                        var opposite = Variant.parse (existing.get_type (), entry.get_string_member ("revert"));
                        if (existing.equal (opposite))
                            reverted++;
                        else if (!settings.is_writable (key))
                            can_revert = false;
                    }
                    observed += "%s = %s".printf (key, existing.print (false));
                }
            } catch (IOError.NOT_FOUND error) {
                return new Assessment (OptionState.UNAVAILABLE, error.message, "", true);
            }
            var removal = !supports_removal ? RemovalState.BLOCKED : reverted == entries.get_length () ?
                RemovalState.ABSENT : can_revert ? RemovalState.AVAILABLE : RemovalState.BLOCKED;
            return new Assessment (matches == entries.get_length () ? OptionState.MATCHING :
                matches == 0 ? OptionState.DIFFERENT : OptionState.PARTIAL,
                "%u of %u settings match".printf (matches, entries.get_length ()), string.joinv ("\n", observed),
                false, removal, specification.get_string_member_with_default ("revert_details", ""));
        }

        public override async void apply (Cancellable? cancellable) throws Error {
            apply_settings ("value", cancellable);
        }

        public override async void remove (Cancellable? cancellable) throws Error {
            if (!supports_removal) {
                yield base.remove (cancellable);
                return;
            }
            apply_settings ("revert", cancellable);
        }

        private void apply_settings (string target, Cancellable? cancellable) throws Error {
            foreach (var node in specification.get_array_member ("settings").get_elements ()) {
                if (cancellable != null)
                    cancellable.set_error_if_cancelled ();
                var entry = node.get_object ();
                var settings = open_settings (entry);
                var key = entry.get_string_member ("key");
                var existing = settings.get_value (key);
                var desired = Variant.parse (existing.get_type (), entry.get_string_member (target));
                if (!existing.equal (desired) && !settings.set_value (key, desired))
                    throw new IOError.FAILED ("Could not update %s.", key);
            }
            Settings.sync ();
        }
    }
}
