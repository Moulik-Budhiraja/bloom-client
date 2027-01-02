import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { copiesVideo } from '../src/player/playback'
import { abilities, askAgain, canDraw, deviceProfile, isOpened, isRead, type Abilities } from '../src/player/profile'

const all: Abilities = { h264: true, hevc: true, hevc10: true, av1: true, vp9: true, dolbyVision: false, hdr: true, audio: ['aac', 'eac3', 'opus'], music: [{ container: 'mp3' }], playsHls: false, films: ['aac', 'eac3', 'dts'], passes: ['aac'] }
const usual = { hdr: 'automatic', maxHeight: 0, audioChannels: 0 } as const
const limits = (profile: ReturnType<typeof deviceProfile>, codec: string, property: string) => profile.CodecProfiles.filter((one: any) => one.Codec === codec).flatMap((one) => one.Conditions).filter((one) => one.Property === property).map((one) => one.Value)

test('live TV has a way to come in', () => {
  // The server only takes this kind for a channel, and gives an address that can't be played when it's missing.
  const live = deviceProfile(all, 0, usual).TranscodingProfiles.find((one) => one.Container === 'ts')
  assert.equal(live?.VideoCodec, 'h264')
  assert.equal(live?.AudioCodec, 'aac,mp3,eac3')
  assert.equal(live?.Protocol, 'hls')
})
test('a browser is only sent what it can show', () => {
  const plain = deviceProfile({ ...all, hevc: false, av1: false, vp9: false }, 0, usual)
  assert.equal((plain.DirectPlayProfiles[0] as { VideoCodec?: string }).VideoCodec, 'h264')
  assert.equal(plain.TranscodingProfiles[0].VideoCodec, 'h264')
  assert.ok(!plain.DirectPlayProfiles.some((one) => one.Container === 'webm'))
  assert.match(limits(deviceProfile(all, 0, usual), 'hevc', 'VideoRangeType')[0], /HDR10/)
  // Dolby Vision without another picture under it would be green and purple.
  assert.ok(!limits(deviceProfile(all, 0, usual), 'hevc', 'VideoRangeType')[0].split('|').includes('DOVI'))
  assert.equal(limits(deviceProfile({ ...all, hdr: false }, 0, usual), 'hevc', 'VideoRangeType')[0], 'SDR|DOVIWithSDR')
  assert.equal(limits(deviceProfile(all, 0, { ...usual, hdr: 'off' }), 'av1', 'VideoRangeType')[0], 'SDR|DOVIWithSDR')
})
test('limits that someone set reach the server', () => {
  const profile = deviceProfile(all, 4_000_000, { ...usual, maxHeight: 720, audioChannels: 2 }), conditions = profile.CodecProfiles.flatMap((one) => one.Conditions)
  assert.equal(profile.MaxStreamingBitrate, 4_000_000)
  assert.ok(conditions.some((one) => one.Property === 'Width' && one.Value === '1280'))
  assert.ok(conditions.some((one) => one.Property === 'AudioChannels' && one.Value === '2'))
  assert.equal(deviceProfile(all, 0, usual).MaxStreamingBitrate, 1_000_000_000)
})
test('subtitles are drawn here, except the kinds that nothing here reads', () => {
  const film = { Id: '1', Container: 'mkv' }, draws = (Codec?: string, more = {}, source = film) => canDraw({ Codec, Type: 'Subtitle', Index: 2, ...more }, source)
  assert.ok(['srt', 'ASS', 'pgssub', 'mov_text', 'webvtt', 'DVDSUB'].every((one) => draws(one)))
  assert.ok(!['dvbsub', undefined].some((one) => draws(one)))
  // The server doesn't send these by themselves, so they have to be in a file that can be read here.
  assert.ok(!draws('dvdsub', { IsExternal: true }) && !draws('dvdsub', {}, { ...film, Container: 'mp4' }))
  const kinds = (films: string[]) => deviceProfile({ ...all, films }, 0, usual).SubtitleProfiles.filter((one) => one.Method !== 'External').map((one) => one.Format)
  assert.deepEqual([kinds(all.films), kinds([])], [['dvdsub'], []])
})
test('whether the picture stays as it is can be told from the address', () => {
  const why = (reasons: string) => copiesVideo(`/videos/1/master.m3u8?VideoCodec=h264&TranscodeReasons=${reasons}`)
  assert.equal(copiesVideo('/videos/1/master.m3u8'), true)
  assert.equal(why('ContainerNotSupported,AudioCodecNotSupported'), true)
  assert.equal(why('ContainerNotSupported,VideoCodecTagNotSupported'), true)
  assert.equal(why('VideoCodecNotSupported'), false)
  assert.equal(why('ContainerBitrateExceedsLimit'), false)
  assert.equal(why('ContainerNotSupported,SubtitleCodecNotSupported'), false)
})

