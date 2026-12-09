config_source = configure_file(input: 'config.vala.in', output: 'config.vala', configuration: configuration)
nautilus_dbus = shared_module('winq4-nautilus-dbus-module', 'nautilus-dbus.c', name_prefix: '',
  dependencies: [dependency('gio-2.0')])
nautilus_dbus_payload = custom_target('Nautilus D-Bus module payload',
  input: nautilus_dbus, output: 'winq4-nautilus-dbus.so',
  command: [find_program('cp'), '@INPUT@', '@OUTPUT@'])

status_notifier_menu = dependency('dbusmenu-gtk3-0.4')
status_notifier_includes = status_notifier_menu.get_variable(pkgconfig: 'includedir')
status_notifier_host = executable('winq4-status-notifier-host', files(
  'vendor/snixembed/main.vala', 'vendor/snixembed/proxyicon.vala', 'vendor/snixembed/proxyserver.vala',
  'vendor/snixembed/statusnotifieritem.vala', 'vendor/snixembed/statusnotifierwatcher.vala',
  'vendor/snixembed/version.vala'),
  include_directories: include_directories(status_notifier_includes / 'libdbusmenu-glib-0.4',
    status_notifier_includes / 'libdbusmenu-gtk3-0.4', is_system: true),
  dependencies: [dependency('gtk+-3.0'), dependency('gio-2.0'), meson.get_compiler('c').find_library('dbusmenu-gtk3')],
  vala_args: ['--pkg', 'Dbusmenu-0.4', '--pkg', 'DbusmenuGtk3-0.4'])
status_notifier_payload = custom_target('StatusNotifierItem host binary',
  input: status_notifier_host, output: 'winq4-status-notifier-host.bin',
  command: [find_program('cp'), '@INPUT@', '@OUTPUT@'])
core_resources = gnome.compile_resources('winq4-core-resources', files('winq4-core.gresource.xml'),
  source_dir: [meson.current_source_dir(), meson.current_build_dir()],
  dependencies: [nautilus_dbus_payload, status_notifier_payload], c_name: 'winq4_core', export: true)

core_sources = files(
  'core/option.vala', 'core/catalogue.vala', 'core/change-plan.vala', 'core/setup-session.vala',
  'core/operations/desktop-settings.vala', 'core/operations/configuration-files.vala',
  'core/operations/menu-entries.vala', 'core/operations/trinity-desktop-layout.vala',
  'core/operations/packages.vala', 'core/operations/upstream-installs.vala',
  'core/operations/trinity-desktop.vala', 'core/operations/trinity-theme.vala',
  'core/operations/trinity-window-drag.vala', 'core/operations/trinity-window-placement.vala')
core_library = static_library('winq4-core', core_sources, config_source,
  dependencies: common_dependencies, vala_args: ['--pkg=posix'],
  vala_header: 'winq4-core.h', vala_vapi: 'winq4-core.vapi', install: false)
core_dependency = declare_dependency(link_with: core_library, dependencies: common_dependencies,
  include_directories: include_directories('.'))

ui_resources = gnome.compile_resources('winq4-resources', files('winq4.gresource.xml'),
  c_name: 'winq4_ui', source_dir: meson.current_source_dir())

ui_library = static_library('winq4-ui', files('application.vala', 'ui/window.vala',
  'ui/feature-branches.vala', 'ui/feature-actions.vala', 'ui/review-page.vala',
  'ui/trinity-control.vala', 'ui/trinity-scrollbars.vala'), ui_resources,
  dependencies: [core_dependency] + ui_dependencies, vala_args: ['--pkg=posix'],
  vala_header: 'winq4-ui.h', vala_vapi: 'winq4-ui.vapi', install: false)
ui_dependency = declare_dependency(link_whole: ui_library,
  dependencies: [core_dependency] + ui_dependencies, include_directories: include_directories('.'))
winq4 = executable('winq4', files('main.vala'), core_resources,
  dependencies: ui_dependency, vala_args: ['--pkg=posix'],
  install: true)

tde_config = find_program('tde-config', '/opt/trinity/bin/tde-config')
tde_include = run_command(tde_config, '--expandvars', '--install', 'include', check: true).stdout().strip()
tde_libdir = run_command(tde_config, '--expandvars', '--install', 'lib', check: true).stdout().strip()
cpp = meson.get_compiler('cpp')
trinity_control_source = files('trinity-control.cpp')
trinity_control_moc = custom_target('Trinity control metadata',
  input: trinity_control_source, output: 'trinity-control.moc',
  command: [find_program('tqmoc'), '@INPUT@', '-o', '@OUTPUT@'])
executable('winq4-trinity-control', trinity_control_source, trinity_control_moc,
  include_directories: include_directories(tde_include, is_system: true),
  dependencies: [dependency('tqt'), dependency('xrandr'), cpp.find_library('tdecore', dirs: [tde_libdir]),
    cpp.find_library('tdeui', dirs: [tde_libdir]), cpp.find_library('DCOP', dirs: [tde_libdir])],
  override_options: ['cpp_std=c++17'],
  install: true, install_dir: get_option('libexecdir') / 'winq4')
shared_module('winq4_start_panelapplet', 'trinity-start-button.cpp', name_prefix: '',
  include_directories: include_directories(tde_include, is_system: true),
  dependencies: [dependency('tqt'), cpp.find_library('tdeui', dirs: [tde_libdir])],
  override_options: ['cpp_std=c++17'],
  install: true, install_dir: get_option('libexecdir') / 'winq4')
shared_module('winq4_progress_style', 'trinity-progress-theme.cpp', name_prefix: '',
  include_directories: include_directories(tde_include, is_system: true),
  dependencies: [dependency('tqt'), cpp.find_library('tdecore', dirs: [tde_libdir]),
    cpp.find_library('tdefx', dirs: [tde_libdir])],
  override_options: ['cpp_std=c++17'],
  install: true, install_dir: get_option('libexecdir') / 'winq4')

privileged_library = static_library('winq4-privileged', files('privileged/operations.vala',
  'core/operations/debian-packages.vala'), config_source,
  dependencies: common_dependencies, vala_args: ['--pkg=posix'],
  vala_header: 'winq4-privileged.h', vala_vapi: 'winq4-privileged.vapi', install: false)
privileged_dependency = declare_dependency(link_with: privileged_library,
  dependencies: common_dependencies, include_directories: include_directories('.'))
helper = executable('winq4-helper', files('privileged/helper.vala'), core_resources,
  dependencies: privileged_dependency, vala_args: ['--pkg=posix'],
  install: true, install_dir: get_option('libexecdir') / 'winq4')
