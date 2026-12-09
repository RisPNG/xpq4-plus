import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch
from xml.etree import ElementTree

sys.dont_write_bytecode = True
HELPERS = Path(__file__).resolve().parents[1] / "data/helpers"


def load_script(name):
    loader = importlib.machinery.SourceFileLoader(name, str(HELPERS / name))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module


history = load_script("deduplicate-history.py")
snapshot = load_script("apt-pre-snapshot")
shortcut = load_script("trinity-shortcut-helper")
nautilus_action = load_script("winq4-nautilus-action")


class DDCMonitorCommands:
    def __init__(self, controls, report=None, failures=None, readback=None, unsupported_stderr=None):
        self.controls = controls
        self.failures = failures or {}
        self.readback = readback or {}
        self.unsupported_stderr = unsupported_stderr or {}
        self.values = {(selector, code): maximum // 2
                       for selector, features in controls.items()
                       for code, maximum in features.items()}
        self.writes = []
        self.reads = []
        if report is None:
            report = "".join(f"Display {number}\n" +
                             (f"   I2C bus: /dev/i2c-{selector[1]}\n"
                              if selector[0] == "--bus" else "   Monitor: Mock display\n")
                             for number, selector in enumerate(controls, 1))
        self.report = report

    def __call__(self, arguments, **kwargs):
        if arguments[0] != "/usr/bin/ddcutil":
            raise AssertionError(f"Unexpected command: {arguments}")
        arguments = arguments[1:]
        if arguments == ["detect", "--brief"]:
            return subprocess.CompletedProcess(arguments, 0, self.report, "")
        selector = tuple(arguments[:2])
        command = arguments[2]
        features = self.controls[selector]
        if command == "getvcp":
            terse = arguments[-1] == "--terse"
            codes = arguments[3:-1] if terse else arguments[3:]
            self.reads.append((selector, tuple(codes), terse))
            failure = self.failures.get((selector, "getvcp"))
            if failure:
                return subprocess.CompletedProcess(arguments, 1, "", failure)
            lines = []
            diagnostics = []
            unsupported = False
            for code in codes:
                if code not in features:
                    unsupported = True
                    suffix = self.unsupported_stderr.get((selector, code))
                    line = f"VCP code 0x{code.upper()} (Mock control): Unsupported feature code"
                    if suffix:
                        diagnostics.append(f"{line} {suffix}\n")
                    else:
                        lines.append(f"{line}\n")
                elif terse:
                    current = self.readback.get((selector, code), self.values[selector, code])
                    lines.append(f"VCP {code.upper()} C {current} {features[code]}\n")
                else:
                    lines.append(f"VCP code 0x{code.upper()} (Mock control): "
                                 f"current value = {self.values[selector, code]}, max value = {features[code]}\n")
            return subprocess.CompletedProcess(arguments, int(unsupported), "".join(lines), "".join(diagnostics))
        if command == "setvcp":
            code, value = arguments[3], int(arguments[4])
            if arguments[5:] != ["--verify"]:
                raise AssertionError(f"Unverified write: {arguments}")
            self.writes.append((selector, code, value))
            failure = self.failures.get((selector, code))
            if failure:
                return subprocess.CompletedProcess(arguments, 1, "", failure)
            if code not in features:
                raise AssertionError(f"Unsupported control written: {arguments}")
            self.values[selector, code] = value
            return subprocess.CompletedProcess(arguments, 0, "", "")
        raise AssertionError(f"Unexpected DDC command: {arguments}")


