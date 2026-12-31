import test from 'node:test';
import assert from 'node:assert/strict';
import { releaseCandidates, discoverCandidates, chooseCandidate, sourceEntry, versionFromTag, inferTagPrefix } from '../src/releases.mjs';
import { subscription } from '../src/urls.mjs';

test('parses complete version tags without treating build IDs or malformed tags as versions', () => {
  for (const [tag, version] of [
    ['v1.98.26', '1.98.26'], ['V2', '2'], ['8.42.3', '8.42.3'],
    ['u4-v2.6.2.7', '2.6.2.7'], ['upstream-8.42.0', '8.42.0'],
    ['ios-v1.17-beta-build30', '1.17-beta-build30'], ['release/v2.0-rc.1+build.7', '2.0-rc.1+build.7'],
  ]) assert.equal(versionFromTag(tag), version, tag);
  for (const tag of [null, '', 'latest', 'build-next', 'build-c39c67baf6f9', 'build-123', '2026-12-24',
    'v1..3', 'v1.2.', 'v1.2-rc..1', 'v1.2+', 'v1.2+bad+build', 'v1.2/file.ipa']) {
    assert.equal(versionFromTag(tag), null, tag);
  }
});

test('existing iCTRL records use each release tag while preserving the IPA and direct subscriptions', () => {
  const metadata = { name: 'iCTRL', version: '1.0.0', buildVersion: '1' };
  const record = tag => ({ tag, metadata, inspection: { metadata },
    downloadURL: 'https://github.com/OpenMinis/iCTRL/releases/download/' + tag + '/iCTRL.ipa' });
  const entry = { config: { kind: 'github' }, current: record('v1.98.26'),
    history: [record('v1.98.16'), record('nightly')] };
  const original = structuredClone(entry);
  const result = sourceEntry(entry);
  assert.deepEqual(result.current.metadata, { ...metadata, version: '1.98.26' });
  assert.equal(result.current.inspection.metadata.version, '1.0.0');
  assert.deepEqual(result.history.map(v => v.metadata.version), ['1.98.16', '1.0.0']);
  assert.deepEqual(entry, original);
  const direct = { ...entry, config: { kind: 'url', url: entry.current.downloadURL } };
  assert.deepEqual(sourceEntry(direct), direct);
});

function release(id, tag, names, options = {}) {
  return {
    id, tag_name: tag, published_at: `2026-10-${String(id).padStart(2, '0')}T00:00:00Z`,
    draft: false, prerelease: false, body: `Notes for ${tag}`,
    assets: names.map((name, index) => ({
      id: id * 10 + index, name, size: 123,
      browser_download_url: `https://downloads.example/${tag}/${name}`,
    })),
    ...options,
  };
}

function listing(pages) {
  const values = new Map();
  const cache = { get: async key => values.get(key), put: async (key, value) => values.set(key, value) };
  let calls = 0;
  const transport = async url => {
    calls++;
    const page = Number(new URL(url).searchParams.get('page'));
    return Response.json(pages[page - 1], {
      headers: page < pages.length ? { Link: `<https://api.github.com/releases?page=${page + 1}>; rel="next"` } : {},
    });
  };
  return { cache, transport, calls: () => calls };
}

test('finds the newest IPA across empty and Android-only releases and paginated history', async () => {
  const source = listing([
    [release(11, '8.41.3', ['bangumi.apk']), release(10, '8.41.2', [])],
    [release(8, '8.40.2', ['bangumi_v8.40.2.ipa']), release(9, '8.41.1', ['bangumi_v8.41.1.ipa'])],
  ]);
  const config = { repository: 'czy0729/Bangumi' };
  const candidates = await releaseCandidates(config, {}, source.cache, source.transport);
  assert.deepEqual(candidates.map(x => [x.tag, x.name]), [['8.41.1', 'bangumi_v8.41.1.ipa']]);
  assert.equal(candidates[0].notes, 'Notes for 8.41.1');
  assert.equal(candidates[0].releaseId, 9);
  assert.equal(candidates[0].url, 'https://downloads.example/8.41.1/bangumi_v8.41.1.ipa');
  assert.equal(source.calls(), 2);
  assert.deepEqual(await releaseCandidates(config, {}, source.cache, source.transport), candidates);
  assert.equal(source.calls(), 2, 'the cached listing uses the same fallback logic');
});

