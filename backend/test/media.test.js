import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { canonicalize, platformOfHost } from '../lib/urls.js';
import { boardMeta, instagramSidecar, parseInstagramEmbed, parseTikTokPage, pinMeta } from '../lib/metadata.js';
import { fetchPublicHtml, firstLink, isPrivateAddress, parsePage } from '../lib/preview.js';

test('canonicalizes Pinterest pins, boards and short links', () => {
  assert.equal(platformOfHost('de.pinterest.com'), 'pinterest');
  assert.equal(platformOfHost('pinterest.co.uk'), 'pinterest');
  assert.equal(platformOfHost('pin.it'), 'pinterest');
  assert.equal(platformOfHost('pinterest.evil.com'), null);
  assert.equal(canonicalize('https://www.pinterest.com/pin/123456789/?utm=x').url, 'https://www.pinterest.com/pin/123456789/');
  assert.equal(canonicalize('https://de.pinterest.com/pin/easy-pasta--98765432/').url, 'https://www.pinterest.com/pin/98765432/');
  const board = canonicalize('https://pinterest.co.uk/Ana_Lee/dinner-ideas/weeknight/');
  assert.equal(board.url, 'https://www.pinterest.com/Ana_Lee/dinner-ideas/');
  assert.equal(board.author, 'ana_lee');
  assert.equal(canonicalize('https://pin.it/3xYz').needsResolve, true);
  assert.equal(canonicalize('https://www.pinterest.com/search/pins/?q=pasta').author, null);
});

test('finds every photo of an Instagram carousel', () => {
  const ctx = { gql_data: { shortcode_media: { edge_sidecar_to_children: { edges: [
    { node: { display_url: 'https://scontent.cdninstagram.com/1.jpg' } },
    { node: { display_url: 'https://scontent.cdninstagram.com/2.jpg' } },
    { node: { display_url: 'http://insecure.example/3.jpg' } },
  ] } } } };
  const html = `<img class="EmbeddedMediaImage" src="https://scontent.cdninstagram.com/1.jpg">
    <script>{"isSidecar":true,"contextJSON":${JSON.stringify(JSON.stringify(ctx))}}</script>`;
  assert.deepEqual(instagramSidecar(html), ['https://scontent.cdninstagram.com/1.jpg', 'https://scontent.cdninstagram.com/2.jpg']);
  assert.equal(parseInstagramEmbed(html).media.length, 2);
  assert.deepEqual(instagramSidecar('{"isSidecar":false,"contextJSON":null}'), []);
});

test('finds every photo of a TikTok photo post', () => {
  const item = { author: { uniqueId: 'Chef' }, desc: 'Three dinners', imagePost: { images: [
    { imageURL: { urlList: ['https://p16.tiktokcdn.com/a.jpeg'] } },
    { imageURL: { urlList: ['https://p16.tiktokcdn.com/b.jpeg'] } },
  ] } };
  const html = `<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">${JSON.stringify({ __DEFAULT_SCOPE__: { 'webapp.video-detail': { itemInfo: { itemStruct: item } } } })}</script>`;
  const meta = parseTikTokPage(html);
  assert.deepEqual(meta.media, ['https://p16.tiktokcdn.com/a.jpeg', 'https://p16.tiktokcdn.com/b.jpeg']);
  assert.equal(meta.thumbnailUrl, 'https://p16.tiktokcdn.com/a.jpeg');
  assert.equal(meta.author, 'chef');
});

test('reads Pinterest pins and boards', () => {
  const img = (n) => ({ '236x': { width: 236, url: `https://i.pinimg.com/236x/${n}.jpg` }, '564x': { width: 564, url: `https://i.pinimg.com/564x/${n}.jpg` } });
  const pin = pinMeta({ description: 'Creamy &amp; quick', images: img('a'), pinner: { full_name: 'Ana', profile_url: 'https://www.pinterest.com/analee/' } });
  assert.equal(pin.caption, 'Creamy & quick');
  assert.equal(pin.author, 'analee');
  assert.equal(pin.thumbnailUrl, 'https://i.pinimg.com/736x/a.jpg');
  const board = boardMeta({ user: { full_name: 'Ana', profile_url: 'https://www.pinterest.com/analee/' }, board: { name: 'Dinner', url: '/analee/dinner/' }, pins: [{ images: img('a') }, { images: img('b') }] });
  assert.equal(board.media.length, 2);
  assert.match(board.caption, /^Dinner \(board\)/);
});

test('finds the first link in a message', () => {
  assert.equal(firstLink('see https://example.com/a?b=1, nice!'), 'https://example.com/a?b=1');
  assert.equal(firstLink('no link here'), null);
  assert.equal(firstLink('http://localhost:3000'), null);
});

test('reads a page preview', () => {
  const html = `<html><head><title>Fallback</title>
    <meta property="og:title" content="Best &amp; easiest pasta">
    <meta name="description" content="Ready in 20 minutes">
    <meta property="og:image" content="/img/pasta.jpg"></head></html>`;
  const p = parsePage(html, 'https://www.food.example/recipes/1');
  assert.equal(p.title, 'Best & easiest pasta');
  assert.equal(p.description, 'Ready in 20 minutes');
  assert.equal(p.image, 'https://www.food.example/img/pasta.jpg');
  assert.equal(p.site, 'food.example');
  assert.equal(parsePage('<meta property="og:image" content="http://x.example/a.jpg">', 'http://x.example/').image, null);
});

test('never fetches previews from private addresses', async () => {
  for (const ip of ['127.0.0.1', '10.1.2.3', '172.20.0.1', '192.168.1.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', '::1', 'fd00::1', 'fe80::1', '::ffff:127.0.0.1']) {
    assert.equal(isPrivateAddress(ip), true, ip);
  }
  for (const ip of ['8.8.8.8', '1.1.1.1', '2606:4700:4700::1111']) assert.equal(isPrivateAddress(ip), false, ip);

  // A local server that would answer: every route to it must be refused.
  const server = http.createServer((req, res) => {
    res.writeHead(200, { 'content-type': 'text/html' });
    res.end('<title>secret</title>');
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const port = server.address().port;
  try {
    await assert.rejects(fetchPublicHtml(`http://127.0.0.1:${port}/`));
    await assert.rejects(fetchPublicHtml('http://127.0.0.1/'));
    await assert.rejects(fetchPublicHtml('http://localhost/'));
    await assert.rejects(fetchPublicHtml('http://[::1]/'));
    await assert.rejects(fetchPublicHtml('http://2130706433/')); // 127.0.0.1 written as one number
    await assert.rejects(fetchPublicHtml('http://localtest.me/')); // a public name that points at 127.0.0.1
    await assert.rejects(fetchPublicHtml('ftp://example.com/'));
  } finally {
    server.close();
  }
});
