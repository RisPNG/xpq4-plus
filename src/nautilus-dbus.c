#include <gio/gio.h>

typedef struct {
    GApplication *application;
    GDBusConnection *connection;
    GDBusMessage *reply;
    GVariant *arguments;
} OpenRequest;

static gboolean open_request(gpointer data)
{
    OpenRequest *request = data;
    g_action_group_activate_action(G_ACTION_GROUP(request->application), "winq4-open-request", request->arguments);
    if (request->reply)
        g_dbus_connection_send_message(request->connection, request->reply, G_DBUS_SEND_MESSAGE_FLAGS_NONE, NULL, NULL);

    g_clear_object(&request->reply);
    g_object_unref(request->application);
    g_object_unref(request->connection);
    g_variant_unref(request->arguments);
    g_free(request);
    return G_SOURCE_REMOVE;
}

static GDBusMessage *filter_open(GDBusConnection *connection, GDBusMessage *message,
                                gboolean incoming, gpointer application)
{
    if (!incoming || g_dbus_message_get_message_type(message) != G_DBUS_MESSAGE_TYPE_METHOD_CALL)
        return message;

    GVariant *body = g_dbus_message_get_body(message);
    if (!body)
        return message;

    const char *path = g_dbus_message_get_path(message);
    const char *interface = g_dbus_message_get_interface(message);
    const char *member = g_dbus_message_get_member(message);
    g_autoptr(GVariant) uris = NULL;
    g_autoptr(GVariant) platform = NULL;
    const char *startup_id = "";
    gboolean reveal = FALSE;
    gboolean command_line = FALSE;

    if (g_strcmp0(path, "/org/freedesktop/FileManager1") == 0 &&
        g_strcmp0(interface, "org.freedesktop.FileManager1") == 0 &&
        (g_strcmp0(member, "ShowItems") == 0 || g_strcmp0(member, "ShowFolders") == 0) &&
        g_variant_is_of_type(body, G_VARIANT_TYPE("(ass)"))) {
        reveal = g_strcmp0(member, "ShowItems") == 0;
        g_variant_get(body, "(@as&s)", &uris, &startup_id);
    } else if (g_strcmp0(path, "/org/gnome/Nautilus") == 0 && g_strcmp0(member, "Open") == 0) {
        if (g_strcmp0(interface, "org.freedesktop.Application") == 0 &&
            g_variant_is_of_type(body, G_VARIANT_TYPE("(asa{sv})"))) {
            g_variant_get(body, "(@as@a{sv})", &uris, &platform);
        } else if (g_strcmp0(interface, "org.gtk.Application") == 0 &&
                   g_variant_is_of_type(body, G_VARIANT_TYPE("(assa{sv})"))) {
            const char *hint;
            g_variant_get(body, "(@as&s@a{sv})", &uris, &hint, &platform);
            if (*hint)
                return message;
        } else {
            return message;
        }
    } else if (g_strcmp0(path, "/org/gnome/Nautilus") == 0 &&
               g_strcmp0(interface, "org.gtk.Application") == 0 &&
               g_strcmp0(member, "CommandLine") == 0 &&
               g_variant_is_of_type(body, G_VARIANT_TYPE("(oaaya{sv})"))) {
        platform = g_variant_get_child_value(body, 2);
        g_autoptr(GVariant) options = g_variant_lookup_value(platform, "options", G_VARIANT_TYPE_VARDICT);
        if (!options || g_variant_lookup(options, "new-window", "b", NULL) ||
            g_variant_lookup(options, "quit", "b", NULL) || g_variant_lookup(options, "version", "b", NULL))
            return message;

        g_autoptr(GVariant) files = g_variant_lookup_value(options, "", G_VARIANT_TYPE_STRING_ARRAY);
        if (!files || !g_variant_n_children(files))
            return message;

        const char *cwd = NULL;
        g_variant_lookup(options, "cwd", "&s", &cwd);
        GVariantBuilder builder;
        g_variant_builder_init(&builder, G_VARIANT_TYPE_STRING_ARRAY);
        GVariantIter iter;
        const char *argument;
        g_variant_iter_init(&iter, files);
        while (g_variant_iter_next(&iter, "&s", &argument)) {
            g_autoptr(GFile) location = cwd ? g_file_new_for_commandline_arg_and_cwd(argument, cwd)
                                            : g_file_new_for_commandline_arg(argument);
            if (g_file_has_uri_scheme(location, "x-nautilus-search")) {
                g_variant_builder_clear(&builder);
                return message;
            }
            g_autofree char *uri = g_file_get_uri(location);
            g_variant_builder_add(&builder, "s", uri);
        }
        uris = g_variant_ref_sink(g_variant_builder_end(&builder));
        g_variant_lookup(options, "select", "b", &reveal);
        command_line = TRUE;
    } else {
        return message;
    }
    if (platform && !g_variant_lookup(platform, "activation-token", "&s", &startup_id) &&
        !g_variant_lookup(platform, "desktop-startup-id", "&s", &startup_id))
        startup_id = "";

    OpenRequest *request = g_new0(OpenRequest, 1);
    request->application = g_object_ref(application);
    request->connection = g_object_ref(connection);
    if (!(g_dbus_message_get_flags(message) & G_DBUS_MESSAGE_FLAGS_NO_REPLY_EXPECTED)) {
        request->reply = g_dbus_message_new_method_reply(message);
        if (command_line)
            g_dbus_message_set_body(request->reply, g_variant_new("(i)", 0));
    }
    request->arguments = g_variant_ref_sink(g_variant_new("(@asbs)", g_steal_pointer(&uris), reveal, startup_id));
    g_object_unref(message);

    // GDBus filters run on a worker thread. Dispatch Python and GTK work on the application loop.
    g_idle_add(open_request, request);
    return NULL;
}

guint winq4_nautilus_add_open_filter(GApplication *application)
{
    GDBusConnection *connection = g_application_get_dbus_connection(application);
    return connection ? g_dbus_connection_add_filter(connection, filter_open, application, NULL) : 0;
}
