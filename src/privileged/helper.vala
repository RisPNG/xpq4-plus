private void write_session_response (DataOutputStream responses, bool ok, Json.Object? result = null,
                                     string? message = null) throws Error {
    var response = new Json.Object ();
    response.set_boolean_member ("ok", ok);
    if (result != null)
        response.set_object_member ("result", result);
    if (message != null)
        response.set_string_member ("error", message);
    var node = new Json.Node (Json.NodeType.OBJECT);
    node.set_object (response);
    responses.put_string (Json.to_string (node, false) + "\n");
}

private int apply_session (string[] arguments) {
    var response_fd = Posix.dup (Posix.STDOUT_FILENO);
    if (response_fd < 0) {
        stderr.printf ("Could not open the administrator response stream.\n");
        return 1;
    }
    var responses = new DataOutputStream (new UnixOutputStream (response_fd, true));
    Posix.signal (Posix.Signal.PIPE, Posix.SIG_IGN);
    bool inspecting = false;
    try {
        if (Posix.fcntl (response_fd, Posix.F_SETFD, Posix.FD_CLOEXEC) < 0 ||
            Posix.dup2 (Posix.STDERR_FILENO, Posix.STDOUT_FILENO) < 0)
            throw new IOError.FAILED ("Could not open the administrator progress stream");
        if (Posix.geteuid () != 0)
            throw new IOError.PERMISSION_DENIED ("Administrator authorization is required");
        if (arguments.length == 3)
            throw new IOError.INVALID_ARGUMENT ("Select at least one administrator operation");
        var approved = new HashTable<string, WinQ4.PrivilegedChange> (str_hash, str_equal);
        for (int index = 3; index < arguments.length; index++) {
            var entry = arguments[index];
            bool removing = entry.has_prefix ("remove:");
            var identity = removing ? entry.substring (7) : entry;
            if (!identity.validate ())
                throw new IOError.INVALID_DATA ("Invalid administrator operation ID");
            if (approved.contains (identity))
                throw new IOError.INVALID_ARGUMENT ("Duplicate administrator operation: %s", identity);
            var change = new WinQ4.PrivilegedChange (identity);
            if (removing && !change.supports_removal)
                throw new IOError.NOT_SUPPORTED ("Removal is unavailable for this option: %s", identity);
            approved.insert (identity, change);
        }
        write_session_response (responses, true);

        int next = 3;
        char[] buffer = new char[256];
        string? line;
        while ((line = stdin.gets (buffer)) != null) {
            if (!line.validate ())
                throw new IOError.INVALID_DATA ("Invalid administrator request");
            if (!line.has_suffix ("\n"))
                throw new IOError.INVALID_DATA ("Incomplete administrator request");
            var request = line.substring (0, line.length - 1).split (" ", 2);
            if (request.length != 2 || (request[0] != "inspect" && request[0] != "apply" && request[0] != "remove"))
                throw new IOError.INVALID_ARGUMENT ("Invalid administrator request");
            var change = approved.lookup (request[1]);
            if (change == null)
                throw new IOError.PERMISSION_DENIED ("This operation was not approved in this setup run: %s", request[1]);

            if (request[0] == "inspect") {
                inspecting = true;
                var result = change.inspect ();
                inspecting = false;
                write_session_response (responses, true, result);
            } else {
                bool removing = request[0] == "remove";
                var entry = removing ? "remove:" + request[1] : request[1];
                while (next < arguments.length && arguments[next] != entry)
                    next++;
                if (next == arguments.length)
                    throw new IOError.PERMISSION_DENIED ("This action was not approved or was already passed: %s", entry);
                next++;
                change.apply (removing);
                stdout.flush ();
                write_session_response (responses, true);
            }
        }
        if (stdin.error () != 0)
            throw new IOError.FAILED ("Could not read the administrator request stream");
        return 0;
    } catch (Error error) {
        stdout.flush ();
        var message = inspecting ? "The predefined system settings could not be inspected." : error.message;
        try {
            write_session_response (responses, false, null, message);
        } catch (Error stream_error) {
            stderr.printf ("%s\n", message);
        }
        return 1;
    }
}

int main (string[] arguments) {
    if (arguments.length >= 3 && arguments[1] == "--apply" && arguments[2] == "--session")
        return apply_session (arguments);
    if (arguments.length != 3) {
        stderr.printf ("Usage: winq4-helper --apply|--inspect|--plan OPTION_ID\n       winq4-helper --apply --session [remove:]OPTION_ID...\n");
        return 2;
    }
    try {
        bool read_only = arguments[1] != "--apply";
        if (arguments[1] != "--apply" && arguments[1] != "--inspect" && arguments[1] != "--plan")
            throw new IOError.INVALID_ARGUMENT ("Only --apply, --inspect and --plan are supported");
        var change = new WinQ4.PrivilegedChange (arguments[2]);
        if (read_only) {
            var node = new Json.Node (Json.NodeType.OBJECT);
            node.set_object (arguments[1] == "--plan" ? change.plan () : change.inspect ());
            stdout.printf ("%s\n", Json.to_string (node, false));
        } else {
            change.apply ();
        }
        return 0;
    } catch (Error error) {
        if (arguments[1] == "--inspect" && Posix.geteuid () == 0)
            stderr.printf ("The predefined system settings could not be inspected.\n");
        else
            stderr.printf ("%s\n", error.message);
        return 1;
    }
}
