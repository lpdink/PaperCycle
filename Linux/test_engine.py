"""Offline integration tests using the real cache, JPEG decoder and serial Engine API."""

import io
import json
import os
import tempfile
import threading
import time
import unittest
from datetime import date, datetime, timedelta
from pathlib import Path
from unittest.mock import Mock, patch

from PIL import Image

if __package__:
    from . import bing, engine
else:
    import bing
    import engine


def jpeg(size=(128, 96)):
    data = io.BytesIO()
    Image.new('RGB', size, 'teal').save(data, format='JPEG')
    return data.getvalue()


class EngineTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.data = self.root / 'data'
        self.cache = self.data / 'BingDaily'
        self.library = self.root / '壁纸 #50%'
        self.library.mkdir()
        self.apply = Mock()
        self.now = datetime(2026, 12, 12, 12).timestamp()
        clock = patch.object(engine, 'time')
        clock.start().time.side_effect = lambda: self.now
        self.addCleanup(clock.stop)
        self.day = date(2026, 12, 12)
        self.image = jpeg()
        self.urlbase = '/th?id=OHR.Test'
        network = patch.object(bing, '_download', side_effect=self.download)
        self.network = network.start()
        self.addCleanup(network.stop)
        self.restart()

    def restart(self):
        if hasattr(self, 'engine'):
            self.engine.close()
        self.engine = engine.Engine(self.data, self.apply, 1440)
        self.addCleanup(self.engine.close)
        self.command = self.engine.dispatch
        self.state = self.engine.state
        self.engine.start()

    def download(self, url, limit):
        if '/HPImageArchive.aspx?' in url:
            item = dict(enddate=self.day.strftime('%Y%m%d'), urlbase=self.urlbase,
                        title='雪山', copyright='© Test')
            return json.dumps({'images': [item]}).encode()
        return self.image

    def finish(self):
        timeout = time.monotonic() + 5
        while self.engine._future is not None:
            if time.monotonic() >= timeout:
                self.fail('Bing worker did not finish')
            self.engine.tick()
            time.sleep(.001)
        return self.state()

    def fetch(self):
        self.command('dailyFetchNow')
        self.assertTrue(self.state()['dailyFetching'])
        return self.finish()

    def setting(self, key, value):
        self.command('setting', dict(key=key, value=value))

    def add(self, *paths):
        self.command('addFolders', [str(path) for path in paths])

    def file(self, name, data=None):
        path = self.library / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data or self.image)
        return str(path)

    def tick(self, seconds):
        self.now += seconds
        self.engine.tick()

    def test_bridge_defaults_validation_and_snapshot_isolation(self):
        state = self.state()
        self.assertEqual(json.loads(json.dumps(state)), state)
        self.assertEqual((state['platform'], state['mode']), ('linux', 'window'))
        self.assertEqual(state['intervalLabel'], '每 30 分钟')
        self.assertFalse(state['armed'])
        self.assertEqual(len(state['markets']), 8)
        self.assertEqual(state['settings']['dailyMarket'], 'zh-CN')
        self.assertEqual(state['settings']['dailyResolution'], 'uhd')
        for key, invalid in [('order', 'other'), ('intervalUnit', []), ('dailyMarket', '../'),
                             ('intervalValue', True), ('changeOnStart', 'false'), ('unknown', 1)]:
            self.setting(key, invalid)
        self.command('dailyMode', 'false')
        self.command('addFolders', [None, './relative', '/bad\0path'])
        self.command('toggleRun')
        self.assertIn('图库为空', self.state()['error'])
        self.command('dismissError')
        self.assertEqual(self.state(), state)
        state['settings']['launchAtLogin'] = True
        self.assertFalse(self.state()['settings']['launchAtLogin'])
        self.network.assert_not_called()

    def test_nested_natural_sort_dedup_filters_and_file_source(self):
        tiny = self.file('2.JPG')
        hd = self.file('10.jpg', jpeg((1080, 1600)))
        qhd = self.file('nested/图.jpg', jpeg((2000, 1440)))
        self.file('hidden.txt')
        self.file('.hidden.jpg')
        self.file('.hidden/1.jpg')
        self.file('invalid.jpg', b'not a photo')
        (self.library / 'alias.jpg').symlink_to(tiny)
        (self.library / 'loop').symlink_to(self.library)
        self.add(self.library, self.library, hd, self.library / 'nested', self.root / 'missing')
        state = self.state()
        self.assertEqual([i['p'] for i in state['images']], [tiny, hd, qhd])
        self.assertEqual([f['count'] for f in state['folders']], [3, 0, 0, 0])
        self.assertIn('missing', state['error'])
        self.command('removeFolder', state['folders'][-1]['id'])
        self.assertEqual(self.state()['error'], '')
        self.command('folderEnabled', dict(id=state['folders'][0]['id'], on=False))
        self.assertEqual([f['count'] for f in self.state()['folders']], [0, 1, 1])
        self.assertEqual(state['folders'][0]['count'], 3)
        for value, count in [('hd', 2), ('qhd', 1), ('uhd', 0), ('screen', 1), ('none', 2)]:
            self.setting('minResolution', value)
            self.assertEqual(self.state()['total'], count)
        Path(qhd).unlink()
        self.command('next')
        self.assertEqual(self.state()['total'], 1)
        self.apply.assert_called_once_with(hd)

    def test_full_gallery_and_same_count_replacement(self):
        for i in range(403):
            self.file(f'{i}.jpg')
        self.add(self.library)
        self.assertEqual(len(self.state()['images']), 403)
        Path(self.library / '402.jpg').rename(self.library / '403.jpg')
        self.command('rescan')
        self.assertEqual(self.state()['images'][-1]['n'], '403.jpg')

    def test_shuffle_rounds_history_previous_and_blacklist(self):
        paths = [self.file(f'{i}.jpg') for i in range(14)]
        self.add(self.library)
        for _ in range(56):
            self.command('next')
        shown = [call.args[0] for call in self.apply.call_args_list]
        for i in range(0, len(shown), len(paths)):
            self.assertCountEqual(shown[i:i+len(paths)], paths)
        self.assertTrue(all(a != b for a, b in zip(shown, shown[1:])))
        self.assertEqual(len(self.state()['history']), 12)
        self.assertTrue(self.state()['canPrev'])
        self.command('prev')
        self.assertEqual(self.state()['current'], shown[-2])
        self.command('blacklist')
        self.assertNotEqual(self.state()['current'], shown[-2])
        self.assertEqual(self.state()['blacklist'], [shown[-2]])
        self.assertEqual(self.state()['folders'][0]['count'], 13)
        self.command('unblacklist', shown[-2])
        self.assertEqual(self.state()['total'], 14)

    def test_rotation_interval_pause_resume_sleep_and_apply_failure(self):
        a, b = self.file('1.jpg'), self.file('2.jpg')
        self.add(self.library)
        self.setting('order', 'sequential')
        self.setting('intervalUnit', 'seconds')
        self.setting('intervalValue', 9999)
        self.assertEqual(self.state()['settings']['intervalValue'], 999)
        self.setting('intervalValue', -10)
        self.assertEqual(self.state()['settings']['intervalValue'], 1)
        self.command('toggleRun')
        self.assertEqual(self.state()['remaining'], 5)
        self.tick(3)
        self.command('toggleRun')
        self.tick(100)
        self.assertFalse(self.state()['running'])
        self.assertEqual(self.state()['remaining'], 2)
        self.assertAlmostEqual(self.state()['progress'], .6)
        self.command('toggleRun')
        self.apply.assert_called_once_with(a)
        self.tick(2)
        self.assertEqual(self.state()['current'], b)
        self.tick(7200)
        self.assertEqual(self.state()['current'], a)
        self.assertEqual(self.state()['changesToday'], 3)
        self.apply.side_effect = RuntimeError('desktop failed')
        self.tick(5)
        self.tick(1)
        self.assertEqual(self.apply.call_count, 4)
        self.assertIn('desktop failed', self.state()['error'])
        self.assertEqual(self.state()['current'], a)
        self.assertEqual(self.state()['changesToday'], 3)
        self.apply.side_effect = None
        self.command('toggleRun')
        self.command('set', b)
        self.assertEqual(self.state()['remaining'], 5)
        self.assertFalse(self.state()['running'])
        self.tick(86400)
        self.assertEqual(self.state()['changesToday'], 0)

    def test_restart_restores_state_and_honors_launch_options(self):
        a, b = self.file('1.jpg'), self.file('2.jpg')
        self.add(self.library)
        self.command('blacklistPath', b)
        self.command('set', a)
        self.setting('dailyMarket', 'ja-JP')
        self.setting('dailyResolution', '1080')
        self.setting('startOnLaunch', False)
        before = self.state()
        self.restart()
        for key in ('folders', 'blacklist', 'images', 'history', 'current', 'changesToday', 'settings'):
            self.assertEqual(self.state()[key], before[key])
        self.assertFalse(self.state()['running'])
        self.setting('startOnLaunch', True)
        self.setting('changeOnStart', False)
        self.restart()
        self.assertTrue(self.state()['running'])
        self.apply.assert_called_once_with(a)
        self.tick(1800)
        self.assertEqual(self.apply.call_count, 2)
        self.setting('changeOnStart', True)
        self.restart()
        self.assertEqual(self.apply.call_count, 3)
        self.network.assert_not_called()

    def test_manual_fetch_first_repeat_and_unbounded_daily_history(self):
        self.setting('startOnLaunch', False)
        state = self.fetch()
        first = state['daily']['path']
        self.assertFalse(state['dailyMode'])
        self.assertFalse(state['dailyFetching'])
        self.assertEqual(state['dailyError'], '')
        self.assertEqual(state['dailyHistory'], [dict(date=str(self.day), path=first, title='雪山')])
        self.assertEqual(state['images'], [dict(p=first, n=Path(first).name)])
        self.assertEqual(state['history'], [first])
        self.assertEqual(state['current'], first)
        self.assertEqual(state['changesToday'], 1)
        self.apply.assert_called_once_with(first)
        self.assertEqual(state['folders'][0]['count'], 1)
        self.assertTrue(state['folders'][0]['builtin'])
        self.command('removeFolder', state['folders'][0]['id'])
        self.assertEqual(self.state()['folders'], state['folders'])
        self.assertTrue(state['daily']['url'].startswith('https://cn.bing.com/th?'))
        self.assertTrue(state['daily']['url'].endswith('_UHD.jpg'))
        self.assertEqual(self.fetch()['total'], 1)
        self.assertEqual(self.apply.call_count, 2)
        self.assertEqual(sum('/th?' in call.args[0] for call in self.network.call_args_list), 1)
        for n in range(2, 15):
            self.day += timedelta(days=1)
            state = self.fetch()
            self.assertEqual(state['total'], n)
            self.assertEqual(state['folders'][0]['count'], n)
            self.assertEqual(len(state['dailyHistory']), n)
            self.assertEqual(state['dailyHistory'][0]['date'], str(self.day))
            self.assertEqual(state['current'], state['daily']['path'])
        self.assertEqual(len(state['history']), 12)
        self.command('dailySet', first)
        self.assertEqual(self.state()['current'], first)
        self.assertEqual(self.state()['daily'], state['daily'])
        self.restart()
        self.assertEqual(self.state()['dailyHistory'], state['dailyHistory'])
        self.assertEqual(self.state()['images'], state['images'])
        Path(first).unlink()
        self.command('rescan')
        self.assertEqual(self.state()['total'], 13)
        self.assertEqual(len(self.state()['dailyHistory']), 13)
        self.assertNotIn(first, self.state()['history'])
        self.assertEqual(self.state()['current'], '')

    def test_pool_exclusions_never_hide_fetch_or_bypass_disabled_parent(self):
        self.add(self.data)
        state = self.fetch()
        builtin = next(f for f in state['folders'] if f['builtin'])
        self.assertEqual([f['count'] for f in state['folders']], [0, 1])
        self.command('folderEnabled', dict(id=builtin['id'], on=False))
        self.day += timedelta(days=1)
        state = self.fetch()
        self.assertEqual([f['count'] for f in state['folders']], [0, 0])
        self.assertFalse(state['folders'][1]['enabled'])
        self.assertEqual(state['total'], 0)
        self.assertEqual(len(state['dailyHistory']), 2)
        path = state['daily']['path']
        self.assertEqual(state['current'], path)
        self.command('folderEnabled', dict(id=builtin['id'], on=True))
        self.command('blacklistPath', path)
        state = self.fetch()
        self.assertEqual(state['blacklist'], [path])
        self.assertEqual(state['total'], 1)
        self.assertEqual(state['current'], path)
        self.assertNotIn(path, [image['p'] for image in state['images']])
        self.command('unblacklist', path)
        self.assertEqual(self.state()['total'], 2)
        self.setting('minResolution', 'hd')
        state = self.fetch()
        self.assertEqual(state['total'], 0)
        self.assertEqual(len(state['dailyHistory']), 2)
        self.assertEqual(state['current'], path)

    def test_failed_apply_preserves_current_but_commits_gallery(self):
        a = self.file('local.jpg')
        self.add(a)
        self.command('set', a)
        self.apply.side_effect = RuntimeError('no desktop')
        state = self.fetch()
        path = state['daily']['path']
        self.assertEqual(state['dailyHistory'][0]['path'], path)
        self.assertIn(path, [i['p'] for i in state['images']])
        self.assertEqual(state['folders'][-1]['count'], 1)
        self.assertIn('应用失败', state['dailyError'])
        self.assertIn('no desktop', state['dailyError'])
        self.assertNotIn('取图失败', state['dailyError'])
        self.assertEqual(state['changesToday'], 1)
        self.assertEqual(state['current'], a)
        self.assertEqual(state['history'], [a])
        self.apply.side_effect = None
        self.command('dailySet', path)
        self.assertEqual(self.state()['dailyError'], '')
        self.assertEqual(self.state()['history'], [path, a])

    def test_invalid_archive_and_image_are_not_published_and_bad_cache_is_repaired(self):
        for invalid in (b'<html>', b'{"images": []}',
                        b'{"images":[{"urlbase":"/th?id=x","enddate":"20260231"}]}'):
            self.network.side_effect = None
            self.network.return_value = invalid
            self.assertIn('取图失败', self.fetch()['dailyError'])
        self.network.side_effect = self.download
        self.image = jpeg()[:-20]
        state = self.fetch()
        self.assertIn('取图失败', state['dailyError'])
        self.assertEqual(state['total'], 0)
        self.assertEqual(list(self.cache.iterdir()), [])
        self.apply.assert_not_called()
        self.image = jpeg()
        good = self.fetch()
        path = Path(good['current'])
        path.write_bytes(b'corrupt')
        self.assertEqual(self.fetch()['daily'], good['daily'])
        self.assertEqual(path.read_bytes(), self.image)
        self.assertEqual(self.network.call_count, 9)

    def test_offline_cached_history_midnight_and_retry(self):
        self.command('dailyMode', True)
        old = self.finish()
        self.assertEqual(old['remaining'], 43200)
        self.network.side_effect = OSError('offline')
        self.tick(43210)
        state = self.finish()
        self.assertIn('offline', state['dailyError'])
        self.assertEqual(state['remaining'], 1800)
        self.assertEqual(state['daily'], old['daily'])
        self.assertEqual(state['changesToday'], 0)
        self.assertEqual(state['current'], old['current'])
        self.tick(1799)
        self.assertEqual(self.network.call_count, 3)
        self.day += timedelta(days=1)
        self.network.side_effect = self.download
        self.tick(1)
        state = self.finish()
        self.assertEqual(state['dailyError'], '')
        self.assertEqual(state['remaining'], 86400 - 1810)
        self.assertEqual(state['changesToday'], 1)
        self.assertEqual(state['total'], 2)
        self.network.side_effect = OSError('still offline')
        self.restart()
        state = self.finish()
        self.assertTrue(state['dailyMode'])
        self.assertFalse(state['running'])
        self.assertEqual(len(state['dailyHistory']), 2)
        self.assertEqual(self.apply.call_count, 2)
        self.command('dailySet', old['current'])
        self.apply.assert_called_with(old['current'])
        self.command('dailyMode', False)
        self.command('toggleRun')
        state = self.fetch()
        self.assertNotIn('重试', state['dailyError'])
        self.tick(3600)
        self.assertEqual(self.network.call_count, 7)

    def test_daily_suspends_and_restores_both_running_and_paused(self):
        self.add(self.file('local.jpg'))
        self.command('toggleRun')
        for running in (True, False):
            self.tick(10)
            left = self.state()['remaining']
            self.command('dailyMode', True)
            self.assertFalse(self.state()['running'])
            self.finish()
            self.tick(2000)
            self.command('dailyMode', False)
            self.assertEqual(self.state()['running'], running)
            self.assertEqual(self.state()['remaining'], left)
            if running:
                self.command('toggleRun')
        self.assertEqual(self.apply.call_count, 3)

    def block_network(self):
        entered, release = threading.Event(), threading.Event()
        self.addCleanup(release.set)

        def wait(url, limit):
            entered.set()
            if not release.wait(4):
                raise TimeoutError('test download blocked')
            return self.download(url, limit)

        self.network.side_effect = wait
        self.command('dailyMode', True)
        self.assertTrue(entered.wait(2))
        self.assertTrue(self.state()['dailyFetching'])
        return release

    def test_late_result_after_mode_off_is_indexed_without_application(self):
        release = self.block_network()
        self.command('dailyMode', False)
        release.set()
        state = self.finish()
        self.assertFalse(state['dailyFetching'])
        self.assertFalse(state['dailyMode'])
        self.assertEqual(state['total'], 1)
        self.assertEqual(len(state['dailyHistory']), 1)
        self.assertEqual(state['history'], [])
        self.apply.assert_not_called()

    def test_latest_market_resolution_and_mode_win_in_flight(self):
        release = self.block_network()
        self.command('dailyMode', False)
        self.setting('dailyMarket', 'en-US')
        self.command('dailyMode', True)
        self.setting('dailyResolution', '1080')
        self.setting('dailyResolution', 'screen')
        self.command('dailyFetchNow')
        release.set()
        state = self.finish()
        self.assertEqual(state['daily']['market'], 'en-US')
        self.assertEqual(state['daily']['url'], 'https://www.bing.com/th?id=OHR.Test_1920x1080.jpg')
        self.assertTrue(state['current'].endswith('en-US-screen.jpg'))
        self.assertEqual(state['total'], 2)
        self.assertEqual(len(state['dailyHistory']), 2)
        self.apply.assert_called_once_with(state['current'])
        self.assertEqual(self.network.call_count, 4)
        self.setting('dailyResolution', 'uhd')
        self.assertTrue(self.finish()['daily']['url'].endswith('_UHD.jpg'))

    def test_later_selection_wins_over_inflight_download(self):
        a = self.file('manual.jpg')
        self.add(a)
        release = self.block_network()
        self.command('set', a)
        release.set()
        state = self.finish()
        self.assertEqual(state['current'], a)
        self.assertEqual(state['total'], 2)
        self.assertEqual(state['remaining'], 43200)
        self.apply.assert_called_once_with(a)

    def test_selection_after_market_switch_also_beats_queued_download(self):
        a = self.file('manual.jpg')
        self.add(a)
        release = self.block_network()
        self.setting('dailyMarket', 'de-DE')
        self.command('set', a)
        release.set()
        state = self.finish()
        self.assertEqual(state['daily']['market'], 'de-DE')
        self.assertEqual(state['total'], 3)
        self.assertEqual(state['current'], a)
        self.apply.assert_called_once_with(a)

    def test_shuffle_avoids_immediate_repeat_after_explicit_selection(self):
        a, b = self.file('a.jpg'), self.file('b.jpg')
        self.add(a, b)
        self.command('next')
        previous = self.state()['current']
        self.command('set', a if previous == b else b)
        self.command('next')
        self.assertEqual(self.state()['current'], previous)

    def test_offline_history_selection_preserves_fetch_error_and_retry(self):
        path = self.fetch()['current']
        self.network.side_effect = OSError('offline')
        self.command('dailyMode', True)
        self.assertIn('offline', self.finish()['dailyError'])
        self.command('dailySet', path)
        self.assertIn('offline', self.state()['dailyError'])
        self.assertEqual(self.state()['remaining'], 1800)

    def test_unreadable_or_invalid_config_aborts_before_autostart_and_writes(self):
        a = self.fetch()['current']
        self.setting('startOnLaunch', False)
        self.command('blacklistPath', a)
        self.apply.reset_mock()
        config = self.data / 'state.json'
        original = config.read_bytes()
        with patch.object(Path, 'read_text', side_effect=PermissionError('denied')):
            with self.assertRaisesRegex(RuntimeError, '读取设置失败.*denied'):
                self.restart()
        self.command('toggleRun')
        self.assertEqual(config.read_bytes(), original)
        self.apply.assert_not_called()
        for invalid in (b'{', b'[]', b'\xff'):
            config.write_bytes(invalid)
            with self.assertRaisesRegex(RuntimeError, '读取设置失败'):
                self.restart()
            self.command('rescan')
            self.assertEqual(config.read_bytes(), invalid)
            self.apply.assert_not_called()

    def test_blacklist_path_and_failed_replacement_preserve_applied_wallpaper(self):
        b = self.file('b.jpg')
        self.add(b)
        a = self.fetch()['current']
        self.apply.reset_mock()
        self.command('blacklistPath', a)
        self.apply.assert_not_called()
        self.assertEqual(self.state()['current'], a)
        self.assertEqual([i['p'] for i in self.state()['images']], [b])
        self.command('unblacklist', a)
        self.apply.side_effect = RuntimeError('denied')
        self.command('blacklist')
        self.apply.assert_called_once_with(b)
        state = self.state()
        self.assertIn('denied', state['error'])
        self.assertEqual([i['p'] for i in state['images']], [b])
        self.assertEqual((state['current'], state['history'], state['changesToday']), (a, [a], 1))

    def test_daily_blacklist_does_not_advance_or_resume_empty_pool(self):
        self.add(self.file('b.jpg'))
        self.command('toggleRun')
        self.command('dailyMode', True)
        a = self.finish()['current']
        self.apply.reset_mock()
        self.command('blacklist')
        self.assertEqual(self.state()['current'], a)
        self.assertEqual(self.state()['total'], 1)
        self.command('folderEnabled', dict(id=self.state()['folders'][0]['id'], on=False))
        self.command('dailyMode', False)
        self.assertFalse(self.state()['running'])
        self.assertEqual(self.state()['total'], 0)
        self.apply.assert_not_called()

    def test_empty_pool_stops_rotation_without_losing_current(self):
        a = self.file('a.jpg')
        self.add(a)
        self.command('toggleRun')
        self.setting('minResolution', 'hd')
        self.assertFalse(self.state()['running'])
        self.setting('minResolution', 'none')
        self.command('toggleRun')
        self.command('blacklist')
        self.assertFalse(self.state()['running'])
        self.assertEqual(self.state()['current'], a)
        self.assertEqual(self.state()['total'], 0)
        self.assertTrue(self.state()['error'])

    def test_sequential_skips_failure_and_resets_on_manual_selection(self):
        a, b, c = [self.file(name + '.jpg') for name in 'abc']
        self.add(self.library)
        self.setting('order', 'sequential')
        self.apply.side_effect = [None, RuntimeError('unsupported'), None, None, None]
        self.command('toggleRun')
        self.tick(1800)
        self.assertIn('unsupported', self.state()['error'])
        self.assertEqual(self.state()['history'], [a])
        self.assertEqual(self.state()['current'], a)
        self.tick(1800)
        self.assertEqual(self.state()['history'], [c, a])
        self.command('set', a)
        self.tick(1800)
        self.assertEqual([call.args[0] for call in self.apply.call_args_list], [a, b, c, a, b])

    def test_bing_apply_error_survives_successful_rotation_in_same_tick(self):
        a, b = self.file('a.jpg'), self.file('b.jpg')
        self.add(self.library)
        self.setting('order', 'sequential')
        self.command('toggleRun')
        self.apply.side_effect = [RuntimeError('Bing denied'), None, None]
        self.command('dailyFetchNow')
        self.engine._future.result(timeout=5)
        self.tick(1800)
        state = self.state()
        self.assertEqual(state['current'], b)
        self.assertEqual(state['history'], [b, a])
        self.assertEqual(state['changesToday'], 2)
        self.assertIn('Bing denied', state['dailyError'])
        self.command('set', state['daily']['path'])
        self.assertEqual(self.state()['dailyError'], '')

    def test_changed_source_keeps_original_and_reuses_each_version_after_restart(self):
        self.setting('startOnLaunch', False)
        original = self.fetch()
        old = Path(original['current'])
        self.assertEqual(old.name, '2026-12-12-zh-CN-uhd.jpg')
        first_bytes = old.read_bytes()
        self.urlbase += 'Blue'
        self.image = jpeg((200, 120))
        self.apply.side_effect = RuntimeError('denied')
        failed = self.fetch()
        new = Path(failed['daily']['path'])
        self.assertNotEqual(new, old)
        self.assertEqual(old.read_bytes(), first_bytes)
        self.assertEqual(new.read_bytes(), self.image)
        self.assertEqual(failed['current'], str(old))
        self.assertEqual(failed['history'], [str(old)])
        self.assertIn('denied', failed['dailyError'])
        self.assertCountEqual([item['path'] for item in failed['dailyHistory']], [str(old), str(new)])
        self.assertEqual(failed['total'], 2)
        self.apply.side_effect = None
        self.restart()
        self.assertEqual(self.state()['total'], 2)
        self.assertEqual(self.fetch()['current'], str(new))
        self.urlbase = '/th?id=OHR.Test'
        self.assertEqual(self.fetch()['current'], str(old))
        self.assertEqual(self.state()['daily'], original['daily'])
        self.assertEqual(sum('/th?' in c.args[0] for c in self.network.call_args_list), 2)

    def test_metadata_failure_never_publishes_unrecorded_image(self):
        self.setting('startOnLaunch', False)
        for count in (0, 1):
            sidecar = self.cache / f'{self.day}-zh-CN-uhd.json'
            sidecar.mkdir()
            state = self.fetch()
            self.assertIn('取图失败', state['dailyError'])
            self.assertFalse(sidecar.with_suffix('.jpg').exists())
            self.restart()
            self.assertEqual(self.state()['total'], count)
            self.assertEqual(len(self.state()['dailyHistory']), count)
            self.assertEqual(self.apply.call_count, count)
            sidecar.rmdir()
            state = self.fetch()
            self.assertEqual(state['total'], count + 1)
            self.assertEqual(len(state['dailyHistory']), count + 1)
            self.day += timedelta(days=1)

    def test_failed_jpeg_write_preserves_old_version_and_retry_downloads(self):
        old = self.fetch()
        current = Path(old['current'])
        data = current.read_bytes()
        self.urlbase += 'New'
        self.image = jpeg((90, 90))
        write = bing.atomic_write

        def fail_jpeg(path, content):
            if path.suffix == '.jpg':
                raise OSError('disk full')
            write(path, content)

        with patch.object(bing, 'atomic_write', side_effect=fail_jpeg):
            failed = self.fetch()
        self.assertIn('disk full', failed['dailyError'])
        self.assertEqual(failed['daily'], old['daily'])
        self.assertEqual(failed['dailyHistory'], old['dailyHistory'])
        self.assertEqual(current.read_bytes(), data)
        retry = self.fetch()
        self.assertNotEqual(retry['current'], str(current))
        self.assertEqual(Path(retry['current']).read_bytes(), self.image)
        self.assertEqual(retry['total'], 2)

    def test_download_finishing_mid_scan_is_published_as_one_snapshot(self):
        first = self.fetch()
        self.day += timedelta(days=1)
        release = self.block_network()
        read_infos = bing.cached_infos

        def finish_after_index(cache):
            infos = read_infos(cache)
            release.set()
            self.engine._future.result(timeout=5)
            return infos

        with patch.object(bing, 'cached_infos', side_effect=finish_after_index):
            self.command('rescan')
        self.assertEqual(self.state()['images'], first['images'])
        self.assertEqual(self.state()['dailyHistory'], first['dailyHistory'])
        state = self.finish()
        self.assertEqual(state['total'], 2)
        self.assertCountEqual([i['p'] for i in state['images']], [i['path'] for i in state['dailyHistory']])

    def test_manual_choice_after_mode_switch_survives_failed_pending_request(self):
        a = self.file('manual.jpg')
        self.add(a)
        release = self.block_network()
        self.command('dailyMode', False)
        self.command('dailyMode', True)
        self.command('set', a)
        self.image = b'bad jpeg'
        release.set()
        state = self.finish()
        self.assertIn('取图失败', state['dailyError'])
        self.assertEqual(state['remaining'], 43200)
        self.image = jpeg()
        self.tick(1800)
        self.assertEqual(self.finish()['current'], a)
        self.apply.assert_called_once_with(a)

    def test_midnight_inflight_request_indexes_both_days_and_applies_only_today(self):
        self.command('dailyMode', True)
        self.engine._future.result(timeout=5)
        self.day += timedelta(days=1)
        self.tick(43260)
        state = self.finish()
        self.assertEqual(state['total'], 2)
        self.assertEqual(state['daily']['date'], str(self.day))
        self.assertEqual(state['remaining'], 86340)
        self.apply.assert_called_once_with(state['daily']['path'])


