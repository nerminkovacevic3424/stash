import test from 'node:test';
import assert from 'node:assert/strict';
import { Gifs, giphyUrl, sniff } from '../lib/chatmedia.js';
import { isEmoji } from '../lib/chat.js';

const head = (...parts) => {
  const b = Buffer.alloc(16);
  let o = 0;
  for (const p of parts) {
    const x = typeof p === 'string' ? Buffer.from(p, 'latin1') : Buffer.from(p);
    x.copy(b, o);
    o += x.length;
  }
  return b;
};

test('tells file types from their first bytes', () => {
  assert.equal(sniff(head([0xff, 0xd8, 0xff, 0xe1])), 'image/jpeg');
  assert.equal(sniff(head([0x89], 'PNG')), 'image/png');
  assert.equal(sniff(head('GIF89a')), 'image/gif');
  assert.equal(sniff(head('RIFF', [0, 0, 0, 0], 'WEBP')), 'image/webp');
  assert.equal(sniff(head([0, 0, 0, 0x18], 'ftypmp42')), 'video/mp4');
  assert.equal(sniff(head([0, 0, 0, 0x14], 'ftypqt  ')), 'video/mp4', 'iPhone .mov plays as MP4');
  assert.equal(sniff(head([0, 0, 0, 0x18], 'ftypheic')), 'heic');
  assert.equal(sniff(head([0x1a, 0x45, 0xdf, 0xa3])), 'video/webm');
  assert.equal(sniff(head('<svg xmlns=')), null, 'no SVG: it can carry scripts');
  assert.equal(sniff(Buffer.from('hi')), null);
});

test('reactions are single emoji', () => {
  for (const e of ['❤️', '😂', '👍🏽', '👨‍👩‍👧', '🇧🇦', '🔥']) assert.equal(isEmoji(e), true, e);
  for (const e of ['', 'a', 'lol', '❤️ x', '<b>', '1', '❤️'.repeat(20)]) assert.equal(isEmoji(e), false, e);
});

test('only GIPHY media addresses count as GIFs from search', () => {
  assert.equal(giphyUrl('https://media3.giphy.com/media/x/200w.gif'), 'https://media3.giphy.com/media/x/200w.gif');
  assert.equal(giphyUrl('https://i.giphy.com/x.gif'), 'https://i.giphy.com/x.gif');
  assert.equal(giphyUrl('http://media.giphy.com/x.gif'), null);
  assert.equal(giphyUrl('https://media.giphy.com.evil.com/x.gif'), null);
  assert.equal(giphyUrl('javascript:alert(1)'), null);
});

test('GIF search: off without a key, cached with one', async () => {
  assert.deepEqual(await new Gifs('').search('cats'), { enabled: false, gifs: [] });
  const asked = [];
  const fake = async (url) => {
    asked.push(url);
    return {
      ok: true,
      json: async () => ({
        data: [
          { id: 'a', title: 'Cat', images: { fixed_width: { url: 'https://media1.giphy.com/media/a/200w.gif', width: '200', height: '150' } } },
          { id: 'b', title: 'Bad', images: { fixed_width: { url: 'https://elsewhere.example/b.gif' } } },
        ],
      }),
    };
  };
  const gifs = new Gifs('key', fake);
  const first = await gifs.search('  Cats ');
  assert.deepEqual(first, { enabled: true, gifs: [{ id: 'a', title: 'Cat', url: 'https://media1.giphy.com/media/a/200w.gif', width: 200, height: 150 }] });
  assert.match(asked[0], /\/gifs\/search\?.*q=cats/);
  await gifs.search('cats');
  assert.equal(asked.length, 1, 'kept for a while');
  await gifs.search('');
  assert.match(asked[1], /\/gifs\/trending\?/);
  await assert.rejects(new Gifs('key', async () => ({ ok: false })).search('x'), { status: 502 });
});
