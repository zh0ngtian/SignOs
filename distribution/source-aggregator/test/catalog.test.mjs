import test from 'node:test';
import assert from 'node:assert/strict';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';
import fixtures from './fixtures.mjs';
import { build } from 'esbuild';
import { readFileSync } from 'node:fs';

test('Durable catalog publishes only parsed apps, preserves old versions on failure, and enforces auth/revisions', async () => {
  const bytes = Buffer.from(fixtures.find(x => x.id === 'icon-car-lzfse').base64, 'base64');
  const brokenIcon = Buffer.from(fixtures.find(x => x.id === 'icon-broken').base64, 'base64');
  let apiCalls = 0;
  const ipaRequests = [];
  let probeStatus = 200;
  const token = 'test-management-token-with-at-least-32-characters';
  const bundle = await build({ entryPoints: [new URL('../src/index.mjs', import.meta.url).pathname], bundle: true, write: false, format: 'esm', platform: 'node', external: ['cloudflare:workers'], loader: { '.png': 'binary' }, plugins: [{ name: 'wasm', setup(build) { build.onResolve({ filter: /decoder\.wasm$/ }, () => ({ path: './decoder.wasm', external: true })); } }] });
  const mf = new Miniflare(convertV4MiniflareOptions({
    modulesRoot: '/worker',
    modules: [
      { type: 'ESModule', path: '/worker/index.mjs', contents: bundle.outputFiles[0].text },
      { type: 'CompiledWasm', path: '/worker/decoder.wasm', contents: readFileSync(new URL('../vendor/lzfse/decoder.wasm', import.meta.url)) },
    ],
    compatibilityDate: '2026-05-22', compatibilityFlags: ['nodejs_compat'],
    durableObjects: { CATALOG: { className: 'Catalog', useSQLite: true } },
    bindings: { ADMIN_TOKEN: token, SOURCE_ID: 'test', SOURCE_NAME: 'Test Source', SOURCE_IDENTIFIER: 'com.example.source' },
    outboundService: async request => {
      const url = new URL(request.url);
      if (url.hostname === 'api.github.com') {
        apiCalls++;
        return Response.json([
          { id: 124, tag_name: 'v2', draft: false, prerelease: false, published_at: '2026-10-12T00:00:00Z', assets: [
            { id: 3, name: 'App.apk', size: 123, browser_download_url: 'https://fixtures.example/App.apk' },
          ] },
          { id: 123, tag_name: 'v1', draft: false, prerelease: false, published_at: '2026-10-11T00:00:00Z', assets: [
          { id: 1, name: 'App.ipa', size: bytes.length, browser_download_url: 'https://fixtures.example/App.ipa', updated_at: '2026-10-11T00:00:00Z' },
          { id: 2, name: 'App-SE.ipa', size: bytes.length, browser_download_url: 'https://fixtures.example/App-SE.ipa', updated_at: '2026-10-11T00:00:00Z' },
        ] }], { headers: { ETag: '"release"' } });
      }
      ipaRequests.push({ url: request.url, method: request.method, range: request.headers.get('Range') });
      if (request.method === 'HEAD') return new Response(null, { status: probeStatus, headers: { ETag: '"changed-without-changing-url"', 'Content-Length': '999999' } });
      if (url.pathname === '/bad.ipa') return new Response('missing', { status: 404 });
      const body = url.pathname === '/bad-icon.ipa' ? brokenIcon : bytes;
      const range = request.headers.get('Range'), suffix = /^bytes=-(\d+)$/.exec(range), exact = /^bytes=(\d+)-(\d+)$/.exec(range);
      const start = suffix ? Math.max(0, body.length - Number(suffix[1])) : Number(exact[1]);
      const end = suffix ? body.length - 1 : Number(exact[2]);
      return new Response(body.subarray(start, end + 1), { status: 206, headers: { 'Content-Range': `bytes ${start}-${end}/${body.length}`, ETag: '"fixture"' } });
    },
  }));
  const call = async (path, method = 'GET', body, secret = token) => {
    const response = await mf.dispatchFetch(`https://source.example${path}`, { method, headers: { Authorization: `Bearer ${secret}`, 'Content-Type': 'application/json' }, ...(body ? { body: JSON.stringify(body) } : {}) });
    return { status: response.status, data: await response.json() };
  };
  const waitFor = async (id, status) => {
    for (let i = 0; i < 100; i++) {
      const state = (await call('/api/catalog')).data;
      const entry = state.entries.find(e => e.id === id);
      if (entry.status === status) return state;
      await new Promise(r => setTimeout(r, 50));
    }
    assert.fail(`entry did not reach ${status}`);
  };
  try {
    assert.equal((await call('/api/catalog', 'GET', null, 'invalid')).status, 401);
    assert.equal((await call('/source.json')).data.apps.length, 0);
    const create = await call('/api/entries', 'POST', { revision: 0, config: { kind: 'url', url: 'https://fixtures.example/App.ipa' } });
    assert.equal(create.status, 201);
    const id = create.data.entry.id;
    assert.equal((await call('/source.json')).data.apps.length, 0);
    const ready = await waitFor(id, 'ready');
    assert.equal(ready.entries[0].current.metadata.name, '验证 & Range');
    const iconHash = ready.entries[0].current.inspection.icon.sha256;
    assert.equal((await mf.dispatchFetch(`https://source.example/app-icons/${iconHash}.png`)).status, 404, 'unconfirmed apps must not expose their icons');
    assert.equal((await call(`/api/entries/${id}/confirm`, 'POST', { revision: 0 })).status, 409);
    assert.equal((await call(`/api/entries/${id}/confirm`, 'POST', { revision: ready.revision })).status, 200);
    const source = (await call('/source.json')).data;
    assert.equal(source.apps[0].downloadURL, 'https://fixtures.example/App.ipa');
    assert.equal(source.apps[0].bundleIdentifier, 'com.example.range');
    assert.equal(source.apps[0].iconURL, `https://source.example/app-icons/${iconHash}.png`);
    const icon = await mf.dispatchFetch(source.apps[0].iconURL);
    assert.equal(icon.headers.get('Content-Type'), 'image/png');
    assert.deepEqual([...new Uint8Array(await icon.arrayBuffer()).slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
    const head = await mf.dispatchFetch(source.apps[0].iconURL, { method: 'HEAD' });
    assert.equal(head.status, 200); assert.equal((await head.arrayBuffer()).byteLength, 0);
    assert.equal((await mf.dispatchFetch(source.apps[0].iconURL, { headers: { 'If-None-Match': head.headers.get('ETag') } })).status, 304);
    assert.equal((await call('/source.json?legacy=1')).data.apps.length, 0, 'unselected variants must not enter the old-client source');
    await call(`/api/entries/${id}/presentation`, 'POST', {
      revision: (await call('/api/catalog')).data.revision, developerName: 'Test', description: '',
      iconURL: 'https://source.example/icon.png', legacyDefault: true,
    });
    const legacy = (await call('/source.json?legacy=1')).data;
    assert.equal(legacy.apps.length, 1);
    assert.equal(legacy.apps[0].appID, id);
    assert.equal(legacy.apps[0].iconURL, source.apps[0].iconURL, 'extracted icons take precedence over migrated presentation URLs');
    assert.equal(legacy.sourceURL, 'https://source.example/sources/test.json?legacy=1');
    const original = (await call('/api/catalog')).data.entries.find(e => e.id === id);
    const checkUnchanged = async () => {
      const entry = (await call('/api/catalog')).data.entries.find(e => e.id === id);
      assert.deepEqual(entry.current, original.current, 'availability checks preserve metadata, icon and inspection even if headers change');
      assert.deepEqual(entry.history, original.history);
      assert.deepEqual((await call('/source.json')).data.apps, legacy.apps, 'failed and successful availability checks preserve the public app');
    };
    ipaRequests.length = 0;
    await call('/api/sync', 'POST', {});
    await waitFor(id, 'succeeded');
    assert.deepEqual(ipaRequests, [{ url: 'https://fixtures.example/App.ipa', method: 'HEAD', range: null }], 'bulk sync uses only HEAD for unchanged URL subscriptions');
    await checkUnchanged();
    probeStatus = 404; ipaRequests.length = 0;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    const missing = await waitFor(id, 'failed');
    assert.equal(missing.entries.find(e => e.id === id).error.code, 'DOWNLOAD_INACCESSIBLE');
    assert.equal(ipaRequests.length, 1);
    await checkUnchanged();
    probeStatus = 200; ipaRequests.length = 0;
    await call(`/api/entries/${id}/sync`, 'POST', {});
    await waitFor(id, 'succeeded');
    assert.deepEqual(ipaRequests.map(r => r.method), ['HEAD']);
    await checkUnchanged();
    const discovery = await call('/api/discover', 'POST', { config: { kind: 'github', repository: 'owner/repo' } });
    assert.equal(discovery.status, 200, JSON.stringify(discovery.data));
    assert.equal(discovery.data.candidates.length, 2);
    assert.ok(discovery.data.candidates.every(candidate => candidate.tag === 'v1' && candidate.suggestedTagPrefix === ''), 'discover skips the newer Android-only release and keeps plain version prefix empty');
    const dualDiscovery = await call('/api/discover', 'POST', { config: { kind: 'github', repository: 'owner/repo', tagPrefix: ' build- | v ', assetPattern: 'App.ipa', includePrereleases: true } });
    assert.equal(dualDiscovery.status, 200);
    assert.deepEqual(dualDiscovery.data.candidates.map(candidate => [candidate.tag, candidate.suggestedTagPrefix]), [['v1', 'build-|v']], 'the real API accepts both prefixes through the existing string field');
    const invalidPrefixes = await call('/api/discover', 'POST', { config: { kind: 'github', repository: 'owner/repo', tagPrefix: 'build-|' } });
    assert.equal(invalidPrefixes.data.error.code, 'INVALID_RULE', 'an empty alternative must not widen matching to every tag');
    const state = (await call('/api/catalog')).data;
    const ambiguous = await call('/api/entries', 'POST', { revision: state.revision, config: { kind: 'github', repository: 'owner/repo', assetPattern: '*.ipa' } });
    const failed = await waitFor(ambiguous.data.entry.id, 'failed');
    assert.equal(failed.entries.find(e => e.id === ambiguous.data.entry.id).error.code, 'ASSET_AMBIGUOUS');
    assert.equal(apiCalls, 1, 'subscriptions share a release cache');
    assert.equal((await call('/source.json')).data.apps.length, 1);
    await call(`/api/entries/${id}`, 'PATCH', { revision: failed.revision, config: { kind: 'url', url: 'https://fixtures.example/bad-icon.ipa' } });
    const iconFailure = await waitFor(id, 'failed');
    assert.equal(iconFailure.entries.find(e => e.id === id).error.code, 'ICON_EXTRACTION_FAILED');
    assert.equal((await call('/source.json')).data.apps[0].iconURL, source.apps[0].iconURL, 'a corrupt new icon must preserve the previous public version');
    const edited = await call(`/api/entries/${id}`, 'PATCH', { revision: iconFailure.revision, config: { kind: 'url', url: 'https://fixtures.example/bad.ipa' } });
    assert.equal(edited.status, 200);
    const broken = await waitFor(id, 'failed');
    assert.equal(broken.entries.find(e => e.id === id).error.code, 'DOWNLOAD_INACCESSIBLE');
    assert.equal((await call('/source.json')).data.apps[0].downloadURL, 'https://fixtures.example/App.ipa');
    const latest = (await call('/api/catalog')).data;
    ipaRequests.length = 0;
    await call(`/api/entries/${id}`, 'PATCH', { revision: latest.revision, config: { kind: 'url', url: 'https://fixtures.example/changed.ipa' } });
    const changed = await waitFor(id, 'succeeded');
    const changedEntry = changed.entries.find(e => e.id === id);
    assert.equal(changedEntry.current.downloadURL, 'https://fixtures.example/changed.ipa');
    assert.equal(changedEntry.current.inspection.icon.sha256, iconHash);
    assert.equal(changedEntry.current.inspection.requestCount, 1, 'the whole fixture fits in the tail');
    assert.equal(changedEntry.history.length, 1);
    assert.deepEqual(ipaRequests, [{ url: changedEntry.current.downloadURL, method: 'GET', range: 'bytes=-65557' }]);
    assert.equal((await call('/api/entries', 'POST', { revision: changed.revision, config: { kind: 'url', url: 'https://fixtures.example/App.ipa' }, metadata: { name: 'fake' } })).data.error.code, 'MANUAL_METADATA_DISABLED');
    const batchPath = '/api/entries/batch', statusPath = '/api/entries/status';
    const configs = ['one', 'two'].map(name => ({ kind: 'url', url: `https://fixtures.example/${name}.ipa` }));
    const revision = changed.revision;
    // Auth rejects before reading the body. Avoid reusing a socket closed by workerd.
    for (const path of [batchPath, statusPath]) {
      const denied = await mf.dispatchFetch(`https://source.example${path}`, {
        method: 'POST', headers: { Authorization: 'Bearer invalid', 'Content-Type': 'application/json', Connection: 'close' },
        body: JSON.stringify({ revision, configs, ids: [id] }),
      });
      assert.equal(denied.status, 401);
      assert.equal((await denied.json()).error.code, 'UNAUTHORIZED');
    }
    assert.equal((await call(batchPath, 'POST', { revision, configs: [configs[0], { kind: 'url', url: 'bad' }] })).status, 422);
    assert.equal((await call(batchPath, 'POST', { revision, configs: Array(200).fill(configs[0]) })).data.error.code, 'ENTRY_LIMIT');
    const beforeBatch = (await call('/api/catalog')).data;
    assert.equal(beforeBatch.supportsBatchSubscriptions, true);
    assert.equal(beforeBatch.entries.length, changed.entries.length);
    const batch = await call(batchPath, 'POST', { revision, configs });
    assert.equal(batch.status, 201);
    assert.deepEqual(batch.data.entries.map(e => e.config.url), configs.map(c => c.url));
    assert.equal(batch.data.revision, revision + 1);
    assert.equal((await call(batchPath, 'POST', { revision, configs })).status, 409);
    for (const entry of batch.data.entries) await waitFor(entry.id, 'ready');
    const ids = batch.data.entries.map(e => e.id);
    const status = await call(statusPath, 'POST', { ids, revision: batch.data.revision });
    assert.equal(status.status, 200);
    assert.deepEqual(status.data.entries.map(e => e.id), ids);
    assert.ok(status.data.entries.every(e => e.status === 'ready' && e.current.metadata.name && !e.current.inspection.requests && !e.history.length));
    assert.equal(status.data.jobs, undefined);
    assert.equal((await call(statusPath, 'POST', { ids: [id], revision })).data.refresh, true, 'do not advance over unrelated changes');
    const backup = (await call('/api/export')).data;
    assert.equal(JSON.stringify(backup).includes(token), false);
    const beforeRestore = (await call('/api/catalog')).data;
    const tampered = structuredClone(backup); tampered.entries[0].current.metadata.name = 'edited manually';
    assert.equal((await call('/api/restore', 'POST', { revision: beforeRestore.revision, backup: tampered })).data.error.code, 'INVALID_BACKUP');
    // Reordered JSON keys must still verify, as native JSON serializers reorder objects.
    const reordered = Object.fromEntries(Object.entries(backup).reverse());
    assert.equal((await call('/api/restore', 'POST', { revision: beforeRestore.revision, backup: reordered })).status, 200);
    const restored = (await call('/api/catalog')).data;
    assert.equal(restored.entries[0].id, id);
    assert.equal(restored.entries[0].current.metadata.name, '验证 & Range');
    assert.equal(restored.entries[0].published, true);
    assert.equal((await call(`/api/entries/${id}/attest`, 'POST', { revision: restored.revision, sha256: '0'.repeat(64) })).data.error.code, 'DIGEST_UNVERIFIED');
    const newToken = 'rotated-test-token-with-at-least-32-characters';
    assert.equal((await call('/api/token', 'POST', { token: newToken })).status, 200);
    assert.equal((await call('/api/catalog')).status, 401);
    assert.equal((await call('/api/catalog', 'GET', null, newToken)).status, 200);
  } finally { await mf.dispose(); }
});

test('Forced bulk sync preserves ETag 304 revalidation, coalesces shared repos, and runs entries concurrently', async () => {
  const bytes = Buffer.from(fixtures.find(x => x.id === 'icon-png').base64, 'base64');
  const token = 'concurrent-bulk-sync-token-at-least-32-chars';
  const bundle = await build({
    entryPoints: [new URL('../src/index.mjs', import.meta.url).pathname], bundle: true, write: false,
    format: 'esm', platform: 'node', external: ['cloudflare:workers'], loader: { '.png': 'binary' },
    plugins: [{ name: 'wasm', setup(b) { b.onResolve({ filter: /decoder\.wasm$/ }, () => ({ path: './decoder.wasm', external: true })); } }],
  });
  let githubRequests = 0;
  let conditional304s = 0;
  let activeProbes = 0;
  let maxConcurrentProbes = 0;
  const slow = Promise.withResolvers();
  const slots = Array.from({ length: 7 }, () => Promise.withResolvers());
  const started = [];
  const mf = new Miniflare(convertV4MiniflareOptions({
    modulesRoot: '/worker',
    modules: [
      { type: 'ESModule', path: '/worker/index.mjs', contents: bundle.outputFiles[0].text },
      { type: 'CompiledWasm', path: '/worker/decoder.wasm', contents: readFileSync(new URL('../vendor/lzfse/decoder.wasm', import.meta.url)) },
    ],
    compatibilityDate: '2026-05-22', compatibilityFlags: ['nodejs_compat'],
    durableObjects: { CATALOG: { className: 'Catalog', useSQLite: true } },
    bindings: { ADMIN_TOKEN: token, SOURCE_ID: 'fast', SOURCE_NAME: 'Fast Source', SOURCE_IDENTIFIER: 'com.example.fast' },
    outboundService: async request => {
      const url = new URL(request.url);
      if (url.hostname === 'api.github.com') {
        githubRequests++;
        await new Promise(resolve => setTimeout(resolve, 20));
        if (request.headers.get('If-None-Match') === '"v1-etag"') {
          conditional304s++;
          return new Response(null, { status: 304, headers: { ETag: '"v1-etag"' } });
        }
        return Response.json([
          { id: 10, tag_name: 'a-v1.0.0', draft: false, prerelease: false, published_at: '2026-10-12T00:00:00Z', assets: [
            { id: 1, name: 'AppA.ipa', size: bytes.length, browser_download_url: 'https://fixtures.example/AppA.ipa', updated_at: '2026-10-12T00:00:00Z' },
          ] },
          { id: 11, tag_name: 'b-v1.0.0', draft: false, prerelease: false, published_at: '2026-10-12T00:00:00Z', assets: [
            { id: 2, name: 'AppB.ipa', size: bytes.length, browser_download_url: 'https://fixtures.example/AppB.ipa', updated_at: '2026-10-12T00:00:00Z' },
          ] },
        ], { headers: { ETag: '"v1-etag"' } });
      }
      if (url.pathname === '/slow.ipa') await slow.promise;
      if (url.pathname.startsWith('/slot-')) {
        const index = Number(url.pathname.slice(6, 7));
        started.push(index);
        await slots[index].promise;
      }
      if (request.method === 'HEAD') {
        activeProbes++;
        maxConcurrentProbes = Math.max(maxConcurrentProbes, activeProbes);
        await new Promise(resolve => setTimeout(resolve, 40));
        activeProbes--;
        return new Response(null, { status: 200, headers: { 'Content-Length': String(bytes.length), ETag: '"fixture"' } });
      }
      const range = request.headers.get('Range'), suffix = /^bytes=-(\d+)$/.exec(range), exact = /^bytes=(\d+)-(\d+)$/.exec(range);
      const start = suffix ? Math.max(0, bytes.length - Number(suffix[1])) : Number(exact[1]);
      const end = suffix ? bytes.length - 1 : Number(exact[2]);
      return new Response(bytes.subarray(start, end + 1), { status: 206, headers: { 'Content-Range': `bytes ${start}-${end}/${bytes.length}`, ETag: '"fixture"' } });
    },
  }));
  const call = async (path, method = 'GET', body) => {
    const response = await mf.dispatchFetch(`https://source.example${path}`, {
      method, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    return { status: response.status, data: await response.json() };
  };
  const waitAll = async (status) => {
    for (let i = 0; i < 120; i++) {
      const state = (await call('/api/catalog')).data;
      if (state.entries.every((e, i) => e.status === (Array.isArray(status) ? status[i] : status))) return state;
      await new Promise(r => setTimeout(r, 40));
    }
    assert.fail(`entries did not all reach ${status}`);
  };
  try {
    const configs = [
      { kind: 'github', repository: 'owner/shared', tagPrefix: 'a-' },
      { kind: 'github', repository: 'owner/shared', tagPrefix: 'b-' },
      { kind: 'url', url: 'https://fixtures.example/Direct1.ipa' },
      { kind: 'url', url: 'https://fixtures.example/Direct2.ipa' },
      { kind: 'url', url: 'https://fixtures.example/Direct3.ipa' },
    ];
    for (const config of configs) {
      const rev = (await call('/api/catalog')).data.revision;
      const created = await call('/api/entries', 'POST', { revision: rev, config });
      assert.equal(created.status, 201);
    }
    const ready = await waitAll('ready');
    for (const entry of ready.entries) {
      const rev = (await call('/api/catalog')).data.revision;
      assert.equal((await call(`/api/entries/${entry.id}/confirm`, 'POST', { revision: rev })).status, 200);
    }
    githubRequests = 0;
    conditional304s = 0;
    maxConcurrentProbes = 0;
    const bulk = await call('/api/sync', 'POST', { force: true });
    assert.equal(bulk.status, 202);
    assert.deepEqual(bulk.data, { accepted: true, forced: true });
    await waitAll('succeeded');
    assert.equal(githubRequests, 1, 'forced bulk sync coalesces both subscriptions for the shared GitHub repo into one request');
    assert.equal(conditional304s, 1, 'forced bulk sync preserves ETag so unchanged repos hit 304');
    assert.ok(maxConcurrentProbes >= 2, `expected concurrent URL HEAD probes, saw max ${maxConcurrentProbes}`);

    // Restore queues both new entries in a single alarm, independent of POST timing.
    const entries = ['slow', 'fast'].map(name => ({
      id: crypto.randomUUID(), config: { kind: 'url', url: `https://fixtures.example/${name}.ipa` },
    }));
    const { revision, settings } = (await call('/api/catalog')).data;
    const restored = await call('/api/restore', 'POST', { revision, backup: { schemaVersion: 1, settings, entries } });
    assert.equal(restored.status, 200);
    const state = await waitAll(['parsing', 'ready']);
    assert.equal((await call(`/api/entries/${entries[1].id}/confirm`, 'POST', { revision: state.revision })).status, 200);
    const later = await call('/api/entries', 'POST', {
      revision: (await call('/api/catalog')).data.revision,
      config: { kind: 'url', url: 'https://fixtures.example/later.ipa' },
    });
    assert.equal(later.status, 201);
    await waitAll(['parsing', 'succeeded', 'ready']);
    slow.resolve();
    await waitAll(['ready', 'succeeded', 'ready']);
    const configsAtLimit = slots.map((_, i) => ({ kind: 'url', url: `https://fixtures.example/slot-${i}.ipa` }));
    const batch = await call('/api/entries/batch', 'POST', {
      revision: (await call('/api/catalog')).data.revision, configs: configsAtLimit,
    });
    assert.equal(batch.status, 201);
    const initial = ['ready', 'succeeded', 'ready'];
    await waitAll([...initial, ...Array(6).fill('parsing'), 'queued']);
    slots[2].resolve();
    await waitAll([...initial, 'parsing', 'parsing', 'ready', 'parsing', 'parsing', 'parsing', 'parsing']);
    slots.forEach(slot => slot.resolve());
    await waitAll([...initial, ...Array(7).fill('ready')]);
    assert.deepEqual(started.sort(), [0, 1, 2, 3, 4, 5, 6], 'each queued task ran once');
  } finally {
    slow.resolve();
    slots.forEach(slot => slot.resolve());
    await mf.dispose();
  }
});
