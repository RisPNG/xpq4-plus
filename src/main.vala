int main (string[] arguments) {
    Intl.setlocale (LocaleCategory.ALL, "");
    Intl.bindtextdomain ("winq4", WinQ4.Config.LOCALE_DIR);
    Intl.bind_textdomain_codeset ("winq4", "UTF-8");
    Intl.textdomain ("winq4");
    return new WinQ4.Application ().run (arguments);
}