const file = (Container: string, Codec: string, sound: string, more = {}) => ({ Id: '1', Container, MediaStreams: [{ Index: 0, Type: 'Video', Codec, VideoRangeType: 'SDR', ...more }, { Index: 1, Type: 'Audio', Codec: sound }] })
test('films are taken apart here wherever that is possible', () => {
  assert.ok(isRead(file('mkv', 'hevc', 'dts'), 1, all))
  assert.ok(isRead(file('mov,mp4,m4a,3gp,3g2,mj2', 'h264', 'eac3'), 1, all))
  // The rest is for the browser or the server.
  assert.ok(!isRead(file('mp4', 'h264', 'mp3'), 1, all))
  assert.ok(!isRead(file('mp4', 'hevc', 'aac', { VideoRangeType: 'DOVI' }), 1, all))
  assert.ok(!isRead(file('webm', 'vp9', 'opus'), 1, all))
  // The server calls these by both names.
  const more = { ...all, films: [...all.films, 'opus'] }
  assert.ok(isRead(file('mkv,webm', 'av1', 'opus'), 1, more))
  assert.ok(!isRead(file('mkv,webm', 'vp9', 'opus'), 1, more) && !isRead(file('mkv,webm', 'av1', 'vorbis'), 1, more))
  assert.ok(!isRead(file('mp4', 'av1', 'opus'), 1, more) && !isRead(file('mp4', 'h264', 'dts'), 1, more))
  // A phone held upright films a picture that lies on its side.
  assert.ok(!isRead(file('mov', 'hevc', 'aac', { Rotation: -90 }), 1, all) && isRead(file('mov', 'hevc', 'aac', { Rotation: 0 }), 1, all))
  assert.ok(!isRead(file('mkv', 'hevc', 'aac'), 1, { ...all, films: [] }))
  assert.ok(!isRead({ ...file('mkv', 'hevc', 'aac'), IsInfiniteStream: true }, 1, all))
})
test('a file that a browser opens itself has to have its sound first, and of a kind that it knows', () => {
  const two = (one: ReturnType<typeof file>) => ({ ...one, MediaStreams: [...one.MediaStreams, { Index: 2, Type: 'Audio', Codec: 'aac' }] })
  assert.ok(isOpened(file('mov,mp4', 'hevc', 'eac3'), 1, all) && isOpened(file('mkv,webm', 'vp9', 'opus'), 1, all) && isOpened(file('mp4', 'h264', 'mp3'), null, all))
  assert.ok(!isOpened(file('mkv', 'h264', 'aac'), 1, all) && !isOpened(file('mp4', 'h264', 'dts'), 1, all) && !isOpened(file('webm', 'av1', 'ac3'), 1, all))
  assert.ok(isOpened(two(file('mp4', 'vp9', 'aac')), 1, all) && !isOpened(two(file('mp4', 'vp9', 'aac')), 2, all))
})
test('the server sends a file as it is when its sound can be played from there', () => {
  const plays = (container: string, can: Abilities) => deviceProfile(can, 0, usual).DirectPlayProfiles.find((one) => one.Type === 'Video' && one.Container.split(',').includes(container)) as { AudioCodec?: string } | undefined
  assert.equal(plays('mkv', all)?.AudioCodec, 'aac,eac3,dts')
  assert.equal(plays('mp4', all)?.AudioCodec, 'aac,eac3,opus,mp3')
  assert.equal(plays('mkv', { ...all, films: [] }), undefined)
  // Only in files that the browser opens by itself does it matter which sound comes first.
  const first = (films: string[]) => deviceProfile({ ...all, films }, 0, usual).CodecProfiles.filter((one) => one.Conditions.some((rule) => rule.Property === 'IsSecondaryAudio')).map((one) => [(one as { Container?: string }).Container, (one as { Codec?: string }).Codec])
  assert.deepEqual(first(all.films), [['webm', undefined], ['mp4,m4v,mov', 'opus,mp3']])
  assert.deepEqual(first([]), [['mp4,m4v,mov,webm', undefined]])
})
test("a kind of video that turned out not to play isn't asked for again", () => {
  let takes = true
  ;(globalThis as any).MediaSource = { isTypeSupported: (type: string) => takes || type.includes('avc1') }
  assert.deepEqual([abilities().h264, abilities().hevc, abilities().hevc10], [true, true, true])
  takes = false
  assert.equal(abilities().hevc, true)
  askAgain()
  assert.deepEqual([abilities().h264, abilities().hevc, abilities().hevc10], [true, false, false])
})

test('10.8 gets transport streams so a seek does not reset the video clock', () => {
  const streams = deviceProfile(all, 0, usual, false, true).TranscodingProfiles
  assert.deepEqual(streams.filter((one) => one.Type === 'Video').map((one) => one.Container), ['ts'])
  assert.ok(streams.some((one) => one.Type === 'Audio'))
})