test('skips nonmatching IPA variants while respecting tag, prerelease and draft rules', async () => {
  const source = listing([[
    release(11, 'ios-draft', ['App.ipa'], { draft: true }),
    release(10, 'android-v10', ['App.ipa']),
    release(9, 'ios-v9', ['App.ipa'], { prerelease: true }),
    release(8, 'ios-v8', ['Other.ipa']),
    release(7, 'ios-v7', ['App.IPA', 'Other.ipa']),
  ]]);
  const config = { repository: 'owner/repo', tagPrefix: 'ios-', assetPattern: 'App.ipa' };
  const candidates = await releaseCandidates(config, {}, source.cache, source.transport);
  assert.deepEqual(candidates.map(x => [x.tag, x.name]), [['ios-v7', 'App.IPA']]);
  const prerelease = await releaseCandidates({ ...config, includePrereleases: true }, {}, source.cache, source.transport);
  assert.equal(prerelease[0].tag, 'ios-v9');
});

test('keeps all matching candidates in the newest qualifying release instead of falling back past ambiguity', async () => {
  const source = listing([[
    release(11, 'v3', []),
    release(10, 'v2', ['App.ipa', 'App-SE.ipa']),
    release(9, 'v1', ['App.ipa']),
  ]]);
  const candidates = await releaseCandidates({ repository: 'owner/repo', assetPattern: 'App*.ipa' }, {}, source.cache, source.transport);
  assert.deepEqual(candidates.map(x => x.tag), ['v2', 'v2']);
  assert.throws(() => chooseCandidate(candidates), { code: 'ASSET_AMBIGUOUS' });
});

test('distinguishes no eligible releases from no matching IPA anywhere in eligible history', async () => {
  const source = listing([[release(11, 'v2', ['App.apk']), release(10, 'v1', ['Other.ipa'])]]);
  await assert.rejects(
    releaseCandidates({ repository: 'owner/repo', tagPrefix: 'missing-' }, {}, source.cache, source.transport),
    { code: 'RELEASE_NOT_FOUND' },
  );
  await assert.rejects(
    releaseCandidates({ repository: 'owner/repo', assetPattern: 'App*.ipa' }, {}, source.cache, source.transport),
    { code: 'ASSET_NOT_FOUND' },
  );
});

test('accepts literal alternative tag prefixes in the existing string config', () => {
  const config = { kind: 'github', repository: 'owner/repo' };
  assert.equal(subscription(config).tagPrefix, '');
  assert.equal(subscription({ ...config, tagPrefix: ' build- ' }).tagPrefix, 'build-');
  const dual = subscription({ ...config, tagPrefix: ' build- | v ' });
  assert.equal(dual.tagPrefix, 'build-|v');
  assert.deepEqual(subscription(JSON.parse(JSON.stringify(dual))), dual, 'client and backup string round trips preserve both prefixes');
  for (const tagPrefix of ['|', '|v', 'build-|', 'build-| |v', 'x'.repeat(101)]) {
    assert.throws(() => subscription({ ...config, tagPrefix }), { code: 'INVALID_RULE' });
  }
});

