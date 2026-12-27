from io import BytesIO
import json
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch
from urllib.parse import quote

from PIL import Image

import app


class HostTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_pcimg_decodes_once_and_honors_size_and_exif(self):
        file = self.root / "测试 %2F?a#b.png"
        exif = Image.Exif()
        exif[274] = 6
        Image.new("RGB", (32, 16)).save(file, exif=exif)
        url = "pcimg://thumb/" + quote(str(file), safe="") + "?s=16"
        with Image.open(BytesIO(app.thumbnail(url))) as image:
            self.assertEqual(image.size, (8, 16))
            self.assertEqual(image.format, "PNG")
        file.unlink()
        with self.assertRaises(FileNotFoundError):
            app.thumbnail(url)
        with self.assertRaises(ValueError):
            app.thumbnail("pcimg://other/file")

    def test_native_pickers_return_absolute_paths(self):
        host = app.Host.__new__(app.Host)
        host.window = Mock()
        host.worker = Mock()
        paths = [str(self.root / name) for name in ("a", "b")]
        with patch.object(app.Gtk.FileChooserNative, "new") as new:
            dialog = new.return_value
            dialog.run.return_value = app.Gtk.ResponseType.ACCEPT
            dialog.get_filenames.return_value = paths
            for folders, action in [(True, app.Gtk.FileChooserAction.SELECT_FOLDER),
                                    (False, app.Gtk.FileChooserAction.OPEN)]:
                host._pick(folders)
                self.assertEqual(new.call_args.args[2], action)
                dialog.set_select_multiple.assert_called_with(True)
                host.worker.command.assert_called_with("addFolders", paths)
            dialog.run.return_value = app.Gtk.ResponseType.CANCEL
            host._pick(False)
            self.assertEqual(host.worker.command.call_count, 2)

    def test_worker_serializes_ticks_commands_state_and_close(self):
        events = []
        threads = set()
        snapshots = []
        ticked = threading.Event()

        class Engine:
            def __init__(self, root, apply, size):
                self.note("init", root, size)

            def note(self, *args):
                threads.add(threading.get_ident())
                events.append(args)

            def start(self):
                self.note("start")

            def state(self):
                self.note("state")
                return {"settings": {}, "images": list(range(501)), "error": ""}

            def dispatch(self, cmd, arg):
                self.note(cmd, arg)
                if cmd == "next":
                    raise RuntimeError("unavailable")

            def tick(self):
                self.note("tick")
                ticked.set()

            def close(self):
                self.note("close")

        def publish(payload, cmd):
            snapshots.append((cmd, json.loads(payload)))

        worker = app.EngineWorker(Engine, self.root, 720, False, publish, self.fail)
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root)), \
                patch.object(app.GLib, "idle_add", side_effect=lambda fn, *args: fn(*args)), \
                patch.object(app, "reveal") as reveal:
            worker.start()
            try:
                worker.command("launchAtLogin", True)
                worker.command("dailyReveal")
                worker.command("dailyFetchNow")
                worker.command("next")
                worker.command("dismissError")
                self.assertTrue(ticked.wait(4))
            finally:
                worker.command("quit")
                worker.join(4)
            reveal.assert_called_once_with(self.root / "BingDaily")
        self.assertFalse(worker.is_alive())
        self.assertIsNone(worker.failure)
        self.assertEqual(threads, {worker.ident})
        self.assertNotEqual(worker.ident, threading.get_ident())
        self.assertEqual(events[:2], [("init", self.root, 720), ("start",)])
        self.assertIn(("dailyFetchNow", None), events)
        self.assertEqual(events[-1], ("close",))
        self.assertFalse(snapshots[0][1]["settings"]["launchAtLogin"])
        states = dict(snapshots)
        self.assertTrue(states["launchAtLogin"]["settings"]["launchAtLogin"])
        self.assertEqual(states["next"]["error"], "unavailable")
        self.assertEqual(states["dismissError"]["error"], "")
        for _, state in snapshots:
            self.assertEqual((state["platform"], state["mode"]), ("linux", "window"))
            self.assertEqual(len(state["images"]), 501)

    def test_smoke_cannot_change_desktop_or_autostart(self):
        engine = Mock()
        engine.state.return_value = {"settings": {}}
        factory = Mock(return_value=engine)
        worker = app.EngineWorker(factory, self.root, 1080, True, Mock(), self.fail)
        for cmd in ("launchAtLogin", "reveal", "dailyReveal", "quit"):
            worker.command(cmd, True)
        with patch.object(app.desktop, "set_autostart") as login, \
                patch.object(app.desktop, "apply_wallpaper") as apply, \
                patch.object(app, "reveal") as reveal, patch.object(app.GLib, "idle_add"):
            worker.run()
            self.assertIsNone(worker.failure)
            factory.call_args.args[1]("/smoke.png")
            apply.assert_not_called()
            login.assert_not_called()
            reveal.assert_not_called()
            engine.close.assert_called_once()
