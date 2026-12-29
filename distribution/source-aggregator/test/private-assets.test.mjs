import test from 'node:test';
import assert from 'node:assert/strict';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';
import { build } from 'esbuild';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { deflateSync } from 'node:zlib';
import fixtures from './fixtures.mjs';
import { crc32 } from '../src/crc.mjs';
import { privateAssetTransport, downloadPrivateAsset, privateRepository } from '../src/github-assets.mjs';
import { releaseCandidates } from '../src/releases.mjs';

function makePNG(r, g, b) {
  const chunk = (type, data) => {
    const typeBytes = Buffer.from(type, 'ascii');
    const out = Buffer.alloc(12 + data.length);
    out.writeUInt32BE(data.length, 0);
    typeBytes.copy(out, 4);
    data.copy(out, 8);
    out.writeUInt32BE(crc32(Buffer.concat([typeBytes, data])), 8 + data.length);
    return out;
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(1, 0); ihdr.writeUInt32BE(1, 4); ihdr[8] = 8; ihdr[9] = 6;
  const raw = Buffer.from([0, r, g, b, 255]);
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw)),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

function makeSimpleIPA(bundleId, name, pngBytes) {
  const plist = Buffer.from(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>${bundleId}</string>
  <key>CFBundleDisplayName</key><string>${name}</string>
  <key>CFBundleShortVersionString</key><string>9.0.0</string>
  <key>CFBundleVersion</key><string>90</string>
  <key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key><array><string>PrimaryIcon</string></array></dict></dict>
</dict></plist>`);
  const entries = [
    ['Payload/Public.app/Info.plist', plist],
    ['Payload/Public.app/PrimaryIcon@3x.png', pngBytes],
  ];
  const locals = [], centrals = [];
  let offset = 0;
  for (const [fileName, content] of entries) {
    const nameBuf = Buffer.from(fileName, 'utf8');
    const sum = crc32(content);
    const local = Buffer.alloc(30 + nameBuf.length);
    local.writeUInt32LE(0x04034b50, 0); local.writeUInt16LE(20, 4);
    local.writeUInt32LE(sum, 14); local.writeUInt32LE(content.length, 18); local.writeUInt32LE(content.length, 22);
    local.writeUInt16LE(nameBuf.length, 26); nameBuf.copy(local, 30);
    locals.push(local, content);
    const central = Buffer.alloc(46 + nameBuf.length);
    central.writeUInt32LE(0x02014b50, 0); central.writeUInt16LE(20, 4); central.writeUInt16LE(20, 6);
    central.writeUInt32LE(sum, 16); central.writeUInt32LE(content.length, 20); central.writeUInt32LE(content.length, 24);
    central.writeUInt16LE(nameBuf.length, 28); central.writeUInt32LE(offset, 42); nameBuf.copy(central, 46);
    centrals.push(central);
    offset += local.length + content.length;
  }
  const cd = Buffer.concat(centrals);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0); eocd.writeUInt16LE(entries.length, 8); eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cd.length, 12); eocd.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, eocd]);
}

const githubToken = 'github-secret-kept-only-on-the-server';
const asset = { repository: 'owner/private', id: 1, name: 'App.ipa', size: 10 };
const api = 'https://api.github.com/repos/owner/private/releases/assets/1';
const cdn = 'https://release-assets.githubusercontent.com/test/App.ipa?signature=temporary-secret';

test('private inspection reuses a transient CDN resolution and sends only GitHub credentials to the API', async () => {
  const requests = [];
  const transport = privateAssetTransport(asset, { GITHUB_TOKEN: githubToken }, async (url, init) => {
    requests.push({ url, headers: new Headers(init.headers) });
    if (url === api) return new Response(null, { status: 302, headers: { Location: cdn } });
    return new Response('x', { status: 206, headers: { 'Content-Range': 'bytes 0-0/1' } });
  });
  for (let i = 0; i < 2; i++) await (await transport(null, {
    headers: { Range: 'bytes=0-0', 'If-Range': '"immutable-etag"', Authorization: 'Bearer source-token', Cookie: 'session=private' },
  })).body.cancel();
  assert.equal(requests.filter(r => r.url === api).length, 1);
  assert.equal(requests[0].headers.get('Authorization'), `Bearer ${githubToken}`);
  assert.equal(requests[0].headers.get('Accept'), 'application/octet-stream');
  for (const request of requests.slice(1)) {
    assert.equal(request.url, cdn);
    assert.equal(request.headers.get('Authorization'), null);
    assert.equal(request.headers.get('Cookie'), null);
    assert.equal(request.headers.get('Range'), 'bytes=0-0');
    assert.equal(request.headers.get('If-Range'), '"immutable-etag"');
    assert.equal(request.headers.get('Accept-Encoding'), 'identity');
  }
  assert.equal(transport.finalHost, 'release-assets.githubusercontent.com');
});

test('private assets reject missing credentials, untrusted redirects and invalid repository responses', async () => {
  await assert.rejects(privateAssetTransport(asset, {})(null), { code: 'GITHUB_TOKEN_REQUIRED' });
  for (const location of ['https://evil.example/file', 'https://api.github.com/another', 'http://release-assets.githubusercontent.com/file']) {
    await assert.rejects(privateAssetTransport(asset, { GITHUB_TOKEN: githubToken }, async () =>
      new Response(null, { status: 302, headers: { Location: location } }))(null));
  }
  await assert.rejects(privateRepository('owner/private', { GITHUB_TOKEN: githubToken }, async () => Response.json({})), { code: 'GITHUB_RESPONSE_INVALID' });
  await assert.rejects(privateRepository('owner/private', { GITHUB_TOKEN: githubToken }, async () => new Response(null, { status: 404 })), { code: 'GITHUB_UNAVAILABLE' });
  assert.throws(() => privateAssetTransport({ ...asset, id: -1 }, {}), { code: 'INVALID_GITHUB_ASSET' });
  assert.throws(() => privateAssetTransport({ ...asset, name: '../App.ipa' }, {}), { code: 'INVALID_GITHUB_ASSET' });
});

test('suffix ranges become explicit intervals using the immutable GitHub attachment size', async () => {
  const ranges = [];
  const transport = privateAssetTransport(asset, { GITHUB_TOKEN: githubToken }, async (_url, init) => {
    ranges.push(new Headers(init.headers).get('Range'));
    return new Response(null, { status: 206 });
  });
  await transport(null, { headers: { Range: 'bytes=-3' } });
  await transport(null, { headers: { Range: 'bytes=-65557' } });
  assert.deepEqual(ranges, ['bytes=7-9', 'bytes=0-9']);
  await assert.rejects(transport(null, { headers: { Range: 'bytes=-0' } }), { code: 'INVALID_RANGE' });
});

test('private timeouts identify API versus CDN without exposing tokens or signed addresses', async () => {
  for (const phase of ['github-asset-api', 'github-asset-cdn']) {
    const transport = privateAssetTransport(asset, { GITHUB_TOKEN: githubToken }, async url => {
      if (url === api && phase === 'github-asset-cdn') return new Response(null, { status: 302, headers: { Location: cdn } });
      throw new DOMException('sensitive signed address: ' + cdn, 'TimeoutError');
    });
    await assert.rejects(transport(null, { headers: { Range: 'bytes=0-0' } }), error => {
      assert.equal(error.code, 'DOWNLOAD_TIMEOUT');
      assert.equal(error.details.phase, phase);
      assert.equal(error.details.range, 'bytes=0-0');
      assert.equal(JSON.stringify(error).includes('temporary-secret'), false);
      assert.equal(JSON.stringify(error).includes(githubToken), false);
      return true;
    });
  }
});

test('release cache retains repository visibility across cache hits and conditional refresh', async () => {
  const values = new Map();
  const cache = { get: async k => values.get(k), put: async (k, v) => values.set(k, v) };
  let calls = 0;
  const transport = async (url, init) => {
    calls++;
    assert.equal(new Headers(init.headers).get('Authorization'), `Bearer ${githubToken}`);
    if (!url.includes('/releases')) return Response.json({ private: true });
    if (init.headers['If-None-Match']) return new Response(null, { status: 304 });
    return Response.json([{ id: 1, tag_name: 'v1', published_at: '2026-10-20T00:00:00Z',
      assets: [{ id: 1, name: 'App.ipa', size: 10, browser_download_url: 'https://github.com/owner/private/releases/download/v1/App.ipa' }] }], { headers: { ETag: '"listing"' } });
  };
  const config = { repository: 'owner/private' }, env = { GITHUB_TOKEN: githubToken };
  const first = await releaseCandidates(config, env, cache, transport);
  assert.deepEqual(first[0].privateAsset, asset);
  assert.deepEqual(await releaseCandidates(config, env, cache, transport), first);
  assert.equal(calls, 2);
  values.get('github:owner/private').checkedAt = 0;
  assert.deepEqual(await releaseCandidates(config, env, cache, transport), first);
  assert.equal(calls, 4);
  delete values.get('github:owner/private').requiresAuthentication;
  assert.deepEqual(await releaseCandidates(config, env, cache, transport), first, 'old caches acquire repository visibility before reuse');
  assert.equal(calls, 6);
});

test('authenticated access to a public repository retains its original direct download URL', async () => {
  const cache = { get: async () => null, put: async () => {} };
  const url = 'https://github.com/owner/public/releases/download/v1/App.ipa';
  const candidates = await releaseCandidates({ repository: 'owner/public' }, { GITHUB_TOKEN: githubToken }, cache, async input =>
    input.includes('/releases') ? Response.json([{ id: 1, tag_name: 'v1', published_at: '2026-10-20T00:00:00Z',
      assets: [{ id: 1, name: 'App.ipa', size: 10, browser_download_url: url }] }]) : Response.json({ private: false }));
  assert.equal(candidates[0].url, url);
  assert.equal(candidates[0].privateAsset, undefined);
});

test('proxy streams without leaking upstream headers and cancels HEAD bodies even for direct API responses', async () => {
  let canceled = false;
  const response = await downloadPrivateAsset(new Request('https://source.example/downloads/file', { method: 'HEAD' }), asset,
    { GITHUB_TOKEN: githubToken }, async () => new Response(new ReadableStream({ cancel() { canceled = true; } }), {
      headers: { 'Content-Length': '123456789', 'Set-Cookie': 'private', Location: cdn, 'X-Upstream-Secret': githubToken },
    }));
  assert.equal(canceled, true);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('Content-Length'), '123456789');
  assert.equal(response.headers.get('Location'), null);
  assert.equal(response.headers.get('Set-Cookie'), null);
  assert.equal(response.headers.get('X-Upstream-Secret'), null);
  assert.equal(response.headers.get('Cache-Control'), 'private, no-store');
  assert.equal(response.headers.get('Vary'), 'Authorization');
  assert.equal((await response.arrayBuffer()).byteLength, 0);
});

test('Worker restricts private apps, icons and downloads to authorized management tokens', async () => {
  const bytes = Buffer.from(fixtures.find(f => f.id === 'icon-png').base64, 'base64');
  const publicBytes = makeSimpleIPA('com.example.public', 'Public App', makePNG(12, 180, 90));
  const digest = createHash('sha256').update(bytes).digest('hex');
  const admin = 'test-source-management-token-at-least-32-characters';
  const rotatedAdmin = 'rotated-source-management-token-at-least-32-characters';
  let activeAdmin = admin;
  let latest = 1, unavailable = false, assetCalls = 0, isPrivate = true;
  const outbound = [];
  const releases = id => ({ id, tag_name: `v${id}`, draft: false, prerelease: false, body: `版本 ${id} 的中文说明`,
    published_at: `2026-10-${20 + id}T00:00:00Z`, assets: [{ id, name: 'App.ipa', size: bytes.length, digest: `sha256:${digest}`,
      browser_download_url: `https://github.com/owner/private/releases/download/v${id}/App.ipa`, updated_at: `2026-10-${20 + id}T00:00:00Z` }] });
  const publicRelease = { id: 100, tag_name: 'v9', draft: false, prerelease: false, body: '公开应用',
    published_at: '2026-10-19T00:00:00Z', assets: [{ id: 100, name: 'Public.ipa', size: publicBytes.length,
      browser_download_url: 'https://github.com/owner/public/releases/download/v9/Public.ipa', updated_at: '2026-10-19T00:00:00Z' }] };
  const serveBytes = (request, payload, etag = '"fixture"') => {
    if (request.headers.get('If-None-Match') === etag) return new Response(null, { status: 304, headers: { ETag: etag } });
    const range = request.headers.get('Range'), suffix = /^bytes=-(\d+)$/.exec(range), exact = /^bytes=(\d+)-(\d*)$/.exec(range);
    const start = suffix ? Math.max(0, payload.length - Number(suffix[1])) : exact ? Number(exact[1]) : 0;
    const end = exact && exact[2] ? Math.min(Number(exact[2]), payload.length - 1) : payload.length - 1;
    if (start >= payload.length) return new Response(cdn, { status: 416, headers: { 'Content-Range': `bytes */${payload.length}`, 'Content-Length': String(cdn.length) } });
    return new Response(request.method === 'HEAD' ? null : payload.subarray(start, end + 1), { status: range ? 206 : 200,
      headers: { 'Content-Length': String(end - start + 1), ETag: etag, 'Accept-Ranges': 'bytes',
        ...(range ? { 'Content-Range': `bytes ${start}-${end}/${payload.length}` } : {}), 'Set-Cookie': 'do-not-forward' } });
  };
  const bundle = await build({ entryPoints: [new URL('../src/index.mjs', import.meta.url).pathname], bundle: true, write: false,
    format: 'esm', platform: 'node', external: ['cloudflare:workers'], loader: { '.png': 'binary' },
    plugins: [{ name: 'wasm', setup(b) { b.onResolve({ filter: /decoder\.wasm$/ }, () => ({ path: './decoder.wasm', external: true })); } }] });
  const mf = new Miniflare(convertV4MiniflareOptions({ modulesRoot: '/worker', modules: [
    { type: 'ESModule', path: '/worker/index.mjs', contents: bundle.outputFiles[0].text },
    { type: 'CompiledWasm', path: '/worker/decoder.wasm', contents: readFileSync(new URL('../vendor/lzfse/decoder.wasm', import.meta.url)) },
  ], compatibilityDate: '2026-05-22', compatibilityFlags: ['nodejs_compat'],
  durableObjects: { CATALOG: { className: 'Catalog', useSQLite: true } },
  bindings: { ADMIN_TOKEN: admin, GITHUB_TOKEN: githubToken, SOURCE_ID: 'test' },
  outboundService: async request => {
    const url = new URL(request.url);
    outbound.push({ host: url.hostname, path: url.pathname, authorization: request.headers.get('Authorization') });
    if (url.hostname === 'api.github.com') {
      assert.equal(request.headers.get('Authorization'), `Bearer ${githubToken}`);
      if (url.pathname === '/repos/owner/private') return Response.json({ private: isPrivate });
      if (url.pathname === '/repos/owner/private/releases') return Response.json([releases(latest)]);
      if (url.pathname === '/repos/owner/public') return Response.json({ private: false });
      if (url.pathname === '/repos/owner/public/releases') return Response.json([publicRelease]);
      if (url.pathname.includes('/releases/tags/')) return Response.json(releases(Number(url.pathname.split('/').at(-1).slice(1))));
      if (url.pathname.includes('/releases/assets/')) {
        assetCalls++;
        return new Response(null, { status: unavailable ? 404 : 302, headers: { Location: cdn } });
      }
    }
    if (url.hostname === 'github.com' && url.pathname.includes('/owner/public/')) return serveBytes(request, publicBytes, '"public"');
    if (url.hostname === 'github.com' && url.pathname.includes('/owner/private/')) return serveBytes(request, bytes, '"fixture"');
    assert.equal(url.hostname, 'release-assets.githubusercontent.com');
    assert.equal(request.headers.get('Authorization'), null);
    assert.equal(request.headers.get('Cookie'), null);
    return serveBytes(request, bytes, '"fixture"');
  } }));
  const authHeaders = (token = activeAdmin) => ({ Authorization: `Bearer ${token}` });
  const call = async (path, method = 'GET', body, token = activeAdmin) => {
    const response = await mf.dispatchFetch(`https://source.example${path}`, { method,
      headers: { ...authHeaders(token), 'Content-Type': 'application/json' }, ...(body ? { body: JSON.stringify(body) } : {}) });
    assert.ok(response.ok, `${path}: ${response.status}`);
    return response.json();
  };
  const waitFor = async (id, status, predicate = () => true) => {
    let last;
    for (let i = 0; i < 100; i++) {
      const state = await call('/api/catalog');
      last = state.entries.find(e => e.id === id);
      if (last.status === status && predicate(last)) return state;
      await new Promise(r => setTimeout(r, 50));
    }
    assert.fail(`entry did not reach ${status}: ${JSON.stringify(last?.error)}`);
  };
  try {
    // Create and publish a public app alongside the private app.
    const pubCreated = await call('/api/entries', 'POST', { revision: 0, config: { kind: 'github', repository: 'owner/public', assetPattern: 'Public.ipa' } });
    const pubId = pubCreated.entry.id;
    const pubReady = await waitFor(pubId, 'ready');
    await call(`/api/entries/${pubId}/confirm`, 'POST', { revision: pubReady.revision });
    const pubIconPath = `/app-icons/${pubReady.entries.find(e => e.id === pubId).current.inspection.icon.sha256}.png`;

    const created = await call('/api/entries', 'POST', { revision: (await call('/api/catalog')).revision, config: { kind: 'github', repository: 'owner/private', assetPattern: 'App.ipa' } });
    const id = created.entry.id;
    const ready = await waitFor(id, 'ready');
    const privEntry = ready.entries.find(e => e.id === id);
    assert.equal(privEntry.current.metadata.version, '1');
    assert.equal(privEntry.current.inspection.metadata.version, '1.2.3');
    const path = `/downloads/${id}/1/App.ipa`;
    const privIconPath = `/app-icons/${privEntry.current.inspection.icon.sha256}.png`;
    assert.notEqual(privIconPath, pubIconPath);

    // Before confirmation: unauthenticated requests get 401/404; authorized admin can preview icon but cannot download unconfirmed IPA.
    assert.equal((await mf.dispatchFetch(`https://source.example${path}`)).status, 401, 'unauthenticated download must be rejected before entry lookup');
    assert.equal((await mf.dispatchFetch(`https://source.example${path}`, { headers: authHeaders() })).status, 404, 'unconfirmed entries are never downloadable');
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`)).status, 404, 'unconfirmed private icon is hidden from anonymous users');
    const previewIcon = await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: authHeaders() });
    assert.equal(previewIcon.status, 200, 'admin can preview unconfirmed private icon');
    assert.equal(previewIcon.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(previewIcon.headers.get('Vary'), 'Authorization');

    const confirmed = await call(`/api/entries/${id}/confirm`, 'POST', { revision: ready.revision });
    assert.equal(confirmed.entry.current.metadata.version, '1');
    assert.equal((await call('/api/export')).entries.find(e => e.id === id).current.metadata.version, '1.2.3');

    // Mark private entry as legacyDefault too, to prove legacy=1 still never leaks private apps.
    await call(`/api/entries/${id}/presentation`, 'POST', {
      revision: (await call('/api/catalog')).revision,
      developerName: 'Private Dev', description: 'Secret app', iconURL: `https://source.example${privIconPath}`, legacyDefault: true,
    });

    // Anonymous feeds never include the private app or its download/icon links.
    for (const feedPath of ['/source.json', '/sources/test.json', '/appstore', '/sources/test.json?legacy=1']) {
      const anonFeed = await mf.dispatchFetch(`https://source.example${feedPath}`);
      assert.equal(anonFeed.status, 200);
      assert.equal(anonFeed.headers.get('Cache-Control'), 'public, max-age=60');
      assert.equal(anonFeed.headers.get('Vary'), 'Authorization');
      assert.equal(anonFeed.headers.get('X-SignOs-Auth'), null);
      const anonJson = await anonFeed.json();
      assert.equal(anonJson.apps.some(a => a.appID === id), false, `${feedPath} must hide private apps from anonymous users`);
      assert.equal(JSON.stringify(anonJson).includes(path), false);
      assert.equal(JSON.stringify(anonJson).includes(privIconPath), false);
    }

    // Invalid token degrades to public apps with explicit invalid-auth header and never returns 304.
    const invalidFeed = await mf.dispatchFetch('https://source.example/source.json', { headers: { Authorization: 'Bearer wrong-token-that-is-long-enough' } });
    assert.equal(invalidFeed.status, 200);
    assert.equal(invalidFeed.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(invalidFeed.headers.get('Vary'), 'Authorization');
    assert.equal(invalidFeed.headers.get('X-SignOs-Auth'), 'invalid');
    const invalidEtag = invalidFeed.headers.get('ETag');
    const invalidJson = await invalidFeed.json();
    assert.deepEqual(invalidJson.apps.map(a => a.appID), [pubId]);
    const invalidRevalidate = await mf.dispatchFetch('https://source.example/source.json', {
      headers: { Authorization: 'Bearer wrong-token-that-is-long-enough', 'If-None-Match': invalidEtag },
    });
    assert.equal(invalidRevalidate.status, 200);
    assert.equal(invalidRevalidate.headers.get('X-SignOs-Auth'), 'invalid');

    // Authorized non-legacy feed includes both public and private apps with private, no-store caching.
    const authFeed = await mf.dispatchFetch('https://source.example/source.json', { headers: authHeaders() });
    assert.equal(authFeed.status, 200);
    assert.equal(authFeed.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(authFeed.headers.get('Vary'), 'Authorization');
    assert.equal(authFeed.headers.get('X-SignOs-Auth'), null);
    const source = await authFeed.json();
    const privApp = source.apps.find(a => a.appID === id);
    assert.ok(privApp, 'authorized feed must include the private app');
    const downloadURL = privApp.downloadURL;
    assert.equal(privApp.version, '1');
    assert.equal(privApp.buildVersion, '42');
    assert.equal(downloadURL, `https://source.example${path}`);
    assert.equal(privApp.iconURL, `https://source.example${privIconPath}`);
    assert.equal(JSON.stringify(source).includes('signature='), false);

    // Authorized legacy=1 feed still excludes private apps.
    const legacyAuthFeed = await mf.dispatchFetch('https://source.example/sources/test.json?legacy=1', { headers: authHeaders() });
    assert.equal(legacyAuthFeed.status, 200);
    assert.equal((await legacyAuthFeed.json()).apps.some(a => a.appID === id), false);

    // Icon access control: public icon is public/immutable; private icon requires valid management Token.
    const pubIconRes = await mf.dispatchFetch(`https://source.example${pubIconPath}`);
    assert.equal(pubIconRes.status, 200);
    assert.equal(pubIconRes.headers.get('Cache-Control'), 'public, max-age=31536000, immutable');
    const anonPrivIcon = await mf.dispatchFetch(`https://source.example${privIconPath}`);
    assert.equal(anonPrivIcon.status, 404);
    assert.equal(anonPrivIcon.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(anonPrivIcon.headers.get('Vary'), 'Authorization');
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: { Authorization: 'Bearer wrong-token-that-is-long-enough' } })).status, 404);
    const authPrivIcon = await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: authHeaders() });
    assert.equal(authPrivIcon.status, 200);
    assert.equal(authPrivIcon.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(authPrivIcon.headers.get('Vary'), 'Authorization');
    assert.equal((await authPrivIcon.arrayBuffer()).byteLength > 0, true);

    assert.equal((await mf.dispatchFetch('https://source.example/api/catalog')).status, 401, 'management still requires a Token');

    // Downloads require a valid management Token; anonymous and invalid tokens get 401 without contacting GitHub.
    const beforeUnauthorized = assetCalls;
    for (const init of [{}, { headers: { Authorization: 'Bearer arbitrary-client-token', Cookie: 'client-secret' } }]) {
      const denied = await mf.dispatchFetch(downloadURL, init);
      assert.equal(denied.status, 401);
      assert.equal(denied.headers.get('Cache-Control'), 'private, no-store');
      assert.equal(denied.headers.get('Vary'), 'Authorization');
    }
    assert.equal((await mf.dispatchFetch('https://source.example/downloads/00000000-0000-0000-0000-000000000000/1/Fake.ipa')).status, 401, 'unauthenticated forged route returns 401 without leaking existence');
    assert.equal(assetCalls, beforeUnauthorized);

    // Authorized full download, HEAD, single-range, conditional and error sanitization.
    const full = await mf.dispatchFetch(downloadURL, { headers: { ...authHeaders(), Cookie: 'client-secret' } });
    assert.equal(full.status, 200);
    assert.deepEqual(Buffer.from(await full.arrayBuffer()), bytes);
    assert.equal(full.headers.get('Location'), null);
    assert.equal(full.headers.get('Set-Cookie'), null);
    assert.equal(full.headers.get('Cache-Control'), 'private, no-store');
    assert.equal(full.headers.get('Vary'), 'Authorization');
    const head = await mf.dispatchFetch(downloadURL, { method: 'HEAD', headers: authHeaders() });
    assert.equal(head.status, 200);
    assert.equal(head.headers.get('Content-Length'), String(bytes.length));
    assert.equal((await head.arrayBuffer()).byteLength, 0);
    for (const [range, expected] of [['bytes=0-0', bytes.subarray(0, 1)], ['bytes=-20', bytes.subarray(-20)], ['bytes=20-', bytes.subarray(20)]]) {
      const partial = await mf.dispatchFetch(downloadURL, { headers: { ...authHeaders(), Range: range, 'If-Range': '"fixture"' } });
      assert.equal(partial.status, 206);
      assert.deepEqual(Buffer.from(await partial.arrayBuffer()), expected);
    }
    assert.equal((await mf.dispatchFetch(downloadURL, { headers: { ...authHeaders(), 'If-None-Match': '"fixture"' } })).status, 304);
    const unsatisfied = await mf.dispatchFetch(downloadURL, { headers: { ...authHeaders(), Range: `bytes=${bytes.length + 1}-` } });
    assert.equal(unsatisfied.status, 416);
    assert.equal(await unsatisfied.text(), '', 'upstream error pages cannot expose the signed CDN URL');
    const previousCalls = assetCalls;
    for (const [url, init, status] of [
      [downloadURL.replace('/1/', '/999/'), { headers: authHeaders() }, 404],
      [downloadURL.replace('App.ipa', 'Other.ipa'), { headers: authHeaders() }, 404],
      [downloadURL, { method: 'POST', headers: authHeaders() }, 405],
      [downloadURL, { headers: { ...authHeaders(), Range: 'bytes=0-1,4-5' } }, 416],
    ]) {
      assert.equal((await mf.dispatchFetch(url, init)).status, status);
    }
    assert.equal(assetCalls, previousCalls, 'forged downloads and invalid ranges never contact GitHub');

    await call(`/api/entries/${id}/attest`, 'POST', { revision: (await call('/api/catalog')).revision, sha256: digest });
    await call(`/api/entries/${id}/sync`, 'POST', {});
    const unchanged = await waitFor(id, 'succeeded');
    const unchangedEntry = unchanged.entries.find(e => e.id === id);
    assert.equal(unchangedEntry.history.length, 0);
    assert.equal(unchangedEntry.current.sha256, digest);
    assert.equal(assetCalls, previousCalls, 'unchanged versions reuse the parsed IPA');

    // Visibility switch: private -> public exposes feed & icon anonymously; public -> private hides both again.
    isPrivate = false;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    const publicState = await waitFor(id, 'succeeded');
    assert.equal(publicState.entries.find(e => e.id === id).current.privateAsset, undefined);
    const anonAfterPublic = await (await mf.dispatchFetch('https://source.example/source.json')).json();
    assert.equal(anonAfterPublic.apps.find(a => a.appID === id).downloadURL, 'https://github.com/owner/private/releases/download/v1/App.ipa');
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`)).status, 200);

    isPrivate = true;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    await waitFor(id, 'succeeded');
    assert.equal((await (await mf.dispatchFetch('https://source.example/source.json')).json()).apps.some(a => a.appID === id), false);
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`)).status, 404);
    assert.equal((await call('/source.json')).apps.find(a => a.appID === id).downloadURL, downloadURL, 'visibility changes update routing without reparsing or losing hashes');
    assert.equal(assetCalls, previousCalls);

    latest = 2;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    const updated = await waitFor(id, 'succeeded');
    assert.equal(updated.entries.find(e => e.id === id).history.length, 1);
    const versions = (await call('/source.json')).apps.find(a => a.appID === id).versions;
    assert.match(versions[0].downloadURL, /\/2\/App\.ipa$/);
    assert.equal(versions[1].downloadURL, downloadURL);
    assert.equal((await mf.dispatchFetch(downloadURL, { headers: authHeaders() })).status, 200, 'retained history remains downloadable with valid token');

    await call(`/api/entries/${id}/history`, 'POST', { revision: (await call('/api/catalog')).revision,
      versions: [{ downloadURL: 'https://github.com/owner/private/releases/download/v4/App.ipa', date: '2026-10-10T00:00:00Z', sha256: digest }] });
    const imported = await waitFor(id, 'succeeded', e => e.history.length === 2);
    assert.equal(imported.entries.find(e => e.id === id).history[1].privateAsset.id, 4, 'private historical URLs are resolved and inspected with authentication');
    assert.equal((await mf.dispatchFetch(`https://source.example/downloads/${id}/4/App.ipa`, { headers: authHeaders() })).status, 200);
    assert.equal((await mf.dispatchFetch(`https://source.example/downloads/${id}/4/App.ipa`)).status, 401);
    const retainedVersions = (await call('/source.json')).apps.find(a => a.appID === id).versions;
    assert.deepEqual(retainedVersions.map(v => v.version), ['2', '1', '4']);
    assert.deepEqual(imported.entries.find(e => e.id === id).history.map(v => v.metadata.version), ['1', '4']);

    // Token rotation immediately revokes old token for feed, icon and downloads.
    await call('/api/token', 'POST', { token: rotatedAdmin });
    activeAdmin = rotatedAdmin;
    const oldTokenFeed = await mf.dispatchFetch('https://source.example/source.json', { headers: authHeaders(admin) });
    assert.equal(oldTokenFeed.status, 200);
    assert.equal(oldTokenFeed.headers.get('X-SignOs-Auth'), 'invalid');
    assert.equal((await oldTokenFeed.json()).apps.some(a => a.appID === id), false);
    assert.equal((await mf.dispatchFetch(downloadURL, { headers: authHeaders(admin) })).status, 401);
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: authHeaders(admin) })).status, 404);
    assert.equal((await mf.dispatchFetch(downloadURL, { headers: authHeaders(rotatedAdmin) })).status, 200);
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: authHeaders(rotatedAdmin) })).status, 200);

    latest = 3; unavailable = true;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    const failed = await waitFor(id, 'failed');
    assert.equal(failed.entries.find(e => e.id === id).error.code, 'DOWNLOAD_INACCESSIBLE');
    assert.deepEqual((await call('/source.json')).apps.find(a => a.appID === id).versions, retainedVersions, 'failed updates preserve published versions');
    const serialized = JSON.stringify(await call('/api/catalog'));
    for (const secret of [githubToken, 'temporary-secret', 'signature=']) assert.equal(serialized.includes(secret), false);
    await call(`/api/entries/${id}`, 'DELETE', { revision: (await call('/api/catalog')).revision });
    assert.equal((await mf.dispatchFetch(downloadURL, { headers: authHeaders() })).status, 404, 'removing a subscription revokes its proxy routes');
    assert.equal((await mf.dispatchFetch(`https://source.example${privIconPath}`, { headers: authHeaders() })).status, 404, 'removing the only subscription referencing a private icon revokes icon access');
    assert.ok(outbound.every(r => r.authorization === null || r.host === 'api.github.com'));
  } finally { await mf.dispose(); }
});