test('selects either tag family by publication time across pages and cached listings', async () => {
  for (const newest of ['v1.1.4', 'build-next']) {
    const stable = release(9, 'v1.1.4', ['MuseumMuse-unsigned.ipa'], {
      published_at: newest === 'v1.1.4' ? '2026-10-20T00:00:00Z' : '2026-10-19T00:00:00Z',
    });
    const build = release(10, 'build-next', ['MuseumMuse-unsigned.ipa'], {
      prerelease: true, published_at: newest === 'build-next' ? '2026-10-20T00:00:00Z' : '2026-10-19T00:00:00Z',
    });
    const source = listing([
      [release(24, 'other-v9', ['MuseumMuse-unsigned.ipa']),
        release(23, 'v9-draft', ['MuseumMuse-unsigned.ipa'], { draft: true }),
        release(22, 'v8', ['MuseumMuse-compatibility-unsigned.ipa']), stable],
      [build],
    ]);
    const config = subscription({ kind: 'github', repository: 'owner/repo', tagPrefix: 'build-|v', assetPattern: 'MuseumMuse-unsigned.ipa', includePrereleases: true });
    const candidates = await releaseCandidates(config, {}, source.cache, source.transport);
    assert.equal(chooseCandidate(candidates).tag, newest, 'neither tag family nor a higher release ID takes priority over publication time');
    assert.deepEqual(await releaseCandidates(config, {}, source.cache, source.transport), candidates);
    assert.equal(source.calls(), 2, 'cached listings retain the same selection');
    const stableOnly = await releaseCandidates({ ...config, includePrereleases: false }, {}, source.cache, source.transport);
    assert.equal(chooseCandidate(stableOnly).tag, 'v1.1.4', 'the prerelease setting remains effective');
  }
});

test('infers app tag prefixes while leaving plain version and date tags empty', () => {
  for (const [tag, expected] of [
    ['quantumult-x-v1.9.0-b973', 'quantumult-x-'],
    ['bilibili-inter-v3.20.1-b82300200', 'bilibili-inter-'],
    ['v2ray-v1.0.0', 'v2ray-'],
    ['u4-v2.6.2.7', 'u4-'],
    ['upstream-8.42.0', 'upstream-'],
    ['ios-v1.17-beta-build30', 'ios-'],
    ['release/v2.0-rc.1+build.7', 'release/'],
    ['app-2-v1.0.0', 'app-2-'],
    ['build-c39c67baf6f9', 'build-'],
    ['build-123', 'build-'],
    ['build-next', 'build-'],
    ['quantumult-x-latest', 'quantumult-x-'],
    ['v1.98.26', ''],
    ['V2', ''],
    ['8.42.3', ''],
    ['v1.0.0-beta.1', ''],
    ['latest', ''],
    ['2026-12-24', ''],
    ['v1.2/file.ipa', ''],
  ]) {
    assert.equal(inferTagPrefix(tag), expected, tag);
  }
  assert.equal(versionFromTag('v2ray-v1.0.0'), '1.0.0');
  assert.equal(versionFromTag('quantumult-x-v1.9.0-b973'), '1.9.0-b973');
  assert.equal(versionFromTag('bilibili-inter-v3.20.1-b82300200'), '3.20.1-b82300200');
});

test('discovers latest IPA per tag family across releases and infers tagPrefix for multi-app repos', async () => {
  const source = listing([[
    release(15, 'quantumult-x-v1.9.0-b973', ['Quantumult.X_1.9.0.ipa']),
    release(14, 'bilibili-android-v3.20.4-renamed', ['Bilibili_3.20.4_renamed.apks']),
    release(13, 'bilibili-inter-v3.20.1-b82300200', ['Bilibili_3.20.1_82300200.ipa']),
    release(12, 'quantumult-x-v1.8.0-b900', ['Quantumult.X_1.8.0.ipa']),
    release(11, 'bilibili-inter-v3.20.0-b82300100', ['Bilibili_3.20.0_82300100.ipa']),
  ]]);
  const discovered = await discoverCandidates({ repository: 'zh0ngtian/ipa-archive' }, {}, source.cache, source.transport);
  assert.deepEqual(
    discovered.map(x => [x.tag, x.name, x.suggestedTagPrefix]),
    [
      ['quantumult-x-v1.9.0-b973', 'Quantumult.X_1.9.0.ipa', 'quantumult-x-'],
      ['bilibili-inter-v3.20.1-b82300200', 'Bilibili_3.20.1_82300200.ipa', 'bilibili-inter-'],
    ],
  );
  // Each inferred subscription continues to track its own app independently during alternating updates.
  const qx = chooseCandidate(await releaseCandidates({
    repository: 'zh0ngtian/ipa-archive', tagPrefix: 'quantumult-x-', assetPattern: 'Quantumult.X_*.ipa',
  }, {}, source.cache, source.transport));
  const bili = chooseCandidate(await releaseCandidates({
    repository: 'zh0ngtian/ipa-archive', tagPrefix: 'bilibili-inter-', assetPattern: 'Bilibili_*.ipa',
  }, {}, source.cache, source.transport));
  assert.equal(qx.name, 'Quantumult.X_1.9.0.ipa');
  assert.equal(bili.name, 'Bilibili_3.20.1_82300200.ipa');
});

