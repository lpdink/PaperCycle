"""Bing archive and disk cache. Only fetch() needs a network connection."""

from __future__ import annotations

import hashlib
import io
import json
import os
import tempfile
import urllib.request
from datetime import date
from pathlib import Path

from PIL import Image

MARKETS = ('zh-CN', 'en-US', 'ja-JP', 'en-GB', 'de-DE', 'fr-FR', 'en-IN', 'pt-BR')
RESOLUTIONS = ('uhd', '1080', 'screen')
_USER_AGENT = ('Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
               '(KHTML, like Gecko) Chrome/126.0 Safari/537.36')


def atomic_write(path: Path, data: bytes) -> None:
    # Hidden temp files stay out of the gallery even during a concurrent rescan.
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix='.pc-', delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.close()
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def _download(url: str, limit: int) -> bytes:
    request = urllib.request.Request(url, headers={'User-Agent': _USER_AGENT})
    with urllib.request.urlopen(request, timeout=15) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise ValueError('Bing 响应过大')
    return data


def _valid_jpeg(source) -> bool:
    try:
        with Image.open(source, formats=['JPEG']) as image:
            if image.width * image.height > 36_000_000:
                return False
            image.load()  # JPEG verify() alone does not catch truncated image data.
            return True
    except (OSError, ValueError, Image.DecompressionBombError):
        return False


def _version(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()[:16]


def _read_info(sidecar: Path) -> dict | None:
    """Derive the local path from the sidecar, including after a data-dir move."""
    try:
        info = json.loads(sidecar.read_text(encoding='utf-8'))
        path = sidecar.with_suffix('.jpg')
        if not isinstance(info, dict) or path.is_symlink() or not path.is_file():
            return None
        day = date.fromisoformat(info['date']).isoformat()
        if not all(isinstance(info.get(k), str) for k in ('title', 'copyright', 'sourceURL')):
            return None
        stem = sidecar.stem.removesuffix('-' + _version(info['sourceURL']))
        if info['market'] not in MARKETS or stem not in {
            f"{day}-{info['market']}-{res}" for res in RESOLUTIONS
        }:
            return None
        return dict(date=day, market=info['market'], title=info['title'],
                    copyright=info['copyright'], url=info['sourceURL'], path=str(path))
    except (OSError, KeyError, TypeError, ValueError):
        return None


def cached_infos(cache: Path) -> list[dict]:
    entries = []
    for sidecar in cache.glob('*.json'):
        info = _read_info(sidecar)
        if info:
            try:
                entries.append((info['date'], sidecar.stat().st_mtime_ns, info['path'], info))
            except OSError:
                continue
    return [entry[-1] for entry in sorted(entries, reverse=True)]


def fetch(cache: Path, market: str, resolution: str, screen_short_side: int) -> str:
    """Resolve the market's date, reuse matching bytes, and return the cached path."""
    if market not in MARKETS or resolution not in RESOLUTIONS:
        raise ValueError('无效的 Bing 地区或分辨率')
    host = 'https://cn.bing.com' if market == 'zh-CN' else 'https://www.bing.com'
    archive = (f'{host}/HPImageArchive.aspx?format=js&idx=0&n=1&pid=hp&FORM=BEHPTB'
               f'&uhd=1&uhdwidth=3840&uhdheight=2160&setmkt={market}&setlang=en')
    raw = _download(archive, 1024 * 1024)
    try:
        entry = json.loads(raw)['images'][0]
        basic = entry['enddate']
        base = entry['urlbase']
        if len(basic) != 8 or not basic.isdigit() or not base.startswith('/th?id='):
            raise ValueError
        day = date(int(basic[:4]), int(basic[4:6]), int(basic[6:])).isoformat()
    except (KeyError, IndexError, AttributeError, TypeError, ValueError) as exc:
        raise ValueError('Bing 接口响应解析失败') from exc

    uhd = resolution == 'uhd' or (resolution == 'screen' and screen_short_side >= 2160)
    url = host + base + ('_UHD.jpg' if uhd else '_1920x1080.jpg')
    path = cache / f'{day}-{market}-{resolution}.jpg'
    # The first URL owns the legacy name. Further versions keep their own stable
    # path so the desktop, recent history and WebKit previews retain the old bytes.
    versioned = path.with_name(f'{path.stem}-{_version(url)}.jpg')
    previous = _read_info(path.with_suffix('.json'))
    if (not previous or previous['url'] != url) and (path.exists() or versioned.exists()):
        path = versioned
        previous = _read_info(path.with_suffix('.json'))
        if path.exists() and (not previous or previous['url'] != url):
            raise FileExistsError(f'缓存文件来源不匹配：{path.name}')

    sidecar = path.with_suffix('.json')
    data = None
    if not previous or not _valid_jpeg(path):
        data = _download(url, 32 * 1024 * 1024)
        if not _valid_jpeg(io.BytesIO(data)):
            raise ValueError('Bing 图片无效或不完整')
    info = dict(date=day, market=market, sourceURL=url, path=str(path),
                title=entry.get('title') or '', copyright=entry.get('copyright') or '')
    if not isinstance(info['title'], str) or not isinstance(info['copyright'], str):
        raise ValueError('Bing 图片信息无效')
    # Publish JPEG last. Readers require the pair, so a metadata write failure
    # can never expose an unrecorded download to rotation.
    new_sidecar = not sidecar.exists()
    atomic_write(sidecar, json.dumps(info, ensure_ascii=False).encode())
    if data is not None:
        try:
            atomic_write(path, data)
        except OSError:
            if new_sidecar:
                sidecar.unlink(missing_ok=True)
            raise
    return str(path)
