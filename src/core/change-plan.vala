namespace WinQ4 {
    public errordomain SetupError {
        INVALID_PLAN,
        BUSY
    }

    public class PlanStep : Object {
        public Option option { get; construct; }
        public PlanAction action { get; construct; }
        public bool prerequisite { get; construct; }
        public string removal_details { get; construct; }

        public PlanStep (Option option, PlanAction action, bool prerequisite = false) {
            Object (option: option, action: action, prerequisite: prerequisite,
                removal_details: action == PlanAction.REMOVE ? option.removal_details : "");
        }

        public string title {
            owned get {
                return action == PlanAction.REMOVE
                    ? _("Remove %s").printf (option.feature_name) : option.title;
            }
        }
    }

    public class ChangePlan : Object {
        public ListStore steps { get; private set; }
        public string summary { get; private set; }
        public bool requires_admin { get; private set; }

        public ChangePlan (Catalogue catalogue) throws Error {
            steps = new ListStore (typeof (PlanStep));
            var index = new HashTable<string, Option> (str_hash, str_equal);
            var included = new GenericSet<string> (str_hash, str_equal);
            var visiting = new GenericSet<string> (str_hash, str_equal);
            uint selected_count = 0;
            uint removal_count = 0;
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                index.insert (option.id, option);
            }
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                if (option.action == PlanAction.APPLY) {
                    selected_count++;
                    include_dependencies (option, index, included, visiting);
                }
            }
            for (uint i = 0; i < catalogue.options.get_n_items (); i++) {
                var option = (Option) catalogue.options.get_item (i);
                if (option.action != PlanAction.REMOVE)
                    continue;
                if (!option.can_remove)
                    throw new SetupError.INVALID_PLAN (_("%s cannot be removed. %s"), option.feature_name, option.removal_details);
                selected_count++;
                removal_count++;
                steps.append (new PlanStep (option, PlanAction.REMOVE));
                requires_admin = requires_admin || option.requires_admin;
            }
            if (selected_count == 0)
                throw new SetupError.INVALID_PLAN (_("Choose at least one change before reviewing."));
            if (steps.get_n_items () == 0)
                throw new SetupError.INVALID_PLAN (_("The chosen options already match their desired state."));
            summary = ngettext ("%u chosen option", "%u chosen options", selected_count).printf (selected_count) + ". " +
                ngettext ("%u change including prerequisites.", "%u changes including prerequisites.", steps.get_n_items ()).printf (steps.get_n_items ());
            if (removal_count > 0)
                summary += " " + ngettext ("%u removal.", "%u removals.", removal_count).printf (removal_count);
        }

        private void include_dependencies (Option option, HashTable<string, Option> index,
                                           GenericSet<string> included, GenericSet<string> visiting) throws Error {
            if (included.contains (option.id))
                return;
            if (visiting.contains (option.id))
                throw new SetupError.INVALID_PLAN ("The catalogue contains a dependency cycle at %s.", option.title);
            visiting.add (option.id);
            foreach (var dependency in option.dependencies) {
                var prerequisite = index.lookup (dependency);
                if (prerequisite == null)
                    throw new SetupError.INVALID_PLAN ("%s requires the missing option %s.", option.title, dependency);
                if (prerequisite.action == PlanAction.REMOVE)
                    throw new SetupError.INVALID_PLAN (_("%s requires %s, which is queued for removal."), option.title, prerequisite.feature_name);
                include_dependencies (prerequisite, index, included, visiting);
            }
            visiting.remove (option.id);
            if (option.state == OptionState.UNAVAILABLE && !option.blocked_by_dependencies)
                throw new SetupError.INVALID_PLAN ("%s is unavailable: %s", option.title, option.current);
            included.add (option.id);
            if (option.state != OptionState.MATCHING) {
                steps.append (new PlanStep (option, PlanAction.APPLY, option.action == PlanAction.KEEP));
                requires_admin = requires_admin || option.requires_admin;
            }
        }
    }
}
