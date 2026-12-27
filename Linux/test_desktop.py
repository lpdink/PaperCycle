import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import desktop


def result(stdout="", code=0, stderr=""):
    return subprocess.CompletedProcess([], code, stdout, stderr)


class DesktopTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.file = self.root / "测试 '100% #$;.jpg"
        self.file.touch()
        self.path = str(self.file)
        env = patch.dict(os.environ, {"XDG_CURRENT_DESKTOP": "niri",
                                     "XDG_CONFIG_HOME": temp.name}, clear=True)
        self.run_cmd = patch.object(subprocess, "run")
        self.tools = patch.object(desktop.shutil, "which", return_value=True)
        for mock in (env, self.tools, self.run_cmd):
            self.addCleanup(mock.stop)
        env.start()
        self.which = self.tools.start()
        self.run = self.run_cmd.start()

    def apply(self, *outputs):
        self.run.side_effect = outputs
        desktop.apply_wallpaper(self.path)
        return [call.args[0] for call in self.run.call_args_list]

    def test_dms_uses_argv_and_verifies_path(self):
        calls = self.apply(result("/old"), result("SUCCESS"), result(self.path + "\n"))
        ipc = ("dms", "ipc", "call", "wallpaper")
        self.assertEqual(calls, [(*ipc, "get"), (*ipc, "set", self.path), (*ipc, "get")])
        for call in self.run.call_args_list:
            self.assertFalse(call.kwargs.get("shell"))
            self.assertGreater(call.kwargs["timeout"], 0)

    def test_dms_text_error_and_stale_readback_fail_without_switching_daemons(self):
        with self.assertRaisesRegex(RuntimeError, "denied"):
            self.apply(result(), result("ERROR: denied"))
        with self.assertRaisesRegex(RuntimeError, "未确认"):
            self.apply(result(), result("SUCCESS"), result("/old"))

    def test_dms_per_monitor_active_niri_outputs(self):
        calls = self.apply(result("ERROR: Per-monitor mode enabled. Use getFor(screenName) instead."),
                           result('{"DP-1":{"current_mode":0},"off":{"current_mode":null},'
                                  '"eDP-1":{"current_mode":1}}'),
                           result("SUCCESS"), result(self.path), result("SUCCESS"), result(self.path))
        self.assertEqual(calls[1], ("niri", "msg", "-j", "outputs"))
        self.assertEqual([c[4:] for c in calls[2:]], [
            ("setFor", "DP-1", self.path), ("getFor", "DP-1"),
            ("setFor", "eDP-1", self.path), ("getFor", "eDP-1")])

    def test_gnome_light_and_dark_with_escaped_uri(self):
        os.environ["XDG_CURRENT_DESKTOP"] = "ubuntu:GNOME"
        uri = self.file.as_uri()
        calls = self.apply(result("picture-uri\npicture-uri-dark"), result(), result(repr(uri)),
                           result(), result(repr(uri)))
        self.assertEqual(calls[1][-2:], ("picture-uri", uri))
        self.assertEqual(calls[3][-2:], ("picture-uri-dark", uri))
        with self.assertRaisesRegex(RuntimeError, "未保存"):
            self.apply(result("picture-uri"), result(), result("'file:///other'"))

    def test_kde_errors(self):
        os.environ["XDG_CURRENT_DESKTOP"] = "KDE"
        self.assertEqual(self.apply(result()), [("plasma-apply-wallpaperimage", self.path)])
        for error in (result(code=1, stderr="not running"), FileNotFoundError(),
                      subprocess.TimeoutExpired("plasma-apply-wallpaperimage", 12)):
            with self.assertRaises(RuntimeError):
                self.apply(error)

    def test_wayland_probe_before_setting(self):
        calls = self.apply(result(code=1), result(code=1), result("DP-1"), result())
        self.assertEqual(calls[1:], [("awww", "query"), ("swww", "query"),
                                    ("swww", "img", self.path)])
        self.which.return_value = None
        with self.assertRaisesRegex(RuntimeError, "未找到壁纸后端"):
            self.apply()

    def test_missing_file_not_sent(self):
        self.file.unlink()
        with self.assertRaises(FileNotFoundError):
            self.apply()
        self.run.assert_not_called()

    def test_xdg_autostart(self):
        with patch.object(desktop, "__file__", str(self.root / 'Paper $100%/desktop.py')):
            desktop.set_autostart(True)
        target = self.root / "autostart/papercycle.desktop"
        self.assertIn(f'Exec="{self.root}/Paper \\\\$100%%/papercycle" --background\n',
                      target.read_text())
        desktop.set_autostart(False)
        self.assertFalse(target.exists())
