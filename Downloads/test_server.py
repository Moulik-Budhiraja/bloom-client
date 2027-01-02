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
