import sqlite3
import unittest
from unittest.mock import patch

import server


class AccessTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE user (id, jellyfinUserId, permissions);
            CREATE TABLE media (id, mediaType, tmdbId);
            CREATE TABLE media_request (id, mediaId, requestedById, status, type);
            CREATE TABLE season_request (requestId, seasonNumber, status);
            INSERT INTO user VALUES (1, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 2),
                                    (2, 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 160);
            INSERT INTO media VALUES (1, 'movie', 10), (2,'tv',10), (3,'movie',20), (4,'movie',30);
            INSERT INTO media_request VALUES (1,1,1,5,'movie'), (2,2,2,2,'tv'), (3,3,2,5,'movie'), (4,4,2,1,'movie');
            INSERT INTO season_request VALUES (2,1,2), (2,2,3);
        """)

    def user(self, char, **policy):
        return dict(Id=char * 32, Policy={'EnableAllFolders': True, 'IsDisabled': False, **policy})

    def test_approved_own_title_kind_and_all_seasons(self):
        scope = server.access(self.user('b'), self.db)
        self.assertEqual(scope, {('movie', 20, None), ('tv', 10, 1)})
        self.assertFalse(server.visible(dict(mediaType='movie', tmdbId=10), scope))
        tv = dict(mediaType='tv', tmdbId=10, episodes=[dict(seasonNumber=1)])
        self.assertTrue(server.visible(tv, scope))
        tv['episodes'].append(dict(seasonNumber=2))
        self.assertFalse(server.visible(tv, scope))
        self.assertFalse(server.visible(dict(mediaType='tv', tmdbId=10), scope))

    def test_manager_and_policy_changes(self):
        self.assertIsNone(server.access(self.user('a'), self.db))
        for flag in [dict(EnableAllFolders=False), dict(BlockedTags=['x']), dict(MaxParentalRating=0)]:
            self.assertEqual(server.access(self.user('a', **flag), self.db), {('movie', 10, None)})
        self.db.execute('UPDATE user SET permissions=32')
        self.assertIsNotNone(server.access(self.user('a'), self.db))
        for who in [self.user('a', IsDisabled=True), self.user('c'), {}, self.user('')]:
            with self.assertRaises(PermissionError):
                server.access(who, self.db)

    @patch.object(server, 'snapshot')
    @patch.object(server, 'jellyfin')
    def test_auth_before_data_and_no_leaked_fields(self, jellyfin, snapshot):
        jellyfin.return_value = None
        for auth in [None, '', 'MediaBrowser Token="invalid"']:
            with self.assertRaises(PermissionError):
                server.transfers(auth)
        snapshot.assert_not_called()
        snapshot.return_value = [dict(id='one', mediaType='movie', tmdbId=20, stage='scanning',
                                      file='/private', item='abc', title='secret', left=0, size=20),
                                 dict(mediaType='movie', tmdbId=10, id='other')]
        with patch.object(server, 'database', return_value=self.db):
            jellyfin.side_effect = [self.user('b'), None, self.user('b'), {'Id': 'abc'}]
            self.assertEqual(server.transfers('MediaBrowser test'), [])
            self.assertEqual(server.transfers('MediaBrowser test'), [
                dict(id='one', mediaType='movie', tmdbId=20, stage='ready', left=0, size=20)])

    @patch.object(server, 'snapshot')
    @patch.object(server, 'jellyfin')
    def test_priority_visible_only_to_unrestricted_manager(self, jellyfin, snapshot):
        row = dict(id='one', mediaType='movie', tmdbId=20, stage='queued')
        snapshot.return_value = [dict(row, priority=False, target=('private', 1))]
        with patch.object(server, 'database', return_value=self.db):
            jellyfin.return_value = self.user('a')
            self.assertEqual(server.transfers('MediaBrowser test'), [dict(row, priority=False)])
            jellyfin.return_value = self.user('b')
            self.assertEqual(server.transfers('MediaBrowser test'), [row])
            self.db.execute('UPDATE user SET permissions=16')
            jellyfin.return_value = self.user('b', AllowedTags=['family'])
            self.assertEqual(server.transfers('MediaBrowser test'), [row])

    @patch.object(server.collector, 'set_priority')
    @patch.object(server, 'jellyfin')
    def test_priority_reauthorizes_before_discovery(self, jellyfin, change):
        auth = 'MediaBrowser test'
        with patch.object(server, 'database', return_value=self.db), patch.object(server, '_sample', (1, [])):
            for user in (None, self.user('a', IsDisabled=True), self.user('c')):
                jellyfin.return_value = user
                with self.assertRaises(PermissionError):
                    server.change_priority(auth, 'one', True)
            for user in (self.user('b'), self.user('a', EnableAllFolders=False)):
                jellyfin.return_value = user
                self.assertEqual(server.change_priority(auth, 'one', True), 403)
            change.assert_not_called()
            jellyfin.return_value = self.user('a')
            self.assertEqual(server.change_priority(auth, 'one', True), 204)
            self.assertIsNone(server._sample)
            self.db.execute('UPDATE user SET permissions=0')
            self.assertEqual(server.change_priority(auth, 'one', False), 403)
            change.assert_called_once_with('one', True)


class PriorityEndpointTests(unittest.TestCase):
    path = '/bloom/transfers/' + 'a' * 32 + '/priority/'

    def request(self, path, method='PUT', headers='Content-Length: 0', body=''):
        from io import BytesIO
        from unittest.mock import Mock

        request = f'{method} {path} HTTP/1.1\r\nAuthorization: MediaBrowser test\r\n{headers}\r\n\r\n{body}'
        socket = Mock()
        socket.makefile.return_value = BytesIO(request.encode())
        server.Handler(socket, ('127.0.0.1', 12345), None)
        response = b''.join(call.args[0] for call in socket.sendall.call_args_list)
        return int(response.split()[1]), response.split(b'\r\n\r\n', 1)[1]

    @patch.object(server, 'change_priority')
    def test_reject_wrong_path_method_and_body(self, change):
        for path in (self.path + '2', self.path + '1?extra', self.path + '1/', self.path.replace('aa', 'x') + '1',
                     '/bloom/transfers', '/bloom/transfers/all/priority/1'):
            self.assertEqual(self.request(path)[0], 404)
        for method in ('POST', 'GET', 'DELETE', 'PATCH'):
            self.assertGreaterEqual(self.request(self.path + '1', method=method)[0], 400)
        for headers in ('Transfer-Encoding: chunked', 'Content-Length: 1', 'Content-Length: 0\r\nContent-Length: 1'):
            self.assertEqual(self.request(self.path + '1', headers=headers, body='x')[0], 400)
        change.assert_not_called()

    @patch.object(server, 'change_priority')
    def test_status_and_no_sensitive_errors(self, change):
        change.side_effect = [204, 204, PermissionError(), OSError('private')]
        for flag in ('1', '0'):
            self.assertEqual(self.request(self.path + flag), (204, b''))
            change.assert_called_with('MediaBrowser test', 'a' * 32, flag == '1')
        self.assertEqual(self.request(self.path + '0'), (401, b''))
        self.assertEqual(self.request(self.path + '1'), (503, b''))