test('shared icon hash remains publicly cacheable while referenced by a published public app and becomes private once public reference is removed', async () => {
  const bytes = Buffer.from(fixtures.find(f => f.id === 'icon-png').base64, 'base64');
  const admin = 'shared-icon-admin-token-at-least-32-characters';
  const releaseFor = (repo, id) => ({
    id, tag_name: 'v1', draft: false, prerelease: false, body: 'same icon',
    published_at: '2026-10-20T00:00:00Z',
    assets: [{ id, name: 'App.ipa', size: bytes.length, browser_download_url: `https://github.com/${repo}/releases/download/v1/App.ipa`, updated_at: '2026-10-20T00:00:00Z' }],
  });
  const serve = request => {
    const range = request.headers.get('Range'), suffix = /^bytes=-(\d+)$/.exec(range), exact = /^bytes=(\d+)-(\d*)$/.exec(range);
    const start = suffix ? Math.max(0, bytes.length - Number(suffix[1])) : exact ? Number(exact[1]) : 0;
    const end = exact && exact[2] ? Math.min(Number(exact[2]), bytes.length - 1) : bytes.length - 1;
    return new Response(request.method === 'HEAD' ? null : bytes.subarray(start, end + 1), {
      status: range ? 206 : 200,
      headers: { 'Content-Length': String(end - start + 1), ETag: '"same"', 'Accept-Ranges': 'bytes', ...(range ? { 'Content-Range': `bytes ${start}-${end}/${bytes.length}` } : {}) },
    });
  };
  const bundle = await build({ entryPoints: [new URL('../src/index.mjs', import.meta.url).pathname], bundle: true, write: false,
    format: 'esm', platform: 'node', external: ['cloudflare:workers'], loader: { '.png': 'binary' },
    plugins: [{ name: 'wasm', setup(b) { b.onResolve({ filter: /decoder\.wasm$/ }, () => ({ path: './decoder.wasm', external: true })); } }] });
  const mf = new Miniflare(convertV4MiniflareOptions({ modulesRoot: '/worker', modules: [
    { type: 'ESModule', path: '/worker/index.mjs', contents: bundle.outputFiles[0].text },
    { type: 'CompiledWasm', path: '/worker/decoder.wasm', contents: readFileSync(new URL('../vendor/lzfse/decoder.wasm', import.meta.url)) },
  ], compatibilityDate: '2026-05-22', compatibilityFlags: ['nodejs_compat'],
  durableObjects: { CATALOG: { className: 'Catalog', useSQLite: true } },
  bindings: { ADMIN_TOKEN: admin, GITHUB_TOKEN: githubToken, SOURCE_ID: 'shared' },
  outboundService: async request => {
    const url = new URL(request.url);
    if (url.hostname === 'api.github.com') {
      if (url.pathname === '/repos/owner/private') return Response.json({ private: true });
      if (url.pathname === '/repos/owner/private/releases') return Response.json([releaseFor('owner/private', 1)]);
      if (url.pathname === '/repos/owner/public') return Response.json({ private: false });
      if (url.pathname === '/repos/owner/public/releases') return Response.json([releaseFor('owner/public', 2)]);
      if (url.pathname.includes('/releases/assets/')) return new Response(null, { status: 302, headers: { Location: cdn } });
    }
    return serve(request);
  } }));
  const call = async (path, method = 'GET', body) => {
    const res = await mf.dispatchFetch(`https://source.example${path}`, { method,
      headers: { Authorization: `Bearer ${admin}`, 'Content-Type': 'application/json' }, ...(body ? { body: JSON.stringify(body) } : {}) });
    assert.ok(res.ok, `${path}: ${res.status}`);
    return res.json();
  };
  const waitFor = async id => {
    for (let i = 0; i < 100; i++) {
      const state = await call('/api/catalog');
      const entry = state.entries.find(e => e.id === id);
      if (entry.status === 'ready') return state;
      await new Promise(r => setTimeout(r, 50));
    }
    assert.fail('entry did not become ready');
  };
  try {
    const priv = (await call('/api/entries', 'POST', { revision: 0, config: { kind: 'github', repository: 'owner/private', assetPattern: 'App.ipa' } })).entry.id;
    const privReady = await waitFor(priv);
    await call(`/api/entries/${priv}/confirm`, 'POST', { revision: privReady.revision });
    const iconPath = `/app-icons/${privReady.entries.find(e => e.id === priv).current.inspection.icon.sha256}.png`;
    assert.equal((await mf.dispatchFetch(`https://source.example${iconPath}`)).status, 404);

    const pub = (await call('/api/entries', 'POST', { revision: (await call('/api/catalog')).revision, config: { kind: 'github', repository: 'owner/public', assetPattern: 'App.ipa' } })).entry.id;
    const pubReady = await waitFor(pub);
    await call(`/api/entries/${pub}/confirm`, 'POST', { revision: pubReady.revision });
    const pubRes = await mf.dispatchFetch(`https://source.example${iconPath}`);
    assert.equal(pubRes.status, 200);
    assert.equal(pubRes.headers.get('Cache-Control'), 'public, max-age=31536000, immutable');

    await call(`/api/entries/${pub}`, 'DELETE', { revision: (await call('/api/catalog')).revision });
    assert.equal((await mf.dispatchFetch(`https://source.example${iconPath}`)).status, 404, 'icon returns to private-only once public app is removed');
    const authRes = await mf.dispatchFetch(`https://source.example${iconPath}`, { headers: { Authorization: `Bearer ${admin}` } });
    assert.equal(authRes.status, 200);
    assert.equal(authRes.headers.get('Cache-Control'), 'private, no-store');
  } finally { await mf.dispose(); }
});
