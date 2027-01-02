"""Collect Media's library transfers and manage their download priority."""

import datetime as dt
import http.cookiejar
import http.client
import json
import os
import re
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import xml.etree.ElementTree as XML
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path

VOLUMES = Path('/srv/media-apps/volumes')
QBIT = 'http://127.0.0.1:9080/api/v2/'
PORT = {'radarr': 7878, 'sonarr': 8989}
LIBRARIES = {'radarr': {'data': 'Movies', 'data2': 'Movies 2'}, 'sonarr': {'data': 'TV Shows'}}
UNAVAILABLE = (OSError, http.client.HTTPException, ValueError, XML.ParseError, sqlite3.Error)


class LocalOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def _client():
    return urllib.request.build_opener(urllib.request.ProxyHandler({}), LocalOnly(),
                                       urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))


_qbit = _client()
_next_login = 0


def _torrents():
    global _next_login

    def read():
        with _qbit.open(QBIT + 'torrents/info', timeout=3) as response:
            return {item['hash'].lower(): item for item in json.load(response)}

    try:
        return read()
    except urllib.error.HTTPError as error:
        if error.code != 403 or time.monotonic() < _next_login:
            raise
    _next_login = time.monotonic() + 60
    db = VOLUMES / 'qbittorrent_radarr/radarr.db'
    with closing(sqlite3.connect(f'file:{db}?mode=ro', uri=True, timeout=1)) as connection:
        row = connection.execute("SELECT Settings FROM DownloadClients WHERE Implementation='QBittorrent' "
                                 "AND Enable=1 ORDER BY Id LIMIT 1").fetchone()
    if not row:
        return {}
    settings = json.loads(row[0])
    form = urllib.parse.urlencode({field: settings.get(field, '') for field in ('username', 'password')})
    with _qbit.open(QBIT + 'auth/login', data=form.encode(), timeout=3) as response:
        if response.read().strip() not in (b'', b'Ok.'):
            return {}
    return read()


def _records(app, since=None):
    key = XML.parse(VOLUMES / f'qbittorrent_{app}/config.xml').findtext('ApiKey')
    if not key:
        raise ValueError('Missing application key')
    client = _client()
    include = 'includeMovie=true' if app == 'radarr' else 'includeSeries=true&includeEpisode=true'

    def get(path):
        url = f'http://127.0.0.1:{PORT[app]}/api/v3/{path}&{include}'
        with client.open(urllib.request.Request(url, headers={'X-Api-Key': key}), timeout=4) as reply:
            return json.load(reply)

    if since:
        return get(f'history/since?date={since}&eventType=3')
    records = []
    while True:
        page = get(f'queue?pageSize=500&page={1 + len(records) // 500}')
        records.extend(page['records'])
        if len(records) >= page['totalRecords'] or len(page['records']) < 500:
            return records


def _copies(app):
    # Read progress from the open local input. Probing the destination on a NAS
    # can block until the whole file has been flushed.
    for entry in Path('/proc').iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            if (entry / 'comm').read_text().strip().lower() != app:
                continue
            descriptors = list((entry / 'fd').iterdir())
        except OSError:
            continue
        for fd in descriptors:
            try:
                path = os.readlink(fd)
                if not path.startswith('/downloads/') or Path(path).suffix.lower() not in (
                    '.mp4', '.mkv', '.m4v', '.ts', '.avi', '.webm', '.m2ts', '.mov'
                ):
                    continue
                info = dict(line.split(':', 1) for line in (entry / 'fdinfo' / fd.name).read_text().splitlines())
                if int(info['flags'], 8) & os.O_ACCMODE != os.O_RDONLY:
                    continue
                size = fd.stat().st_size
                if size > 0 and os.readlink(fd) == path:
                    yield path, size, min(size, int(info['pos']))
            except (OSError, ValueError, KeyError):
                continue


_samples = {}
HOLDS = {'capacity-hold', 'playback-hold', 'visionquest-hold', 'streaming-disk-guard'}


