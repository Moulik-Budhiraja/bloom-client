import assert from 'node:assert/strict'
import { test } from 'node:test'
import { at, clean, fromBlock, fromFile, fromServer, fromStyled, fromSub } from '../src/player/cues'

test('the codes of every format are left out, and slanted words stay slanted', () => {
  assert.equal(clean('{\\an8}<font color="#fff"><b>Hello</b></font>\\N<i>there</i>&nbsp;&amp; you'), 'Hello\n<i>there</i> & you')
  assert.equal(clean('{\\p1}m 0 0 l 100 0 100 100{\\p0}Words'), 'Words')
  assert.equal(clean('<v Ada>Speaking</v>\r\n\r\n  <c.yellow>twice</c>  '), 'Speaking\ntwice')
})
test('an SRT file is read, whatever wrote it', () => {
  const cues = fromFile('\uFEFF1\r\n00:00:01,500 --> 00:00:03,000\r\nOne\r\nmore\r\n\r\n2\r\n01:00:00,000 --> 01:00:02,250\r\n{\\an8}Up here\r\n\r\n3\r\n00:00:09,000 --> 00:00:08,000\r\nNever')
  assert.deepEqual(cues, [{ start: 1.5, end: 3, text: 'One\nmore', place: 'bottom' }, { start: 3600, end: 3602.25, text: 'Up here', place: 'top' }])
})
test('a VTT file says where its lines go', () => {
  const cues = fromFile('WEBVTT\n\nSTYLE\n::cue { color: red }\n\nname\n00:01.000 --> 00:02.000 line:10%\nHigh\n\n00:03.000 --> 00:04.000 line:50% align:start\nMiddle\n\n00:05.000 --> 00:06.000 line:-1\nLow\n\n00:07.000 --> 00:08.000 line:0\nFirst line')
  assert.deepEqual(cues.map((one) => [one.start, one.text, one.place]), [[1, 'High', 'top'], [3, 'Middle', 'middle'], [5, 'Low', 'bottom'], [7, 'First line', 'top']])
})
test('the words of an ASS file can have commas, and its fields any order', () => {
  const file = '[Script Info]\nTitle: x\n\n[V4+ Styles]\nFormat: Name, Fontname\nStyle: Default,Arial\n\n[Events]\nFormat: Layer, Start, End, Style, Text\nDialogue: 0,0:00:02.00,0:00:04.50,Default,{\\i1}Yes, and no{\\i0}\nComment: 0,0:00:01.00,0:00:02.00,Default,Not this\nDialogue: 0,0:00:01.00,0:00:02.00,Default,{\\an5}First'
  assert.deepEqual(fromStyled(file), [{ start: 1, end: 2, text: 'First', place: 'middle' }, { start: 2, end: 4.5, text: 'Yes, and no', place: 'bottom' }])
})
test('what the server and the file itself hold is read the same way', () => {
  assert.deepEqual(fromServer({ TrackEvents: [{ Text: 'Hi', StartPositionTicks: 15_000_000, EndPositionTicks: 25_000_000 }, { Text: ' ', StartPositionTicks: 1, EndPositionTicks: 9 }] }), [{ start: 1.5, end: 2.5, text: 'Hi', place: 'bottom' }])
  assert.deepEqual(fromServer({}), [])
  const data = new TextEncoder().encode('3,0,Default,,0,0,0,,{\\an8}One, two\0')
  assert.deepEqual(fromBlock('ass', { time: 5, duration: 2, data }), { start: 5, end: 7, text: 'One, two', place: 'top' })
  assert.deepEqual(fromBlock('text', { time: 5, duration: 0, data: new TextEncoder().encode('Plain') }), { start: 5, end: 9, text: 'Plain', place: 'bottom' })
  assert.equal(fromBlock('text', { time: 5, duration: 1, data: new TextEncoder().encode('<b></b>') }), null)
})
test('a long line stays while short ones come and go', () => {
  const cues = fromFile('00:00:01,000 --> 00:00:20,000\nLong\n\n00:00:02,000 --> 00:00:03,000\nShort\n\n00:00:10,000 --> 00:00:11,000\nLater')
  const see = (time: number) => { const { shown, next } = at(cues, time); return [shown.map((one) => one.text), next] }
  assert.deepEqual(see(0), [[], 1])
  assert.deepEqual(see(2.5), [['Long', 'Short'], 3])
  assert.deepEqual(see(5), [['Long'], 10])
  assert.deepEqual(see(12), [['Long'], 20])
  assert.deepEqual(see(20), [[], Infinity])
})

test('MicroDVD .sub subtitles follow the declared frame rate or the video rate without it', () => {
  assert.deepEqual(fromSub('\uFEFF{1}{1}23.976\r\n{23976}{47952}{y:i}Hello|there', 25),
    [{ start: 1000, end: 2000, text: 'Hello\nthere', place: 'bottom' }])
  assert.deepEqual(fromSub('{24}{48}Hi\n{48}{44}Bad', 24), [{ start: 1, end: 2, text: 'Hi', place: 'bottom' }])
})
test('SubViewer .sub subtitles take their times from the clock', () => {
  assert.deepEqual(fromSub('[SUBTITLE]\n00:00:03.45,00:00:06.00\nFirst[br]Second\r\n'),
    [{ start: 3.45, end: 6, text: 'First\nSecond', place: 'bottom' }])
})