test('keeps single-app repos deduplicated and respects user tagPrefix filters during discovery', async () => {
  const singleApp = listing([[
    release(12, 'v1.0.12', ['SignOs.ipa']),
    release(11, 'v1.0.11', ['SignOs.ipa']),
    release(10, 'v1.0.10', ['SignOs.ipa']),
  ]]);
  const single = await discoverCandidates({ repository: 'zh0ngtian/SignOs' }, {}, singleApp.cache, singleApp.transport);
  assert.deepEqual(single.map(x => [x.tag, x.name, x.suggestedTagPrefix]), [['v1.0.12', 'SignOs.ipa', '']]);

  const multiSubfamily = listing([[
    release(14, 'bilibili-inter-v3.20.1', ['Bilibili_3.20.1.ipa']),
    release(13, 'bilibili-hd-v1.2.0', ['BilibiliHD_1.2.0.ipa']),
    release(12, 'quantumult-x-v1.9.0', ['Quantumult.X_1.9.0.ipa']),
  ]]);
  const filteredMulti = await discoverCandidates({ repository: 'owner/archive', tagPrefix: 'bilibili-' }, {}, multiSubfamily.cache, multiSubfamily.transport);
  assert.deepEqual(
    filteredMulti.map(x => [x.tag, x.suggestedTagPrefix]),
    [['bilibili-inter-v3.20.1', 'bilibili-inter-'], ['bilibili-hd-v1.2.0', 'bilibili-hd-']],
  );
  const filteredSingle = await discoverCandidates({ repository: 'owner/archive', tagPrefix: 'quantumult-' }, {}, multiSubfamily.cache, multiSubfamily.transport);
  assert.deepEqual(filteredSingle.map(x => [x.tag, x.suggestedTagPrefix]), [['quantumult-x-v1.9.0', 'quantumult-']]);
});

test('coalesces concurrent release fetches for the same repository', async () => {
  const store = new Map();
  const cache = { get: async k => store.get(k), put: async (k, v) => store.set(k, v) };
  let calls = 0;
  const transport = async () => {
    calls++;
    await new Promise(resolve => setTimeout(resolve, 25));
    return new Response(JSON.stringify([
      release(20, 'app-a-v1.0.0', ['AppA.ipa']),
      release(19, 'app-b-v2.0.0', ['AppB.ipa']),
    ]), { status: 200, headers: { ETag: '"shared"' } });
  };
  const [a, b] = await Promise.all([
    releaseCandidates({ repository: 'owner/shared', tagPrefix: 'app-a-' }, {}, cache, transport),
    releaseCandidates({ repository: 'owner/shared', tagPrefix: 'app-b-' }, {}, cache, transport),
  ]);
  assert.equal(calls, 1, 'concurrent subscriptions to the same repo share one in-flight GitHub request');
  assert.equal(chooseCandidate(a).name, 'AppA.ipa');
  assert.equal(chooseCandidate(b).name, 'AppB.ipa');
});
