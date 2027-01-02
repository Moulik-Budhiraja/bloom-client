import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import * as format from '../src/api/format'
import * as item from '../src/api/item'
import type { Item, MediaSource, MediaStream } from '../src/api/types'
import { spot } from '../src/player/previews'

test('lengths and sizes are written the way people say them', () => {
  assert.deepEqual([20, 59 * 60, 3600, 5400, 3599].map(format.length), ['1m', '59m', '1h', '1h 30m', '1h'])
  assert.deepEqual([61, 3600, 5401].map(format.left), ['2 min left', '1 hr left', '1 hr 31 min left'])
  assert.deepEqual([0, 65.9, 3661, NaN, Infinity, -5].map(format.clock), ['0:00', '1:05', '1:01:01', '0:00', '0:00', '0:00'])
  assert.deepEqual([900, 1_500_000, 12_200_000_000, 250_000_000].map(format.bytes), ['900 bytes', '1.5 MB', '12.2 GB', '250 MB'])
})
test('the time of a program is read with or without a zone and however many decimals', () => {
  const same = Date.UTC(2026, 11, 25, 20, 30)
  for (const text of ['2026-12-25T20:30:00.0000000Z', '2026-12-25T20:30:00', '2026-12-25T15:30:00-05:00']) assert.equal(item.date(text)?.getTime(), same, text)
  assert.equal(item.date('2026-12-25')?.getTime(), Date.UTC(2026, 11, 25))
  assert.equal(item.date('soon'), null)
  assert.equal(item.date(), null)
})
test('titles, episodes and years', () => {
  const episode = { Id: '1', Type: 'Episode', SeriesName: 'Paper Boats', IndexNumber: 3, ParentIndexNumber: 2 }
  assert.equal(item.subtitle(episode), 'Paper Boats · S2 E3')
  assert.equal(item.episodeCode({ ...episode, IndexNumberEnd: 4 }), 'S2 E3–4')
  assert.equal(item.episodeCode({ ...episode, ParentIndexNumber: 0 }), 'Special 3')
  assert.equal(item.yearLine({ Id: '1', Type: 'Series', ProductionYear: 2020, Status: 'Continuing' }), '2020 – Present')
  assert.equal(item.yearLine({ Id: '1', Type: 'Series', ProductionYear: 2020, EndDate: '2024-05-01T00:00:00Z' }), '2020 – 2024')
  assert.equal(item.subtitle({ Id: '1', Type: 'Person', ProductionYear: 1970 }), '')
})
test('how far something was watched', () => {
  assert.equal(item.progress({ Id: '1', Type: 'Movie', RunTimeTicks: 1000, UserData: { PlaybackPositionTicks: 250 } }), 0.25)
  assert.equal(item.progress({ Id: '1', Type: 'Movie', RunTimeTicks: 1000, UserData: { PlaybackPositionTicks: 0 } }), null)
  // A show's percentage is how many episodes were seen, which is no place to go on from.
  assert.equal(item.progress({ Id: '1', Type: 'Series', UserData: { PlayedPercentage: 50 } }), null)
})
test('files and tracks are named by what sets them apart', () => {
  const video = (Width: number, Height: number, VideoRangeType = 'SDR'): MediaSource => ({ Id: `${Width}`, MediaStreams: [{ Index: 0, Type: 'Video', Width, Height, VideoRangeType }] }) as MediaSource
  assert.deepEqual(item.versionNames([video(3840, 1600, 'HDR10'), video(1920, 800)]), ['4K HDR10', '1080p'])
  assert.deepEqual(item.versionNames([{ ...video(1920, 1080), Name: 'Cut' }, { ...video(1920, 1080), Name: 'Cut' }, { ...video(1920, 1080), Name: 'Long' }]), ['Cut (1)', 'Cut (2)', 'Long'])
  // An ordinary picture that kept the name of what it was made from.
  const former = { Index: 0, Type: 'Video', DvProfile: 8, VideoRange: 'HDR', VideoRangeType: 'DOVIWithHDR10', ColorTransfer: 'bt709' } as MediaStream
  assert.equal(item.rangeLabel(former), null)
  assert.equal(item.rangeLabel({ ...former, ColorTransfer: 'smpte2084' }), 'Dolby Vision')
  const track = (about: Partial<MediaStream>) => item.trackTitle({ Index: 2, Type: 'Subtitle', ...about } as MediaStream)
  assert.equal(track({ Language: 'eng', Title: 'English' }), 'English')
  assert.equal(track({ Language: 'ger', Title: 'Signs', IsForced: true }), 'German, Signs, Forced')
  assert.equal(track({ Language: 'eng', IsHearingImpaired: true }), 'English, SDH')
  assert.equal(track({}), 'Track 3')
})
test('a moment is found on the right sheet of small pictures', () => {
  const info = { Width: 320, Height: 180, TileWidth: 10, TileHeight: 10, ThumbnailCount: 250, Interval: 10000 }
  assert.deepEqual(spot(info, 0), { sheet: 0, place: 0 })
  assert.deepEqual(spot(info, 1005), { sheet: 1, place: 0 })
  assert.deepEqual(spot(info, 99999), { sheet: 2, place: 49 })
  assert.deepEqual(spot(info, -4), { sheet: 0, place: 0 })
})
test("a playlist of songs is opened, and isn't a song itself", () => {
  assert.deepEqual([{ Type: 'Audio' }, { Type: 'AudioBook' }, { Type: 'Recording', MediaType: 'Audio' }, { Type: 'Playlist', MediaType: 'Audio', IsFolder: true }, { Type: 'Playlist', MediaType: 'Audio' }].map((one) => item.isAudio({ Id: 'x', ...one })), [true, true, true, false, false])
})
test("programs that are over aren't found", () => {
  const at = (hours: number) => new Date(Date.now() + hours * 3600_000).toISOString(), program = (Id: string, from: number, to?: number) => ({ Id, Type: 'LiveTvProgram', StartDate: at(from), EndDate: to == null ? undefined : at(to) }) as Item
  assert.deepEqual(item.stillOn([program('morning', -8, -7), program('now', -0.5, 0.5), program('open', -1), program('later', 2, 3)]).map((one) => one.Id), ['now', 'open', 'later'])
})

test('music credits keep each matching artist and fall back to the whole line for an alias', () => {
  const artists = [{ Id: 'a', Name: 'Ana' }, { Id: 'b', Name: 'Bo' }]
  const song: Item = { Id: 'song', Artists: ['Ana', 'Bo'], ArtistItems: artists, AlbumArtists: [{ Id: 'c', Name: 'Cast' }] }
  assert.deepEqual(item.linkedArtists(song), artists)
  assert.deepEqual(item.linkedArtists({ ...song, ArtistItems: [], AlbumArtists: artists }), artists)
  assert.deepEqual(item.linkedArtists({ ...song, Artists: ['The Duo'] }), [{ Id: 'a', Name: 'The Duo' }])
  assert.deepEqual(item.linkedArtists({ Id: 'one', Artists: ['Solo'] }), [])
})
