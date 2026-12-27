"""PaperCycle's Linux state owner. All public calls run on the GTK host's serial worker."""

from __future__ import annotations

import json
import math
import os
import random
import re
import time
import uuid
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from pathlib import Path

from PIL import Image

if __package__:
    from . import bing
else:
    import bing


_UNITS = {'seconds': (1, '秒'), 'minutes': (60, '分钟'), 'hours': (3600, '小时'),
          'days': (86400, '天')}
_MIN_SIDE = {'none': 0, 'hd': 1080, 'qhd': 1440, 'uhd': 2160}
_OPTIONS = {'intervalUnit': _UNITS, 'order': ('shuffle', 'sequential'),
            'minResolution': (*_MIN_SIDE, 'screen'), 'dailyMarket': bing.MARKETS,
            'dailyResolution': bing.RESOLUTIONS}
_DEFAULTS = dict(intervalValue=30, intervalUnit='minutes', order='shuffle', minResolution='none',
                 startOnLaunch=True, changeOnStart=True, dailyMarket='zh-CN', dailyResolution='uhd')
_EXTENSIONS = {'.png', '.jpg', '.jpeg', '.heic', '.heif', '.webp', '.tiff', '.tif', '.bmp', '.gif', '.avif'}


def _setting(key, value):
    if key == 'intervalValue' and type(value) in (int, float) and math.isfinite(value):
        return max(1, min(999, value))
    if key in ('startOnLaunch', 'changeOnStart') and isinstance(value, bool):
        return value
    if isinstance(value, str) and value in _OPTIONS.get(key, ()):
        return value
    return None


def _path(value) -> str:
    if isinstance(value, str) and os.path.isabs(value) and '\0' not in value:
        return os.path.realpath(value)
    return ''


def _today():
    return datetime.fromtimestamp(time.time()).date()


def _midnight():
    # Use local calendar days so DST transitions don't move the next update.
    return datetime.combine(_today() + timedelta(days=1), datetime.min.time()).timestamp()


def _natural_key(path):
    return [int(part) if part.isdecimal() else part for part in re.split(r'(\d+)', path.casefold())]


def _files(source: str):
    if not os.path.isdir(source):
        yield source
        return
    for root, dirs, files in os.walk(source):
        dirs[:] = [name for name in dirs if not name.startswith('.')]
        for name in files:
            if not name.startswith('.') and Path(name).suffix.lower() in _EXTENSIONS:
                yield os.path.realpath(os.path.join(root, name))


def _eligible(path: str, minimum: int) -> bool:
    if Path(path).suffix.lower() not in _EXTENSIONS or not os.path.isfile(path):
        return False
    try:
        with Image.open(path) as image:
            return min(image.size) >= minimum
    except (OSError, ValueError, Image.DecompressionBombError):
        return False


