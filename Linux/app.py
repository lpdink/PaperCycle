"""PaperCycle's GTK 3 / WebKitGTK 4.1 host."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from io import BytesIO
import json
import os
from pathlib import Path
from queue import Empty, Queue
import sys
import tempfile
import threading
from time import monotonic
from urllib.parse import parse_qs, quote, unquote, urlsplit

import desktop

if __name__ == "__main__" and "--smoke-test" in sys.argv:
    os.environ["GSETTINGS_BACKEND"] = "memory"

try:
    from PIL import Image, ImageOps
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import Gdk, Gio, GLib, Gtk, WebKit2
except (ImportError, ValueError) as exc:
    sys.exit(f"PaperCycle 需要 Python 3.10+、Pillow、PyGObject、GTK 3 和 WebKit2 4.1：{exc}")


UI = Path(__file__).resolve().parents[1] / "Resources/ui.html"


@lru_cache(maxsize=64)
def _thumbnail(path, size, modified):
    with Image.open(path) as image:
        image.thumbnail((size, size), getattr(Image, "Resampling", Image).LANCZOS)
        output = BytesIO()
        ImageOps.exif_transpose(image).convert("RGBA").save(output, "PNG")
        return output.getvalue()


def thumbnail(uri):
    url = urlsplit(uri)
    if url.scheme != "pcimg" or url.netloc != "thumb":
        raise ValueError("Invalid thumbnail URI")
    path = Path(unquote(url.path[1:], errors="strict"))
    if not path.is_absolute() or not path.is_file():
        raise FileNotFoundError(path)
    size = int(parse_qs(url.query).get("s", [240])[0])
    return _thumbnail(path, max(1, min(size, 1600)), path.stat().st_mtime_ns)


def reveal(path):
    if not path.is_absolute():
        raise ValueError("需要绝对路径")
    if path.is_file():
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            bus.call_sync("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1",
                          "org.freedesktop.FileManager1", "ShowItems",
                          GLib.Variant("(ass)", ([path.as_uri()], "")), None,
                          Gio.DBusCallFlags.NONE, 4000, None)
            return
        except GLib.Error:
            path = path.parent
    if not path.is_dir():
        raise FileNotFoundError(f"找不到文件或目录：{path}")
    Gio.AppInfo.launch_default_for_uri(path.as_uri(), None)


class EngineWorker(threading.Thread):
    """Own all engine calls, including state snapshots and shutdown."""

    def __init__(self, factory, root, short_side, smoke, publish, fail):
        super().__init__(name="PaperCycle")
        self.factory = factory
        self.root = root
        self.short_side = short_side
        self.smoke = smoke
        self.publish = publish
        self.fail = fail
        self.inbox = Queue()
        self.error = ""
        self.failure = None

    def command(self, cmd, arg=None):
        self.inbox.put((cmd, arg))

    def _dispatch(self, engine, cmd, arg):
        if cmd == "launchAtLogin":
            if isinstance(arg, bool) and not self.smoke:
                desktop.set_autostart(arg)
        elif cmd in ("reveal", "dailyReveal"):
            if not self.smoke:
                path = Path(arg) if cmd == "reveal" else self.root / "BingDaily"
                if cmd == "dailyReveal":
                    path.mkdir(parents=True, exist_ok=True)
                reveal(path)
        else:
            if cmd == "dismissError":
                self.error = ""
            engine.dispatch(cmd, arg)

    def run(self):
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            apply = (lambda path: None) if self.smoke else desktop.apply_wallpaper
            engine = self.factory(self.root, apply, self.short_side)
            try:
                engine.start()
                self._loop(engine)
            finally:
                engine.close()
        except Exception as exc:
            self.failure = str(exc) or repr(exc)
            GLib.idle_add(self.fail, self.failure)

    def _loop(self, engine):
        deadline = monotonic() + 1
        cmd = None
        while True:
            state = dict(engine.state(), mode="window", platform="linux")
            login = not self.smoke and desktop.autostart_file().is_file()
            state["settings"] = dict(state["settings"], launchAtLogin=login)
            if self.error:
                state["error"] = self.error
            GLib.idle_add(self.publish, json.dumps(state, allow_nan=False), cmd)
            remaining = deadline - monotonic()
            try:
                if remaining <= 0:
                    raise Empty
                cmd, arg = self.inbox.get(timeout=remaining)
            except Empty:
                cmd = None
            try:
                if cmd is None:
                    engine.tick()
                elif cmd == "quit":
                    return
                else:
                    self._dispatch(engine, cmd, arg)
            except Exception as exc:
                if self.smoke:
                    raise
                self.error = str(exc) or repr(exc)
            if cmd is None:
                deadline = monotonic() + 1


def screen_short_side():
    display = Gdk.Display.get_default()
    monitor = display.get_primary_monitor() or display.get_monitor(0)
    if not monitor:
        return 1080
    rect = monitor.get_geometry()
    return min(rect.width, rect.height) * monitor.get_scale_factor() or 1080


class Host:
    def __init__(self, factory, root, smoke, background):
        self.smoke = smoke
        self.background = background
        self.ready = False
        self.failed = False
        self.smoke_ok = False
        self.window = None
        self.worker = None
        self.state = None
        self.probing = False
        self.factory = factory
        self.root = root
        self.images = ThreadPoolExecutor(max_workers=2, thread_name_prefix="pcimg")
        flags = Gio.ApplicationFlags.NON_UNIQUE if smoke else Gio.ApplicationFlags.FLAGS_NONE
        self.app = Gtk.Application(application_id="io.papercycle.PaperCycle", flags=flags)
        self.app.connect("activate", self.activate)

    def run(self):
        try:
            status = self.app.run(["papercycle"])
        finally:
            if self.worker:
                self.worker.command("quit")
                self.worker.join()
                if self.worker.failure and not self.failed:
                    self.failed = True
                    print(f"PaperCycle: {self.worker.failure}", file=sys.stderr)
            self.images.shutdown(cancel_futures=True)
        if self.failed or (self.smoke and not self.smoke_ok):
            return 1
        if self.smoke:
            print("PaperCycle smoke-test OK: GTK / WebKit / pc / rescan / pcimg")
        return status

    def activate(self, app):
        if self.window:
            self.window.present()
            return
        try:
            self._open(app)
        except Exception as exc:
            self.fail(str(exc) or repr(exc))

    def _open(self, app):
        if not self.smoke and not app.get_dbus_connection():
            raise RuntimeError("需要 D-Bus 会话以支持单实例和后台运行")
        self.window = Gtk.ApplicationWindow(application=app, title="PaperCycle")
        self.window.set_default_size(980, 700)
        self.window.connect("map", self._refresh)
        self.window.connect("delete-event", lambda window, event: window.hide_on_delete())
        quit_action = Gio.SimpleAction.new("quit", None)
        quit_action.connect("activate", lambda *_: app.quit())
        app.add_action(quit_action)
        app.set_accels_for_action("app.quit", ["<Primary>q"])

        context = WebKit2.WebContext.new_ephemeral()
        context.register_uri_scheme("pcimg", self._request_image)
        self.view = WebKit2.WebView.new_with_context(context)
        manager = self.view.get_user_content_manager()
        manager.connect("script-message-received::pc", self._message)
        manager.register_script_message_handler("pc")
        self.view.connect("load-changed", self._load)
        self.view.connect("load-failed", lambda view, event, uri, error: self.fail(str(error)))
        self.view.connect("web-process-terminated", lambda view, reason: self.fail(str(reason)))
        self.view.connect("decide-policy", self._policy)
        self.window.add(self.view)
        self.view.show()
        if not self.background:
            self.window.present()
        self.view.load_html(UI.read_text(encoding="utf-8"), None)
        if self.smoke:
            GLib.timeout_add_seconds(20, self.fail, "冒烟测试超时")
        self.worker = EngineWorker(self.factory, self.root, screen_short_side(), self.smoke,
                                   self.publish, self.fail)
        self.worker.start()

    def fail(self, message):
        if self.failed:
            return False
        self.failed = True
        print(f"PaperCycle: {message}", file=sys.stderr)
        if not self.smoke:
            dialog = Gtk.MessageDialog(transient_for=self.window, modal=True,
                                       message_type=Gtk.MessageType.ERROR,
                                       buttons=Gtk.ButtonsType.CLOSE, text="PaperCycle")
            dialog.format_secondary_text(message)
            dialog.run()
            dialog.destroy()
        self.app.quit()
        return False

    @staticmethod
    def _policy(view, decision, kind):
        # Only the bundled document may use the native command bridge.
        if kind in (WebKit2.PolicyDecisionType.NAVIGATION_ACTION,
                    WebKit2.PolicyDecisionType.NEW_WINDOW_ACTION):
            if decision.get_navigation_action().get_request().get_uri() != "about:blank":
                decision.ignore()
                return True
        return False

    def _request_image(self, request):
        job = self.images.submit(thumbnail, request.get_uri())
        job.add_done_callback(lambda result: GLib.idle_add(self._finish_image, request, result))

    @staticmethod
    def _finish_image(request, job):
        try:
            data = job.result()
        except Exception as exc:
            request.finish_error(GLib.Error.new_literal(Gio.io_error_quark(), str(exc),
                                                        Gio.IOErrorEnum.FAILED))
        else:
            stream = Gio.MemoryInputStream.new_from_bytes(GLib.Bytes.new(data))
            request.finish(stream, len(data), "image/png")

    def _message(self, manager, result):
        try:
            body = json.loads(result.get_js_value().to_json(0))
        except (ValueError, TypeError):
            return
        if not isinstance(body, dict) or not isinstance(body.get("cmd"), str):
            return
        cmd = body["cmd"]
        if cmd == "quit":
            self.app.quit()
        elif cmd == "openWindow":
            self.window.present()
        elif cmd in ("addFolder", "addFiles"):
            self._pick(cmd == "addFolder")
        else:
            self.worker.command(cmd, body.get("arg"))

    def _pick(self, folders):
        action = Gtk.FileChooserAction.SELECT_FOLDER if folders else Gtk.FileChooserAction.OPEN
        picker = Gtk.FileChooserNative.new("选择壁纸文件夹" if folders else "选择图片文件",
                                           self.window, action, "添加", "取消")
        picker.set_select_multiple(True)
        picker.set_local_only(True)
        if not folders:
            images = Gtk.FileFilter()
            images.set_name("图片")
            images.add_mime_type("image/*")
            picker.add_filter(images)
        try:
            if picker.run() == Gtk.ResponseType.ACCEPT:
                self.worker.command("addFolders", picker.get_filenames())
        finally:
            picker.destroy()

    def _load(self, view, event):
        self.ready = event == WebKit2.LoadEvent.FINISHED
        self._refresh()

    def publish(self, state, cmd):
        self.state = state
        self._refresh(cmd=cmd)

    def _refresh(self, window=None, cmd=None):
        # Hidden WebViews may be suspended. Replay only the newest snapshot on map.
        if not (self.ready and self.state and self.window.get_mapped()):
            return
        script = f"window.__pcState({self.state}); true"
        if self.smoke and not self.probing:
            self.probing = True
            script = f"window.__pcState({self.state});" + SMOKE_SCRIPT.replace(
                "PROBE", json.dumps(self.probe_uri))
        callback = self._smoke_result if self.smoke and cmd == "rescan" else self._evaluated
        self.view.evaluate_javascript(script, -1, None, None, None, callback)

    def _evaluated(self, view, result):
        try:
            return view.evaluate_javascript_finish(result).to_boolean()
        except GLib.Error as exc:
            self.fail(str(exc))
            return False

    def _smoke_result(self, view, result):
        if self._evaluated(view, result):
            self.smoke_ok = True
            self.app.quit()


# Only post rescan after WebKit has rendered the real UI and decoded a PNG.
SMOKE_SCRIPT = """
if (window.__err || !document.body.innerText.trim() || !document.querySelector('button'))
    throw Error(window.__err || 'Empty UI');
