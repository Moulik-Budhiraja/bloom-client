import unittest
from unittest.mock import patch

if __package__:
    from . import collector
else:
    import collector


def film(**details):
    return dict(id=11, movie={'tmdbId': 80}, downloadId='PRIVATE', title='Release name',
                outputPath='/downloads/Release', quality={'quality': {'resolution': 2160}},
                size=500, sizeleft=150, **details)


def episode(number, **details):
    return dict(id=number, series={'tmdbId': 44}, downloadId='PACK', size=1000, sizeleft=200,
                episode={'seasonNumber': 2, 'episodeNumber': number, 'title': 'Spoiler'}, **details)


class Transfers(unittest.TestCase):
    def test_matches_only_linked_torrent_and_returns_safe_fields(self):
        torrents = {'other': {'state': 'queuedDL'}, 'private': {
            'state': 'downloading', 'dlspeed': 7, 'size': 450, 'amount_left': 140,
            'eta': 20, 'tracker': 'tracker URL', 'tags': 'personal tags'}}
        rows = collector._rows('radarr', [film(status='paused'), {'movie': {}}], torrents, {})
        identifier = rows[0].pop('id')
        self.assertRegex(identifier, r'^[a-f0-9]{32}$')
        self.assertEqual(collector._rows('radarr', [film()], {}, {})[0]['id'], identifier)
        self.assertEqual(rows, [dict(mediaType='movie', tmdbId=80, stage='downloading',
                                     quality='2160p', size=450, left=140, speed=7, eta=20)])

    def test_season_pack_counted_once_no_missing_episode_ids(self):
        records = [episode(1), episode(2), episode(2), {**episode(3), 'episode': None}]
        row, = collector._rows('sonarr', records, {}, {})
        self.assertEqual(row['size'], 1000)
        self.assertEqual(row['episodes'], [{'seasonNumber': 2, 'episodeNumber': n} for n in (1, 2)])

    def test_states_do_not_claim_a_speed_or_estimate(self):
        for state, details, stage in (
            ('pausedDL', {}, 'paused'), ('stoppedDL', {'tags': 'extra, capacity-hold'}, 'queued'),
            ('queuedDL', {}, 'queued'), ('stalledDL', {}, 'stalled'), ('missingFiles', {}, 'blocked'),
            ('checkingDL', {}, 'checking'), ('stoppedUP', {'amount_left': 0}, 'downloaded')
        ):
            with self.subTest(state=state):
                result = collector._progress(film(), dict(state=state, dlspeed=9, eta=20, **details), [], {})
                self.assertEqual(result['stage'], stage)
                self.assertNotIn('speed', result)
                self.assertNotIn('eta', result)
        blocked = film(status='completed', trackedDownloadStatus='warning')
        self.assertEqual(collector._progress(blocked, {}, [], {})['stage'], 'blocked')
        no_eta = dict(state='downloading', dlspeed=100, eta=8640000)
        self.assertNotIn('eta', collector._progress(film(), no_eta, [], {}))

    @patch.object(collector, '_samples', {})
    def test_copy_position_and_speed_are_for_the_current_file(self):
        record = film(status='completed', trackedDownloadState='importing')
        path = '/downloads/Release/film.mkv'
        copies = [('/downloads/Release2/part.mkv', 20, 10), (path, 400, 50)]
        with patch.object(collector.time, 'monotonic', return_value=10):
            first = collector._progress(record, {}, copies, collector._samples)
        self.assertEqual(first, dict(stage='importing', size=400, left=350))
        with patch.object(collector.time, 'monotonic', return_value=12):
            second = collector._progress(record, {}, [(path, 400, 100)], {})
        self.assertEqual(second, dict(stage='importing', size=400, left=300, speed=25, eta=12))
        for ambiguous in ([], copies[:1], copies + [('/downloads/Release/extras.mkv', 10, 3)]):
            self.assertEqual(collector._progress(record, {}, ambiguous, {}), dict(stage='importing', size=0, left=0))

    def test_import_history_internal_path_and_exact_time(self):
        imported = dict(eventType='downloadFolderImported', date='2027-01-02T04:02:10Z',
                        data={'size': '350', 'importedPath': '/data2/Feature/movie.mkv'})
        row, = collector._rows('radarr', [film(**imported), film(eventType='grabbed')], {}, {}, history=True)
        self.assertEqual(row['file'], '/media/multimedia/Movies 2/Feature/movie.mkv')
        self.assertEqual(row['importedAt'], 1798862530)
        self.assertEqual(row['stage'], 'scanning')
        self.assertEqual(row['size'], 350)
        imported['data'] = {'fileId': 42, 'importedPath': '/data/Title/E1-2.mkv'}
        row, = collector._rows('sonarr', [episode(i, **imported) for i in (1, 2)], {}, {}, history=True)
        self.assertEqual(len(row['episodes']), 2)
        self.assertEqual(row['file'], '/media/multimedia/TV Shows/Title/E1-2.mkv')

    @patch.object(collector, '_torrents', return_value={})
    def test_lagging_queue_keeps_the_rest_of_a_pack(self, _):
        def feed(app, since):
            if app == 'radarr':
                return []
            if since:
                return [episode(1, episodeId=7, eventType='downloadFolderImported', date='2027-01-02T04:02:10Z',
                                data={'fileId': 8, 'importedPath': '/data/Title/E1.mkv'})]
            return [episode(1, episodeId=7), episode(2, episodeId=9)]

        with patch.object(collector, '_records', side_effect=feed):
            rows = collector.collect()
            self.assertEqual({r['stage']: r['episodes'] for r in rows},
                             {'downloading': [{'seasonNumber': 2, 'episodeNumber': 2}],
                              'scanning': [{'seasonNumber': 2, 'episodeNumber': 1}]})

    @patch.object(collector, '_torrents', side_effect=TimeoutError)
    def test_unavailable_services_do_not_erase_other_queue(self, _):
        def queue(app, since):
            if app == 'sonarr' or since:
                raise TimeoutError()
            return [film(status='downloading')]

        with patch.object(collector, '_records', side_effect=queue):
            row, = collector.collect()
            self.assertEqual(row['left'], 150)
            self.assertNotIn('speed', row)
        with patch.object(collector, '_records', side_effect=TimeoutError), self.assertRaises(OSError):
            collector.collect()