# Explicit opt-in keeps discovery fully offline on build hosts.
if os.environ.get('PAPERCYCLE_LIVE_BING') == '1':
    class LiveBingTest(unittest.TestCase):
        def test_real_archive_and_cached_repeat(self):
            with tempfile.TemporaryDirectory() as temp:
                shown = []
                app = engine.Engine(Path(temp), shown.append, 1080)
                try:
                    app.start()
                    for attempt in range(2):
                        app.dispatch('dailyFetchNow')
                        deadline = time.monotonic() + 45
                        while app.state()['dailyFetching']:
                            self.assertLess(time.monotonic(), deadline)
                            time.sleep(.05)
                            app.tick()
                        state = app.state()
                        self.assertEqual(state['dailyError'], '')
                        self.assertEqual(state['daily']['date'], date.today().isoformat())
                        self.assertTrue(state['daily']['copyright'])
                        path = Path(state['daily']['path'])
                        self.assertEqual(path.parent, Path(temp) / 'BingDaily')
                        self.assertEqual(shown, [str(path)] * (attempt + 1))
                        self.assertEqual(state['current'], str(path))
                        self.assertEqual(state['history'], [str(path)])
                        self.assertEqual(state['total'], 1)
                        self.assertEqual(state['images'][0]['p'], str(path))
                        self.assertEqual(state['folders'][0]['count'], 1)
                        self.assertEqual(len(state['dailyHistory']), 1)
                        self.assertEqual(state['dailyHistory'][0]['path'], str(path))
                        if attempt == 0:
                            modified = path.stat().st_mtime_ns
                            with Image.open(path) as image:
                                image.load()
                                self.assertGreaterEqual(image.width, 1920)
                                print(path.name, image.size, state['daily']['title'])
                        else:
                            self.assertEqual(path.stat().st_mtime_ns, modified)
                finally:
                    app.close()