const probe = new Image();
probe.onload = () => {
    if (probe.naturalWidth === 9 && probe.naturalHeight === 6)
        window.webkit.messageHandlers.pc.postMessage({cmd:'rescan'});
};
probe.src = PROBE;
true
"""


def main():
    parser = argparse.ArgumentParser(prog="papercycle")
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--background", action="store_true", help="启动后隐藏窗口")
    options.add_argument("--smoke-test", action="store_true", help="用临时数据验证 GTK 和 WebKit 后退出")
    args = parser.parse_args()
    if not Gtk.init_check(None)[0]:
        sys.exit("PaperCycle 无法连接显示服务，请在图形会话中运行")
    from engine import Engine
    GLib.set_application_name("PaperCycle")
    if args.smoke_test:
        with tempfile.TemporaryDirectory(prefix="papercycle-") as tmp:
            root = Path(tmp)
            image = root / "测试 #100%?.png"
            Image.new("RGB", (30, 20), "teal").save(image)
            host = Host(Engine, root, True, False)
            host.probe_uri = "pcimg://thumb/" + quote(str(image), safe="") + "?s=9"
            return host.run()
    return Host(Engine, desktop.xdg_home("DATA") / "papercycle", False, args.background).run()


if __name__ == "__main__":
    sys.exit(main())