def _tags(torrent):
    return {tag.strip() for tag in torrent.get('tags', '').split(',')}


def _priority(torrent):
    if not isinstance(torrent.get('tags'), str) or torrent.get('amount_left', 0) <= 0:
        return None
    state = torrent.get('state', '').lower()
    tags = _tags(torrent)
    if state in ('pauseddl', 'stoppeddl'):
        if not HOLDS.intersection(tags):
            return None
    elif state not in ('downloading', 'forceddl', 'queueddl', 'metadl', 'forcedmetadl', 'stalleddl'):
        return None
    return 'priority' in tags


def _progress(record, torrent, copies, samples):
    state = torrent.get('state', '').lower()
    status = record.get('status', '').lower()
    tracked = record.get('trackedDownloadState', '').lower()
    if tracked == 'importing':
        root = (record.get('outputPath') or '').rstrip('/')
        match = [(path, size, pos) for path, size, pos in copies
                 if root and (path == root or path.startswith(root + '/'))]
        if len(match) != 1:
            return dict(stage='importing', size=0, left=0)
        path, size, position = match[0]
        now = time.monotonic()
        samples[path] = (now, position)
        then, previous = _samples.get(path, (now, position))
        result = dict(stage='importing', size=size, left=size - position)
        if 0 < now - then < 60 and previous <= position:
            speed = round((position - previous) / (now - then))
            result['speed'] = speed
            if speed:
                result['eta'] = round((size - position) / speed)
        return result

    size = max(0, int(torrent.get('size') or record.get('size') or 0))
    left = max(0, min(size, int(torrent.get('amount_left', record.get('sizeleft', size)))))
    if (record.get('trackedDownloadStatus', '').lower() in ('error', 'warning')
            or tracked in ('importfailed', 'failedpending', 'failed')
            or status in ('failed', 'warning') or state in ('error', 'missingfiles')):
        stage = 'blocked'
    elif state.startswith('checking') or state == 'moving':
        return dict(stage='checking', size=0, left=0)
    elif status == 'completed' or (size and not left) or tracked in ('importpending', 'imported'):
        stage = 'downloaded'
    elif state in ('pauseddl', 'stoppeddl') or (not state and status == 'paused'):
        stage = 'queued' if HOLDS.intersection(_tags(torrent)) else 'paused'
    elif state in ('queueddl', 'metadl', 'forcedmetadl') or (not state and status in ('queued', 'delay')):
        stage = 'queued'
    elif state == 'stalleddl' or status == 'downloadclientunavailable':
        stage = 'stalled'
    else:
        stage = 'downloading'
    result = dict(stage=stage, size=size, left=left)
    if stage == 'downloading' and torrent.get('dlspeed') is not None:
        result['speed'] = max(0, int(torrent['dlspeed']))
        if result['speed'] and 0 < torrent.get('eta', 0) < 8640000:
            result['eta'] = int(torrent['eta'])
    return result


