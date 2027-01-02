"""Authenticated companion for the native server downloads page on Media."""
import http.client
import json
import os
import re
import sqlite3
import threading
import time
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import collector

HOSTING = Path('/srv/media-apps/hosting')
SEERR = HOSTING / 'seerr/config/db/db.sqlite3'
LIBRARY = HOSTING / 'jellyfin/config/data/jellyfin.db'


def database(path):
    return closing(sqlite3.connect(f'file:{path}?mode=ro', uri=True, timeout=1))


def jellyfin(auth, path):
    with closing(http.client.HTTPConnection('127.0.0.1', 8096, timeout=4)) as client:
        client.request('GET', path, headers={'Authorization': auth, 'Accept': 'application/json'})
        response = client.getresponse()
        if response.status in (401, 403, 404):
            return None
        if response.status != 200:
            raise OSError('Jellyfin unavailable')
        return json.load(response)


def access(user, db):
    """Resolve identity from Jellyfin, then check request ownership by media type and season."""
    policy = user.get('Policy') or {}
    uid = user.get('Id', '').replace('-', '').lower()
    if not re.fullmatch('[0-9a-f]{32}', uid) or policy.get('IsDisabled') is not False:
        raise PermissionError()
    matches = db.execute("SELECT id, permissions FROM user WHERE lower(replace(jellyfinUserId,'-',''))=?", (uid,)).fetchall()
    if len(matches) != 1:
        raise PermissionError()
    account, permissions = matches[0]
    unrestricted = policy.get('EnableAllFolders') is True and policy.get('MaxParentalRating') is None and not any(
        policy.get(k) for k in ('BlockedTags', 'AllowedTags', 'BlockedMediaFolders', 'BlockUnratedItems'))
    if unrestricted and (permissions or 0) & (2 | 16):
        return None
    return set(db.execute("""
        SELECT m.mediaType, m.tmdbId, s.seasonNumber
        FROM media_request r JOIN media m ON m.id=r.mediaId
        LEFT JOIN season_request s ON r.id=s.requestId
        WHERE r.requestedById=? AND r.status IN (2,5) AND r.type=m.mediaType
          AND (r.type='movie' OR (s.status IN (2,5) AND s.seasonNumber IS NOT NULL))
    """, (account,)))


def visible(row, scope):
    if scope is None:
        return True
    kind, number = row['mediaType'], row['tmdbId']
    if kind == 'movie':
        return (kind, number, None) in scope
    parts = row.get('episodes')
    return kind == 'tv' and bool(parts) and all((kind, number, part['seasonNumber']) in scope for part in parts)


def public(row):
    # Do not pass through internal paths or attributes from the upstream services.
    result = {k: row[k] for k in ('id', 'mediaType', 'tmdbId', 'stage', 'size', 'left', 'eta', 'speed', 'quality') if k in row}
    if 'episodes' in row:
        result['episodes'] = [{k: part[k] for k in ('seasonNumber', 'episodeNumber')} for part in row['episodes']]
    return result


_lock = threading.Lock()
_sample = None


def snapshot():
    global _sample
    with _lock:
        if _sample and time.monotonic() - _sample[0] < 2:
            return _sample[1]
        rows = collector.collect()
        if any('file' in row for row in rows):
            with database(LIBRARY) as db:
                for row in rows:
                    if 'file' not in row or not row['size']:
                        continue
                    item = db.execute('SELECT Id FROM BaseItems WHERE Path=? AND Size=? AND IsVirtualItem=0 LIMIT 1',
                                      (row['file'], row['size'])).fetchone()
                    if item:
                        row['item'] = item[0].replace('-', '')
        _sample = time.monotonic(), rows
        return rows


def scope_for(auth):
    if not auth or not auth.startswith('MediaBrowser ') or len(auth) > 4096 or '\n' in auth or '\r' in auth:
        raise PermissionError()
    user = jellyfin(auth, '/Users/Me')
    if not user:
        raise PermissionError()
    with database(SEERR) as db:
        return access(user, db)


def transfers(auth):
    scope = scope_for(auth)
    if scope == set():
        return []
    results = []
    for row in snapshot():
        if not visible(row, scope):
            continue
        result = public(row)
        if 'item' in row:
            if scope is not None and not jellyfin(auth, '/Items/' + row['item']):
                continue
            result['stage'] = 'ready'
        elif scope is None and 'priority' in row:
            result['priority'] = row['priority']
        results.append(result)
    return results


def change_priority(auth, identifier, enabled):
    global _sample
    if scope_for(auth) is not None:
        return 403
    with _lock:
        _sample = None
        return 204 if collector.set_priority(identifier, enabled) else 404


class Handler(BaseHTTPRequestHandler):
    timeout = 8

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != '/bloom/transfers':
            self.reply(404)
            return
        try:
            rows = transfers(self.headers.get('Authorization'))
        except PermissionError:
            self.reply(401)
        except (OSError, http.client.HTTPException, sqlite3.Error, ValueError, KeyError, TypeError):
            self.reply(503)
        else:
            self.reply(200, rows)

    def do_PUT(self):
        match = re.fullmatch(r'/bloom/transfers/([0-9a-f]{32})/priority/([01])', self.path)
        if not match:
            self.reply(404)
            return
        if 'Transfer-Encoding' in self.headers or self.headers.get_all('Content-Length', []) not in ([], ['0']):
            self.reply(400)
            return
        try:
            status = change_priority(self.headers.get('Authorization'), match[1], match[2] == '1')
        except PermissionError:
            status = 401
        except (OSError, http.client.HTTPException, sqlite3.Error, ValueError, KeyError, TypeError):
            status = 503
        self.reply(status)

    def reply(self, code, rows=None):
        body = json.dumps(rows, separators=(',', ':')).encode() if rows is not None else b''
        self.send_response(code)
        self.send_header('Cache-Control', 'private, no-store')
        if code != 204:
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == '__main__':
    ThreadingHTTPServer((os.environ.get('BLOOM_BIND', '127.0.0.1'), 8766), Handler).serve_forever()