class HelperScriptTest(unittest.TestCase):
    def test_nautilus_location_command_passes_shell_text_without_prompting(self):
        with tempfile.TemporaryDirectory(prefix="winq4-location-command-") as directory:
            folder = Path(directory)
            command = "printf '%s\\n' 'a; b' && pwd"
            with patch.object(sys, "argv", ["winq4-nautilus-action", "execute", "--command=" + command, folder.as_uri()]), \
                    patch.object(nautilus_action.subprocess, "run") as prompt, \
                    patch.object(nautilus_action.subprocess, "Popen") as launch:
                launch.return_value.wait.return_value = 0
                self.assertEqual(nautilus_action.main(), 0)
                prompt.assert_not_called()
                self.assertEqual(launch.call_args.kwargs["cwd"], str(folder))
                self.assertIn("--command=exec " + nautilus_action.shlex.join([
                    "/bin/bash", "-ic", nautilus_action.COMMAND_RUNNER, "nautilus-command", command,
                ]), launch.call_args.args[0])

    def test_nautilus_execute_uses_black_box_and_interactive_bash(self):
        with tempfile.TemporaryDirectory(prefix="winq4-blackbox-") as directory:
            home = Path(directory)
            folder = home / "folder 'quotes' $(literal)"
            folder.mkdir()
            (home / ".bashrc").write_text(
                'HISTFILE="$HOME/.bash_history"\n'
                'shopt -s histappend\n'
                'alias report=runner_probe\n'
                'runner_probe() { printf \'%s\\n\' "$PWD" "$@" > result; return 23; }\n'
            )
            command = "report 'spaces; $(literal)' \"double 'quotes'\" $'line\\nbreak'"
            response = subprocess.CompletedProcess([], 0, command + "\n", "")
            with patch.object(sys, "argv", ["winq4-nautilus-action", "execute", folder.as_uri()]), \
                    patch.object(nautilus_action.subprocess, "run", return_value=response), \
                    patch.object(nautilus_action.subprocess, "Popen") as launch:
                launch.return_value.wait.return_value = 0
                self.assertEqual(nautilus_action.main(), 0)

            arguments = launch.call_args.args[0]
            self.assertEqual(arguments[0], "/usr/bin/blackbox-terminal")
            self.assertIn("--working-directory=" + str(folder), arguments)
            self.assertEqual(launch.call_args.kwargs["cwd"], str(folder))
            shell_command = next(argument.removeprefix("--command=") for argument in arguments
                                 if argument.startswith("--command="))
            master, slave = pty.openpty()
            try:
                with subprocess.Popen(["/bin/bash", "-c", shell_command], cwd=folder,
                                      env={**os.environ, "HOME": str(home), "TERM": "xterm-256color"},
                                      stdin=slave, stdout=slave, stderr=slave) as runner:
                    try:
                        output = b""
                        deadline = time.monotonic() + 10
                        while b"Press any key" not in output and time.monotonic() < deadline:
                            if select.select([master], [], [], 0.1)[0]:
                                output += os.read(master, 65536)
                        self.assertIn(b"Exit status: 23.", output)
                        self.assertIn(b"Press any key", output)
                        self.assertIsNone(runner.poll())
                        self.assertEqual((folder / "result").read_text(),
                                         str(folder) + "\nspaces; $(literal)\ndouble 'quotes'\nline\nbreak\n")
                        self.assertIn(command, (home / ".bash_history").read_text())
                        os.write(master, b"x")
                        self.assertEqual(runner.wait(timeout=5), 23)
                    finally:
                        if runner.poll() is None:
                            runner.kill()
                            runner.wait()
            finally:
                os.close(master)
                os.close(slave)

    def test_console_shortcut_uses_native_tab_action_with_activation_context(self):
        with patch.dict(os.environ, {"XDG_ACTIVATION_TOKEN": "test-token",
                                     "DESKTOP_STARTUP_ID": "test-startup"}, clear=True), \
                patch.object(shortcut.subprocess, "check_output", return_value="/usr/bin/kgx --tab\n"), \
                patch.object(shortcut.subprocess, "Popen") as launch, \
                patch.object(shortcut, "call") as activate:
            shortcut.terminal()
        launch.assert_not_called()
        self.assertEqual(activate.call_args.args[:4],
                         ("org.gnome.Console", "/org/gnome/Console", "org.freedesktop.Application", "ActivateAction"))
        self.assertEqual(activate.call_args.args[4].unpack(),
                         ("new-tab", [], {"activation-token": "test-token", "desktop-startup-id": "test-startup"}))

    def test_terminal_shortcut_resolves_the_current_trinity_default(self):
        with patch.object(shortcut.subprocess, "check_output",
                          return_value="/opt/trinity/bin/konsole --noclose\n") as read, \
                patch.object(shortcut.subprocess, "Popen") as launch:
            shortcut.terminal()
        self.assertIn("TerminalApplication", read.call_args.args[0])
        launch.assert_called_once_with(["/opt/trinity/bin/konsole", "--noclose"])

    def test_browser_shortcut_launches_the_account_tab_launcher_directly(self):
        application = MagicMock()
        application.get_executable.return_value = "/usr/bin/python3"
        application.get_commandline.return_value = (
            '/usr/bin/python3 "/home/test/User Data/winq4/helpers/trinity-shortcut-helper" '
            'browser-tab /usr/bin/vivaldi-stable -- %U'
        )
        with patch.dict(os.environ, {"DESKTOP_STARTUP_ID": "test-startup"}, clear=True), \
                patch.object(shortcut.subprocess, "check_output", return_value="vivaldi-stable.desktop\n"), \
                patch.object(shortcut.Gio.DesktopAppInfo, "new", return_value=application), \
                patch.object(shortcut.subprocess, "Popen") as fallback:
            shortcut.browser()
        fallback.assert_not_called()
        application.launch_uris.assert_not_called()
        application.launch.assert_called_once()
        files, context = application.launch.call_args.args
        self.assertEqual(files, [])
        self.assertIn("DESKTOP_STARTUP_ID=test-startup", context.get_environment())

    def test_terminal_browser_link_uses_the_desktop_handler_without_browser_output(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            config = workspace / "config"
            config.mkdir()
            applications = workspace / "data" / "applications"
            applications.mkdir(parents=True)
            (config / "mimeapps.list").write_text(
                "[Default Applications]\nx-scheme-handler/https=browser-fixture.desktop;\n")
            browser = workspace / "browser"
            browser.write_text("#!/bin/sh\nprintf 'Browser stdout\\n'\nprintf 'Browser stderr\\n' >&2\n"
                               "printf '%s\\n' \"$@\" > \"$HOME/args\"\nmv \"$HOME/args\" \"$HOME/result\"\n")
            browser.chmod(0o700)
            (applications / "browser-fixture.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Fixture browser\n"
                f'Exec="{browser}" --profile-directory=Personal %U\nMimeType=x-scheme-handler/https;\n')
            environment = dict(os.environ, HOME=directory, XDG_CONFIG_HOME=str(config),
                               XDG_CONFIG_DIRS=str(workspace / "system-config"),
                               XDG_DATA_HOME=str(applications.parent), XDG_DATA_DIRS=str(workspace / "system"),
                               XDG_CURRENT_DESKTOP="Trinity")
            local_page = workspace / "Local page.html"
            local_page.touch()
            result = workspace / "result"
            web_url = "https://example.test/login?a=one&b=two"
            for link, expected in ((web_url, web_url), (local_page.as_uri(), str(local_page))):
                launch = subprocess.run(["/usr/bin/python3", HELPERS / "trinity-shortcut-helper", link],
                                        env=environment, capture_output=True, text=True, timeout=5, check=True)
                self.assertEqual((launch.stdout, launch.stderr), ("", ""))
                deadline = time.monotonic() + 5
                while not result.is_file() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertEqual(result.read_text().splitlines(), ["--profile-directory=Personal", expected])
                result.unlink()

            with (applications / "browser-fixture.desktop").open("a") as desktop:
                desktop.write(f"Path={workspace / 'missing'}\n")
            launch = subprocess.run(["/usr/bin/python3", HELPERS / "trinity-shortcut-helper", web_url],
                                    env=environment, capture_output=True, text=True, timeout=5)
            self.assertNotEqual(launch.returncode, 0)
            self.assertIn("Failed to change to directory", launch.stderr)

    def test_brightness_zero_updates_every_control_and_unique_monitor(self):
        controls = {code: 100 for code in ("10", "12", "16", "18", "1a")}
        first, second = ("--bus", "6"), ("--display", "2")
        commands = DDCMonitorCommands({first: controls, second: controls}, report=
                                     "Display 1\n   I2C bus: /dev/i2c-6\n"
                                     "Display 2\n   Monitor: Mock display without bus details\n"
                                     "Display 3\n   I2C bus: /dev/i2c-6\n")
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            shortcut.brightness(0)
        self.assertCountEqual(commands.writes, [(selector, code, 0)
                                              for selector in (first, second) for code in controls])
        self.assertEqual({value for value in commands.values.values()}, {0})

    def test_brightness_hundred_restores_contrast_and_colour_gains(self):
        selector = ("--bus", "6")
        commands = DDCMonitorCommands({selector: {code: 100 for code in ("10", "12", "16", "18", "1a")}})
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            shortcut.brightness(100)
        self.assertCountEqual(commands.writes, [(selector, "10", 100), (selector, "12", 75),
                                              (selector, "16", 100), (selector, "18", 100),
                                              (selector, "1a", 100)])

    def test_brightness_scales_each_monitors_native_control_ranges(self):
        first, second = ("--bus", "6"), ("--bus", "7")
        controls = {first: {"10": 255, "12": 254, "16": 65535, "18": 80, "1a": 1023},
                    second: {"10": 80, "12": 101, "16": 200, "18": 255, "1a": 50}}
        for percent in (0, 100):
            with self.subTest(percent=percent):
                commands = DDCMonitorCommands(controls)
                with tempfile.TemporaryDirectory() as runtime, \
                        patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                        patch.object(shortcut.subprocess, "run", side_effect=commands):
                    shortcut.brightness(percent)
                expected = ([(first, "10", 255), (first, "12", 191), (first, "16", 65535),
                             (first, "18", 80), (first, "1a", 1023), (second, "10", 80),
                             (second, "12", 76), (second, "16", 200), (second, "18", 255),
                             (second, "1a", 50)] if percent else
                            [(selector, code, 0) for selector, features in controls.items() for code in features])
                self.assertCountEqual(commands.writes, expected)

    def test_brightness_skips_only_controls_unsupported_by_each_monitor(self):
        first, second = ("--bus", "6"), ("--bus", "7")
        commands = DDCMonitorCommands({first: {"10": 100, "12": 100},
                                       second: {"10": 255, "16": 100, "18": 100, "1a": 100}})
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            shortcut.brightness(100)
        self.assertCountEqual(commands.writes, [(first, "10", 100), (first, "12", 75),
                                              (second, "10", 255), (second, "16", 100),
                                              (second, "18", 100), (second, "1a", 100)])
        for selector, codes, terse in commands.reads:
            if terse:
                self.assertEqual(set(codes), set(commands.controls[selector]))

    def test_brightness_accepts_unsupported_diagnostics_on_stderr(self):
        selector = ("--bus", "6")
        for percent in (0, 100):
            with self.subTest(percent=percent):
                commands = DDCMonitorCommands({selector: {"10": 255}}, unsupported_stderr={
                    (selector, "12"): "(Null response)",
                    (selector, "16"): "(All zero response)",
                    (selector, "18"): "(EIO)"})
                with tempfile.TemporaryDirectory() as runtime, \
                        patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                        patch.object(shortcut.subprocess, "run", side_effect=commands):
                    shortcut.brightness(percent)
                self.assertEqual(commands.writes, [(selector, "10", 255 if percent else 0)])
                self.assertEqual(commands.reads[-1], (selector, ("10",), True))

    def test_brightness_reports_failures_after_updating_other_controls_and_displays(self):
        first, second, broken = ("--bus", "6"), ("--bus", "7"), ("--bus", "8")
        controls = {code: 100 for code in ("10", "12", "16", "18", "1a")}
        commands = DDCMonitorCommands({first: controls, second: controls, broken: controls},
                                       failures={(first, "12"): "Contrast write failed",
                                                 (broken, "getvcp"): "Display communication failed"})
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            with self.assertRaises(RuntimeError) as failure:
                shortcut.brightness(0)
        self.assertIn("Contrast write failed", str(failure.exception))
        self.assertIn("Display communication failed", str(failure.exception))
        self.assertCountEqual(commands.writes, [(selector, code, 0)
                                              for selector in (first, second) for code in controls])
        self.assertEqual(commands.values[first, "12"], 50)
        for selector in (first, second):
            for code in controls:
                if (selector, code) != (first, "12"):
                    self.assertEqual(commands.values[selector, code], 0)
        self.assertTrue(all(commands.values[broken, code] == 50 for code in controls))

    def test_brightness_rejects_a_successful_write_with_different_readback(self):
        first, second = ("--bus", "6"), ("--bus", "7")
        controls = {code: 100 for code in ("10", "12", "16", "18", "1a")}
        commands = DDCMonitorCommands({first: controls, second: controls}, readback={(first, "16"): 32})
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            with self.assertRaises(RuntimeError):
                shortcut.brightness(0)
        self.assertCountEqual(commands.writes, [(selector, code, 0)
                                              for selector in (first, second) for code in controls])

    def test_brightness_without_displays_does_not_write_controls(self):
        commands = DDCMonitorCommands({}, report="No DDC/CI displays found.\n")
        with tempfile.TemporaryDirectory() as runtime, \
                patch.dict(os.environ, {"XDG_RUNTIME_DIR": runtime}), \
                patch.object(shortcut.subprocess, "run", side_effect=commands):
            with self.assertRaisesRegex(RuntimeError, "No DDC/CI displays found"):
                shortcut.brightness(0)
        self.assertEqual(commands.writes, [])
        self.assertEqual(commands.reads, [])

    def test_policy_separates_apply_and_read_only_inspection(self):
        policy = ElementTree.parse(HELPERS.parent / "com.rispeng.WinQ4.policy.in")
        actions = {action.attrib["id"]: action for action in policy.findall("action")}
        apply = actions["com.rispeng.WinQ4.apply"]
        inspect = actions["com.rispeng.WinQ4.inspect"]
        self.assertEqual(apply.find("defaults/allow_active").text, "auth_admin")
        self.assertEqual(inspect.find("defaults/allow_active").text, "yes")
        for action, argument in [(apply, "--apply"), (inspect, "--inspect")]:
            annotations = {item.attrib["key"]: item.text for item in action.findall("annotate")}
            self.assertEqual(annotations["org.freedesktop.policykit.exec.argv1"], argument)
            self.assertEqual(annotations["org.freedesktop.policykit.exec.path"], "@HELPER_PATH@")

    @unittest.skipUnless(os.environ.get("WINQ4_TEST_HELPER"), "The compiled helper path is supplied by Meson")
    def test_helper_rejects_implicit_apply_extra_arguments_and_shell_input(self):
        helper = os.environ["WINQ4_TEST_HELPER"]
        for arguments in [["apps-copyq"], ["--inspect", "apps-copyq", "--apply"],
                          ["--apply", "apps-copyq; touch /tmp/should-not-exist"], ["--shell", "apps-copyq"],
                          ["--remove", "apps-copyq"], ["--apply", "remove:apps-copyq"],
                          ["--apply", "--session"], ["--apply", "--session", "apps-copyq", "apps-copyq"],
                          ["--apply", "--session", "apps-copyq", "desktop-shortcut-copyq"]]:
            result = subprocess.run([helper, *arguments], input="", capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)

    @unittest.skipUnless(os.environ.get("WINQ4_TEST_HELPER") and os.geteuid() == 0,
                         "Requires a compiled helper in an isolated privileged environment")
    def test_helper_rejects_direction_and_option_outside_approval(self):
        helper = os.environ["WINQ4_TEST_HELPER"]
        for approval, request in [("apps-copyq", "remove apps-copyq"),
                                  ("remove:apps-copyq", "apply apps-copyq"),
                                  ("remove:apps-copyq", "remove apps-mpv")]:
            with self.subTest(approval=approval, request=request):
                result = subprocess.run([helper, "--apply", "--session", approval], input=request + "\n",
                                        capture_output=True, text=True, check=False)
                self.assertNotEqual(result.returncode, 0)
                authorized, reply = [json.loads(line) for line in result.stdout.splitlines()]
                self.assertTrue(authorized["ok"])
                self.assertFalse(reply["ok"])
                self.assertIn("not approved", reply["error"])
        result = subprocess.run([helper, "--apply", "--session", "remove:system-zram"], input="",
                                capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        reply = json.loads(result.stdout)
        self.assertFalse(reply["ok"])
        self.assertIn("Removal is unavailable", reply["error"])

    def test_history_keeps_newest_duplicate_with_timestamp(self):
        self.assertEqual(history.deduplicate(b"#1\necho a\n#2\necho b\n#3\necho a\n"),
                         b"#2\necho b\n#3\necho a\n")

    def test_history_keeps_multiline_commands_together(self):
        self.assertEqual(history.deduplicate(b"#1\necho a\necho b\n#2\necho x\n#3\necho a\necho b\n"),
                         b"#2\necho x\n#3\necho a\necho b\n")

    def test_legacy_history_without_timestamps(self):
        self.assertEqual(history.deduplicate(b"echo a\necho b\necho a\n"), b"echo b\necho a\n")

    def test_snapshot_failure_stops_package_transaction(self):
        class SystemFile:
            def __init__(self, path):
                self.path = path

            def exists(self):
                return True

            def read_text(self):
                return '{"btrfs_mode":"true"}' if self.path.endswith("json") else "root=UUID=test"

        transaction = "VERSION 2\n\npkg 1 < 2 /tmp/pkg.deb\n"
        with patch.object(snapshot, "Path", SystemFile), \
                patch.object(snapshot.os, "fdopen", return_value=io.StringIO(transaction)), \
                patch.object(snapshot.subprocess, "check_output", return_value="btrfs /@\n"), \
                patch.object(snapshot.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "timeshift")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                snapshot.main()
            self.assertIn("--create", run.call_args.args[0])
            self.assertEqual(run.call_args.args[0][run.call_args.args[0].index("--tags") + 1], "D")
            self.assertTrue(run.call_args.kwargs["check"])

    def test_snapshot_preview_does_not_create_nested_apt_snapshot(self):
        class SystemFile:
            def __init__(self, path):
                self.path = path

            def exists(self):
                return True

            def read_text(self):
                return '{"btrfs_mode":"true"}' if self.path.endswith("json") else "root=UUID=test overlayroot=tmpfs:recurse=0"

        with patch.object(snapshot, "Path", SystemFile), \
                patch.object(snapshot.os, "fdopen", return_value=io.StringIO("VERSION 2\n\npkg 1 < 2 /tmp/pkg.deb\n")), \
                patch.object(snapshot.subprocess, "run") as run:
            snapshot.main()
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
