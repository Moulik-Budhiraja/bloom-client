import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { copiesVideo } from '../src/player/playback'
import { canDraw, deviceProfile, type Abilities } from '../src/player/profile'

const all: Abilities = { h264: true, hevc: true, hevc10: true, av1: true, vp9: true, dolbyVision: false, hdr: true, audio: ['aac', 'eac3', 'opus'], music: [{ container: 'mp3' }], playsHls: false }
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
  assert.ok(['srt', 'ASS', 'pgssub', 'mov_text', 'webvtt'].every(canDraw))
  assert.ok(!['dvdsub', 'dvbsub', undefined].some(canDraw))
  assert.ok(deviceProfile(all, 0, usual).SubtitleProfiles.every((one) => one.Method === 'External'))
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
