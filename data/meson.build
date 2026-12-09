install_data('com.rispeng.WinQ4.desktop', install_dir: get_option('datadir') / 'applications')
install_data('com.rispeng.WinQ4.metainfo.xml', install_dir: get_option('datadir') / 'metainfo')
install_data('com.rispeng.WinQ4.gschema.xml', install_dir: get_option('datadir') / 'glib-2.0' / 'schemas')
gnome.compile_schemas(depend_files: files('com.rispeng.WinQ4.gschema.xml'))
configure_file(input: 'com.rispeng.WinQ4.policy.in', output: 'com.rispeng.WinQ4.policy',
  configuration: configuration, install: true,
  install_dir: get_option('datadir') / 'polkit-1' / 'actions')
install_data('helpers/apt-pre-snapshot', 'helpers/recovery-start',
  'helpers/winq4-nautilus', 'helpers/winq4-nautilus-action', 'helpers/trinity-shortcut-helper',
  'helpers/winq4-video-screensaver',
  install_dir: get_option('libexecdir') / 'winq4', install_mode: 'rwxr-xr-x')
install_data('winq4_start_panelapplet.desktop', install_dir: get_option('libexecdir') / 'winq4')
install_subdir('recovery', install_dir: get_option('datadir') / 'winq4')
install_subdir('icons/hicolor', install_dir: get_option('datadir') / 'icons')
gnome.post_install(glib_compile_schemas: true, gtk_update_icon_cache: true, update_desktop_database: true)