class PriorityTests(unittest.TestCase):
    digest = 'ab' * 20

    def setUp(self):
        self.record = dict(film(), downloadId=self.digest.upper())
        self.torrent = dict(state='stoppedDL', tags='capacity-hold, high-priority', amount_left=50, added_on=123)
        self.queue = [self.record]
        self.torrents = {self.digest: self.torrent}
        self.identifier = self.row()['id']

    def row(self):
        return collector._rows('radarr', self.queue, self.torrents, {})[0]

    def test_only_identified_incomplete_downloads_and_policy_holds(self):
        for state in ('downloading', 'queuedDL', 'stoppedDL', 'stalledDL'):
            self.torrent.update(state=state)
            self.assertIs(self.row()['priority'], False)
        self.torrent.update(tags='other, priority, private')
        self.assertIs(self.row()['priority'], True)
        self.assertEqual(self.identifier, self.row()['id'])
        for changes in (dict(state='stoppedDL'), dict(state='unknown'), dict(state='checkingDL'),
                        dict(state='error'), dict(state='uploading'), dict(amount_left=0), dict(added_on=0)):
            with self.subTest(changes=changes):
                previous = self.torrent.copy()
                self.torrent.update(changes)
                self.assertNotIn('priority', self.row())
                self.torrent.update(previous)
        self.record.update(status='completed')
        self.assertNotIn('priority', self.row())
        self.record.update(status='downloading', trackedDownloadState='importpending')
        self.assertNotIn('priority', self.row())

    @patch.object(collector, '_qbit')
    def test_exact_tag_request_and_idempotence(self, client):
        for enabled, action in ((True, 'addTags'), (False, 'removeTags')):
            after = dict(self.torrent, tags='capacity-hold, priority' if enabled else 'capacity-hold')
            with patch.object(collector, 'collect', return_value=[self.row()]), patch.object(
                    collector, '_torrents', side_effect=[self.torrents, {self.digest: after}]):
                self.assertTrue(collector.set_priority(self.identifier, enabled))
            client.open.assert_called_once_with(collector.QBIT + 'torrents/' + action,
                                               data=f'hashes={self.digest}&tags=priority'.encode(), timeout=3)
            client.reset_mock()
            self.torrent.update(after)
            with patch.object(collector, 'collect', return_value=[self.row()]), patch.object(
                    collector, '_torrents', return_value=self.torrents):
                self.assertTrue(collector.set_priority(self.identifier, enabled))
            client.open.assert_not_called()

    @patch.object(collector, '_qbit')
    def test_stale_readded_or_invalid_targets_do_not_send_commands(self, client):
        def feed(app, since):
            return self.queue if app == 'radarr' and not since else []

        with patch.object(collector, '_records', side_effect=feed), patch.object(
                collector, '_torrents', return_value=self.torrents):
            self.torrent.update(added_on=124)
            self.assertFalse(collector.set_priority(self.identifier, True))
            self.torrent.update(added_on=123)
            for digest in ('cd' * 20, 'all', self.digest + '|all', ''):
                self.record.update(downloadId=digest)
                self.torrents[digest] = self.torrent
                self.assertFalse(collector.set_priority(self.identifier, True))
                if digest != 'cd' * 20:
                    self.assertFalse(collector.set_priority(self.row()['id'], True))
            self.queue.clear()
            self.assertFalse(collector.set_priority(self.identifier, True))
        client.open.assert_not_called()

    @patch.object(collector, '_qbit')
    def test_race_and_unconfirmed_updates(self, client):
        with patch.object(collector, 'collect', return_value=[self.row()]):
            for stale in ({}, {self.digest: dict(self.torrent, amount_left=0)},
                          {self.digest: dict(self.torrent, added_on=456)}):
                with patch.object(collector, '_torrents', return_value=stale):
                    self.assertFalse(collector.set_priority(self.identifier, True))
            client.open.assert_not_called()
            for updated in ({}, self.torrents, {self.digest: dict(self.torrent, added_on=456, tags='priority')}):
                with patch.object(collector, '_torrents', side_effect=[self.torrents, updated]):
                    with self.assertRaises(OSError):
                        collector.set_priority(self.identifier, True)


if __name__ == '__main__':
    unittest.main()
