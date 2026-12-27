"""Synchronous wallpaper and XDG integration for the Linux engine thread."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def _run(*args):
    try:
        result = subprocess.run(args, capture_output=True, text=True, errors="replace",
                                timeout=12, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"{args[0]}: {exc}") from exc
    output = result.stdout.strip()
    # DMS can return an IPC error as ordinary text with exit status zero.
    if result.returncode or any(line.lower().startswith(("error", "failed"))
                                for line in (output, result.stderr.strip())):
        reason = result.stderr.strip() or output or f"退出码 {result.returncode}"
        raise RuntimeError(f"{args[0]}: {reason}")
    return output


_DMS = ("dms", "ipc", "call", "wallpaper")


def _dms(path, per_monitor):
    if per_monitor:
        outputs = json.loads(_run("niri", "msg", "-j", "outputs"))
        screens = [name for name, info in outputs.items() if info.get("current_mode") is not None]
        if not screens:
            raise RuntimeError("DMS 分屏模式下找不到已启用的 niri 输出")
    else:
        screens = [None]

    for screen in screens:
        setter = ("setFor", screen) if screen else ("set",)
        getter = ("getFor", screen) if screen else ("get",)
        _run(*_DMS, *setter, path)
        if _run(*_DMS, *getter) != path:
            raise RuntimeError(f"DMS 未确认壁纸变更{f' ({screen})' if screen else ''}")


def _gnome(file):
    schema = "org.gnome.desktop.background"
    keys = _run("gsettings", "list-keys", schema).splitlines()
    uri = file.as_uri()
    for key in ("picture-uri", "picture-uri-dark"):
        if key == "picture-uri-dark" and key not in keys:
            continue
        _run("gsettings", "set", schema, key, uri)
        if _run("gsettings", "get", schema, key) != f"'{uri}'":
            raise RuntimeError(f"GNOME 未保存 {key}")


def apply_wallpaper(path: str) -> None:
    file = Path(path)
    if not file.is_absolute() or not file.is_file():
        raise FileNotFoundError(f"壁纸文件不存在或非绝对路径：{file}")
    session = ":".join(os.getenv(name, "") for name in
                       ("XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "DESKTOP_SESSION")).lower()
    if "gnome" in session:
        _gnome(file)
        return
    if "kde" in session or "plasma" in session:
        _run("plasma-apply-wallpaperimage", path)
        return
    # Probe daemons, never infer the active one solely from installed binaries.
    problems = []
    if shutil.which("dms"):
        try:
            _run(*_DMS, "get")
        except RuntimeError as exc:
            if "per-monitor mode" in str(exc).lower():
                return _dms(path, True)
            problems.append(str(exc))
        else:
            return _dms(path, False)
    for tool in ("awww", "swww"):
        if shutil.which(tool):
            try:
                _run(tool, "query")
            except RuntimeError as exc:
                problems.append(str(exc))
            else:
                _run(tool, "img", path)
                return
    raise RuntimeError("；".join(problems) or
                       "未找到壁纸后端，请启动 DMS、awww 或 swww，或使用 GNOME / KDE Plasma")


def xdg_home(kind):
    override = Path(os.getenv(f"XDG_{kind}_HOME", ""))
    if override.is_absolute():
        return override
    return Path.home() / {"CONFIG": ".config", "DATA": ".local/share"}[kind]


def autostart_file():
    return xdg_home("CONFIG") / "autostart/papercycle.desktop"


def set_autostart(enabled):
    target = autostart_file()
    if not enabled:
        target.unlink(missing_ok=True)
        return
    launcher = str(Path(__file__).resolve().with_name("papercycle"))
    if "\n" in launcher or "\r" in launcher:
        raise ValueError("启动器路径不能含换行")
    # Escape Exec arguments first, then the desktop entry string itself.
    quoted = ''.join('\\' + c if c in '\\"`$' else c for c in launcher)
    quoted = quoted.replace('%', '%%').replace('\\', '\\\\')
    entry = ("[Desktop Entry]\nType=Application\nName=PaperCycle\n"
             f'Exec="{quoted}" --background\nTerminal=false\n')
    target.parent.mkdir(parents=True, exist_ok=True)
    temp = tempfile.NamedTemporaryFile(dir=target.parent, delete=False)
    try:
        with temp:
            temp.write(entry.encode())
        os.replace(temp.name, target)
    finally:
        Path(temp.name).unlink(missing_ok=True)