class Engine:
    def __init__(self, data_dir: Path, apply: Callable[[str], None], screen_short_side: int):
        self._data = data_dir.resolve()
        self._cache = self._data / 'BingDaily'
        self._config = self._data / 'state.json'
        self._apply = apply
        self._screen = screen_short_side
        self._settings = _DEFAULTS.copy()
        self._folders = []
        self._blacklist = []
        self._images = []
        self._bag = []
        self._history = []
        self._current = ''
        self._sequence_cursor = ''
        self._day = _today()
        self._changes = 0
        self._error = ''
        self._scan_error = ''
        self._deadline = None
        self._paused = None
        self._resume_after_daily = False
        self._daily_mode = False
        self._daily_due = None
        self._fetch_error = self._daily_apply_error = self._failed_daily_path = ''
        self._daily = {}
        self._infos = []
        self._worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix='Bing')
        self._future = None
        self._active = None
        self._wanted = None
        self._auto_apply = False
        self._started = False
        self._closed = False

    def start(self):
        if self._started or self._closed:
            return
        self._load()
        self._cache.mkdir(parents=True, exist_ok=True)
        self._started = True
        self._scan()
        autostart = self._settings['startOnLaunch'] and bool(self._images)
        if self._daily_mode:
            self._resume_after_daily = autostart
            self._request_daily()
        elif autostart:
            self._toggle()
        self._save()

    def close(self):
        self._closed = True
        self._worker.shutdown(wait=True, cancel_futures=True)

    def _load(self):
        try:
            saved = json.loads(self._config.read_text(encoding='utf-8'))
            if not isinstance(saved, dict):
                raise ValueError('无效的配置')
        except FileNotFoundError:
            return
        except (OSError, ValueError) as exc:
            raise RuntimeError(f'读取设置失败：{self._config} · {exc}') from exc
        settings = saved.get('settings')
        if isinstance(settings, dict):
            for key in _DEFAULTS:
                value = _setting(key, settings.get(key))
                if value is not None:
                    self._settings[key] = value
        self._daily_mode = saved.get('dailyMode') is True
        folders = saved.get('folders')
        if isinstance(folders, list):
            for item in folders:
                if isinstance(item, dict):
                    path = str(self._cache) if item.get('builtin') else item.get('path')
                    self._add_folder(path, item.get('id'), item.get('enabled') is not False)
        for key, target in [('blacklist', self._blacklist), ('history', self._history)]:
            if isinstance(saved.get(key), list):
                for item in saved[key]:
                    path = _path(item)
                    if path and path not in target:
                        target.append(path)
        self._current = _path(saved.get('current'))
        if saved.get('day') == str(self._day) and type(saved.get('changesToday')) is int:
            self._changes = max(0, saved['changesToday'])

    def _save(self):
        saved = dict(settings=self._settings, folders=self._folders, blacklist=self._blacklist,
                     dailyMode=self._daily_mode, current=self._current, history=self._history,
                     day=str(self._day), changesToday=self._changes)
        try:
            bing.atomic_write(self._config, json.dumps(saved).encode())
        except OSError as exc:
            self._error = f'保存设置失败：{exc}'

    def _add_folder(self, raw, identity=None, enabled=True):
        path = _path(raw)
        if not path or any(f['path'] == path for f in self._folders):
            return
        if not isinstance(identity, str) or not identity:
            identity = str(uuid.uuid4())
        builtin = path == str(self._cache)
        name = 'Bing 每日壁纸' if builtin else Path(path).name or path
        self._folders.append(dict(id=identity, path=path, enabled=enabled, name=name,
                                  builtin=builtin, count=0))

    def _scan(self):
        self._infos = bing.cached_infos(self._cache)
        if self._infos:
            self._add_folder(str(self._cache))
        self._daily = next((i for i in self._infos if i['path'] == self._daily.get('path')),
                           self._infos[0] if self._infos else {})
        minimum = _MIN_SIDE.get(self._settings['minResolution'], self._screen)
        seen = set(self._blacklist)
        missing = []
        images = []
        for folder in sorted(self._folders, key=lambda f: not f['builtin']):
            folder['count'] = 0
            if not folder['enabled']:
                continue
            root = folder['path']
            if not os.path.exists(root) or not os.access(root, os.R_OK):
                missing.append(folder['name'])
                continue
            before = len(images)
            # Use the same cache snapshot as dailyHistory, including during downloads.
            files = (i['path'] for i in self._infos) if folder['builtin'] else _files(root)
            for path in sorted(files, key=_natural_key):
                # Parent folders and file aliases cannot bypass a disabled Bing source.
                if path in seen or (not folder['builtin'] and path.startswith(str(self._cache) + '/')):
                    continue
                seen.add(path)
                if _eligible(path, minimum):
                    images.append(path)
            folder['count'] = len(images) - before
        self._scan_error = '无法访问图片源：' + '、'.join(missing) if missing else ''
        if images != self._images:
            self._bag.clear()
        self._images = images
        if not images and self._deadline is not None:
            self._deadline = None
            self._scan_error = self._scan_error or '图库为空，已停止轮换'
        self._history = [p for p in self._history if os.path.isfile(p)][:24]
        if self._current not in self._history:
            self._current = ''

    @property
    def _interval(self):
        unit = self._settings['intervalUnit']
        return max(5, self._settings['intervalValue'] * _UNITS[unit][0])

    def _rotation_left(self):
        return max(0, self._deadline - time.time()) if self._deadline is not None else self._paused

    def _toggle(self):
        if self._daily_mode:
            return
        if self._deadline is not None:
            self._paused = self._rotation_left()
            self._deadline = None
            return
        if not self._images:
            self._scan()
            if not self._images:
                self._error = '图库为空，请先添加可用的图片源'
                return
        self._error = ''
        fresh = self._paused is None
        self._deadline = time.time() + (self._interval if fresh else self._paused)
        self._paused = None
        if fresh and self._settings['changeOnStart']:
            self._advance()

    def _record(self, path):
        self._current = path
        self._sequence_cursor = ''
        if path in self._bag:
            self._bag.remove(path)
        self._history = [path] + [p for p in self._history if p != path][:23]
        self._reset_day()
        self._changes += 1
        if self._deadline is not None:
            self._deadline = time.time() + self._interval
        elif not self._daily_mode:
            self._paused = self._interval

    def _show(self, path, *, daily=False):
        try:
            if not os.path.isfile(path):
                self._scan()
                raise FileNotFoundError('文件不存在')
            self._apply(path)
        except Exception as exc:  # desktop backends report failures through the callback
            message = f'{Path(path).name} · {exc}'
            if daily:
                self._failed_daily_path = path
                self._daily_apply_error = f'每日壁纸应用失败：{message}'
            else:
                self._error = f'设置壁纸失败：{message}'
            return
        self._error = ''
        if path == self._failed_daily_path:
            self._daily_apply_error = self._failed_daily_path = ''
        self._record(path)

    def _advance(self):
        if any(not os.path.isfile(path) for path in self._images):
            self._scan()
        if not self._images:
            self._error = '没有可用的图片，请先添加文件夹并扫描'
            self._deadline = None
            return
        if self._settings['order'] == 'sequential':
            # Move past unsupported files without treating the attempt as an applied image.
            after = self._sequence_cursor if self._sequence_cursor in self._images else self._current
            i = self._images.index(after) + 1 if after in self._images else 0
            path = self._images[i % len(self._images)]
            self._sequence_cursor = path
        else:
            if not self._bag:
                self._bag = self._images.copy()
                random.shuffle(self._bag)
            if len(self._bag) > 1 and self._bag[-1] == self._current:
                self._bag[-1], self._bag[0] = self._bag[0], self._bag[-1]
            path = self._bag.pop()
        self._show(path)

    def _reset_day(self):
        today = _today()
        if self._day != today:
            self._day = today
            self._changes = 0

    def _set_daily_mode(self, enabled):
        if self._daily_mode == enabled:
            return
        self._daily_mode = enabled
        if enabled:
            self._resume_after_daily = self._deadline is not None
            self._paused = self._rotation_left()
            self._deadline = None
            self._request_daily()
        else:
            self._wanted = None
            self._daily_due = None
            self._fetch_error = ''
            if self._resume_after_daily:
                delay = self._interval if self._paused is None else self._paused
                self._deadline = time.time() + delay if self._images else None
                self._paused = None
            self._resume_after_daily = False

    def _request_daily(self):
        # Keep only the most recent intent. A matching in-flight download can serve it.
        self._auto_apply = True
        self._fetch_error = self._daily_apply_error = self._failed_daily_path = ''
        self._daily_due = None
        self._submit_daily()

    def _submit_daily(self):
        self._wanted = (self._settings['dailyMarket'], self._settings['dailyResolution'], _today())
        if self._future is None:
            self._active = self._wanted
            market, resolution, _ = self._active
            self._future = self._worker.submit(bing.fetch, self._cache, market, resolution, self._screen)

    def _finish_daily(self):
        future, key = self._future, self._active
        self._future = self._active = None
        try:
            path = future.result()
            failure = ''
        except Exception as exc:
            path, failure = '', str(exc)

        # Reconcile every completed write, even a stale download or a failed sidecar write.
        # Publish gallery/counts/history independently of whether the desktop accepts it.
        self._scan()
        if self._wanted is None:
            return
        if key != self._wanted or key[2] != _today():
            self._submit_daily()
            return
        self._wanted = None
        info = next((item for item in self._infos if item['path'] == path), None)
        if not info:
            self._fetch_error = 'Bing 取图失败：' + (failure or '无法读取缓存')
            if self._daily_mode:
                # A manual selection supersedes the in-flight request, including its retry.
                self._daily_due = _midnight()
                if self._auto_apply:
                    self._daily_due = min(time.time() + 1800, self._daily_due)
                    self._fetch_error += ' · 30 分钟内重试'
            return
        self._daily = info
        if self._daily_mode:
            self._daily_due = _midnight()
        if self._auto_apply:
            self._show(path, daily=True)

    def tick(self):
        if self._closed or not self._started:
            return
        self._reset_day()
        if self._future is not None and self._future.done():
            self._finish_daily()
            self._save()
        if self._daily_mode:
            if self._daily_due is not None and time.time() >= self._daily_due:
                self._request_daily()
        elif self._deadline is not None and time.time() >= self._deadline:
            # A failed desktop command must not be retried on every one-second tick.
            self._deadline = time.time() + self._interval
            self._advance()
            self._save()

    def _change_setting(self, key, raw):
        if not isinstance(key, str) or key not in _DEFAULTS:
            return
        value = _setting(key, raw)
        if value is None or value == self._settings[key]:
            return
        old_interval = self._interval
        self._settings[key] = value
        if old_interval != self._interval:
            if self._deadline is not None:
                self._deadline = time.time() + self._interval
            if self._paused is not None:
                self._paused = min(self._paused, self._interval)
        if key == 'order':
            self._sequence_cursor = ''
            self._bag.clear()
        elif key == 'minResolution':
            self._scan()
        elif key in ('dailyResolution', 'dailyMarket'):
            if self._daily_mode:
                self._request_daily()
            else:
                self._wanted = None
                self._fetch_error = ''

    def dispatch(self, cmd: str, arg=None):
        if self._closed or not self._started:
            return
        if cmd == 'setting' and isinstance(arg, dict):
            self._change_setting(arg.get('key'), arg.get('value'))
        elif cmd == 'dailyMode' and isinstance(arg, bool):
            self._set_daily_mode(arg)
        elif cmd == 'dailyFetchNow':
            self._request_daily()
        elif cmd == 'toggleRun':
            self._toggle()
        elif cmd in ('next', 'prev', 'set', 'dailySet'):
            if cmd == 'next' and not self._daily_mode:
                self._advance()
            elif cmd == 'prev' and self._current and len(self._history) > 1:
                self._show(self._history[1])
            elif cmd == 'set' and (arg in self._images or arg in self._history):
                self._show(arg)
            elif cmd == 'dailySet' and any(i['path'] == arg for i in self._infos):
                self._show(arg, daily=True)
            else:
                return
            # A later explicit selection wins over a slow response.
            self._auto_apply = False
        elif cmd == 'addFolders' and isinstance(arg, list):
            for path in arg:
                self._add_folder(path)
            self._scan()
        elif cmd == 'removeFolder':
            self._folders = [f for f in self._folders if f['builtin'] or f['id'] != arg]
            self._scan()
        elif cmd == 'folderEnabled' and isinstance(arg, dict) and isinstance(arg.get('on'), bool):
            for folder in self._folders:
                if folder['id'] == arg.get('id'):
                    folder['enabled'] = arg['on']
            self._scan()
        elif cmd in ('blacklist', 'blacklistPath'):
            path = self._current if cmd == 'blacklist' else _path(arg)
            if path and path not in self._blacklist:
                self._blacklist.append(path)
                self._scan()
            if path and cmd == 'blacklist' and not self._daily_mode:
                self._auto_apply = False
                self._advance()
        elif cmd == 'unblacklist':
            if arg in self._blacklist:
                self._blacklist.remove(arg)
                self._scan()
        elif cmd == 'rescan':
            self._scan()
        elif cmd == 'dismissError':
            self._error = self._scan_error = ''
            self._daily_apply_error = self._failed_daily_path = ''
        else:
            return
        self._save()

    def state(self) -> dict:
        running = self._deadline is not None
        fetching = self._wanted is not None
        if self._daily_mode:
            left = max(0, self._daily_due - time.time()) if self._daily_due is not None else None
            period = 86400
            status = '每日模式 · 取图中' if fetching else '每日模式'
        else:
            left = self._rotation_left()
            period = self._interval
            status = '运行中' if running else '已暂停'
        unit = _UNITS[self._settings['intervalUnit']][1]
        interval = self._settings['intervalValue']
        current = Path(self._current)
        return dict(
            platform='linux', mode='window', running=running, armed=self._daily_mode or left is not None,
            statusText=status, remaining=left or 0,
            progress=0 if left is None else max(0, min(1, 1 - left / period)),
            intervalLabel=f'每 {interval:g} {unit}',
            settings=dict(self._settings, launchAtLogin=False, allScreens=True, fillMode='fill',
                          fillColorHex=0x0A0F1E, showCountdown=False, pauseWhileMirroring=False),
            folders=[f.copy() for f in self._folders],
            images=[dict(p=p, n=os.path.basename(p)) for p in self._images], total=len(self._images),
            current=self._current, currentName=current.name, currentDir=current.parent.name,
            history=self._history[:12], blacklist=self._blacklist.copy(), scanning=False,
            error=self._error or self._scan_error, changesToday=self._changes,
            canPrev=bool(self._current and len(self._history) > 1),
            dailyMode=self._daily_mode, dailyFetching=fetching,
            dailyError=' · '.join(filter(None, (self._fetch_error, self._daily_apply_error))),
            daily=self._daily.copy(), markets=list(bing.MARKETS),
            dailyHistory=[dict(date=i['date'], path=i['path'], title=i['title']) for i in self._infos],
        )