def _rows(app, records, torrents, samples, history=False):
    media = 'movie' if app == 'radarr' else 'tv'
    groups = {}
    copies = list(_copies(app)) if any(r.get('trackedDownloadState') == 'importing' for r in records) else []
    for record in records:
        title = (record.get('movie' if media == 'movie' else 'series') or {}).get('tmdbId')
        if not isinstance(title, int) or title < 1:
            continue
        episode = record.get('episode') or {}
        if media == 'tv' and (episode.get('seasonNumber') is None or episode.get('episodeNumber') is None):
            continue
        download = (record.get('downloadId') or '').lower()
        # A season pack appears once per episode. A multi-episode
        # imported file can also have several history records.
        if history:
            if record.get('eventType') != 'downloadFolderImported':
                continue
            data = record['data']
            key = (title, data.get('fileId') or record['id'])
        else:
            key = (title, download or record['id'])
        if key not in groups:
            identity = f"bloom:{app}:{title}:{history}:{record['id']}"
            if history:
                root, _, name = (data.get('importedPath') or '').lstrip('/').partition('/')
                if root not in LIBRARIES[app] or not name:
                    continue
                path = f'/media/multimedia/{LIBRARIES[app][root]}/{name}'
                stamp = int(dt.datetime.fromisoformat(record['date'].replace('Z', '+00:00')).timestamp())
                progress = dict(stage='scanning', size=int(data.get('size') or 0), left=0, file=path, importedAt=stamp)
            else:
                torrent = torrents.get(download, {})
                progress = _progress(record, torrent, copies, samples)
                added = torrent.get('added_on')
                if re.fullmatch(r'[0-9a-f]{40}(?:[0-9a-f]{24})?', download) and isinstance(added, int) and added > 0:
                    # Queue IDs can be reused, even for a re-added copy of the same torrent.
                    identity += f':{download}:{added}'
                    priority = _priority(torrent)
                    if priority is not None and progress['stage'] in ('queued', 'downloading', 'stalled'):
                        progress.update(priority=priority, target=(download, added))
            identifier = uuid.uuid5(uuid.NAMESPACE_URL, identity)
            groups[key] = dict(mediaType=media, tmdbId=title, id=identifier.hex, **progress)
            resolution = ((record.get('quality') or {}).get('quality') or {}).get('resolution')
            if resolution in (480, 576, 720, 1080, 2160, 4320):
                groups[key]['quality'] = f'{resolution}p'
        if media == 'tv':
            part = {k: episode[k] for k in ('seasonNumber', 'episodeNumber')}
            parts = groups[key].setdefault('episodes', [])
            if part not in parts:
                parts.append(part)
    return list(groups.values())


def _transfer_key(record):
    return ((record.get('downloadId') or '').lower(), record.get('movieId'), record.get('episodeId'))


def collect():
    """Sample on one worker. A missing speed or a zero size means unknown."""
    since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=10)).strftime('%Y-%m-%dT%H:%M:%SZ')
    samples, rows, queues, imports = {}, [], {}, {}
    with ThreadPoolExecutor(max_workers=5) as pool:
        client = pool.submit(_torrents)
        feeds = {(app, date): pool.submit(_records, app, date) for date in (None, since) for app in PORT}
        try:
            torrents = client.result()
        except UNAVAILABLE:
            torrents = {}
        for (app, date), request in feeds.items():
            try:
                result = imports if date else queues
                result[app] = request.result()
            except UNAVAILABLE:
                continue
    if not queues:
        raise OSError('No download queues available')
    for app in PORT:
        history = imports.get(app, [])
        # The queue can lag behind the history. Remove only the imported
        # episodes, since a pack can still have other files to transfer.
        finished = {_transfer_key(r) for r in history if r.get('eventType') == 'downloadFolderImported'}
        pending = [r for r in queues.get(app, []) if not r.get('downloadId') or _transfer_key(r) not in finished]
        rows.extend(_rows(app, pending, torrents, samples))
        rows.extend(_rows(app, history, torrents, samples, history=True))
    _samples.clear()
    _samples.update(samples)
    return rows


def set_priority(identifier, enabled):
    """Resolve an opaque row against fresh queues. Leave holds and all other tags intact."""
    matches = [r for r in collect() if r['id'] == identifier and 'target' in r]
    if len(matches) != 1:
        return False
    download, added = matches[0]['target']
    # Queue discovery can take several seconds. Recheck the target immediately before writing.
    torrent = _torrents().get(download, {})
    current = _priority(torrent)
    if torrent.get('added_on') != added or current is None:
        return False
    if current == enabled:
        return True
    action = 'addTags' if enabled else 'removeTags'
    form = urllib.parse.urlencode({'hashes': download, 'tags': 'priority'})
    with _qbit.open(QBIT + 'torrents/' + action, data=form.encode(), timeout=3) as response:
        response.read()
    updated = _torrents().get(download, {})
    if updated.get('added_on') != added or not isinstance(updated.get('tags'), str) or (
            'priority' in _tags(updated)) != enabled:
        raise OSError('Could not verify priority')
    return True
