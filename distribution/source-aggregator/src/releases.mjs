import { SourceError } from './errors.mjs';
import { glob, publicURL, tagPrefixes } from './urls.mjs';
import { githubHeaders, privateRepository } from './github-assets.mjs';

function plainVersion(candidate) {
  if (typeof candidate !== 'string') return null;
  if (!/^v?\d+\./i.test(candidate) && !/^v\d/i.test(candidate)) return null;
  const version = candidate.replace(/^v/i, '');
  return /^\d+(?:\.\d+)*(?:-[a-z0-9-]+(?:\.[a-z0-9-]+)*)?(?:\+[a-z0-9-]+(?:\.[a-z0-9-]+)*)?$/i.test(version) ? version : null;
}

// Extract an app/track prefix from a Release tag such as "quantumult-x-v1.9.0-b973"
// -> "quantumult-x-". Plain version tags like "v1.98.26" or "8.42.3" return "".
export function inferTagPrefix(tag) {
  if (typeof tag !== 'string' || !tag) return '';
  if (plainVersion(tag)) return '';
  const prefixPattern = /^[a-z][a-z0-9.]*(?:[-_/][a-z0-9.]+)*[-_/]$/i;
  for (let index = 0; index < tag.length; index++) {
    const ch = tag[index];
    if (ch !== '-' && ch !== '_' && ch !== '/') continue;
    const prefix = tag.slice(0, index + 1);
    if (!prefixPattern.test(prefix)) continue;
    if (plainVersion(tag.slice(index + 1))) return prefix;
  }
  const build = /^([a-z][a-z0-9.]*(?:[-_/][a-z0-9.]+)*[-_/])(?:[a-f0-9]{6,}|\d{2,}|b\d+|latest|nightly|next)$/i.exec(tag);
  return build ? build[1] : '';
}

// Match the whole tag, including optional project/platform prefixes. Require
// a v or a dotted core so an isolated build number is not a release version.
export function versionFromTag(tag) {
  if (typeof tag !== 'string') return null;
  const inferred = inferTagPrefix(tag);
  if (inferred) {
    const version = plainVersion(tag.slice(inferred.length));
    if (version) return version;
  }
  const candidate = tag.replace(/^(?:[a-z][a-z0-9]*[-_/])*?(?=v?\d)/i, '');
  return plainVersion(candidate);
}

// Older history imports have a GitHub-verified asset URL and digest but no tag.
function importedTag(record) {
  if (!record.sha256) return null;
  const match = /^https:\/\/github\.com\/[^/]+\/[^/]+\/releases\/download\/([^?#]+)\/[^/?#]+$/.exec(record.downloadURL);
  if (!match) return null;
  try { return decodeURIComponent(match[1]); } catch { return null; }
}

// Derive the source version at read time. Keep inspection data, fingerprints
// and signed backups in their original IPA form, including on existing entries.
export function sourceEntry(entry) {
  if (entry.config.kind !== 'github') return entry;
  const resolve = record => {
    if (!record) return record;
    const version = versionFromTag(record.tag ?? importedTag(record));
    if (!version || version === record.metadata.version) return record;
    return { ...record, metadata: { ...record.metadata, version } };
  };
  return { ...entry, current: resolve(entry.current), history: entry.history.map(resolve) };
}

const inFlightByCache = new WeakMap();
function inFlightMap(cache) {
  let map = inFlightByCache.get(cache);
  if (!map) { map = new Map(); inFlightByCache.set(cache, map); }
  return map;
}

async function loadRepositoryReleases(config, env, cache, cacheKey, transport) {
  const previous = await cache.get(cacheKey);
  if (previous && typeof previous.requiresAuthentication === 'boolean' && Date.now() - previous.checkedAt < 60000) {
    return { releases: previous.releases, requiresAuthentication: previous.requiresAuthentication };
  }
  const headers = githubHeaders(env);
  if (previous?.etag) headers['If-None-Match'] = previous.etag;
  const [authResult, firstResult] = await Promise.allSettled([
    privateRepository(config.repository, env, transport),
    transport(`https://api.github.com/repos/${config.repository}/releases?per_page=100&page=1`, {
      headers, redirect: 'manual', signal: AbortSignal.timeout(15000),
    }),
  ]);
  if (authResult.status === 'rejected') {
    if (firstResult.status === 'fulfilled') await firstResult.value.body?.cancel();
    throw authResult.reason;
  }
  if (firstResult.status === 'rejected') throw firstResult.reason;
  const requiresAuthentication = authResult.value;
  let etag = null;
  let releases = [];
  for (let page = 1; page <= 10; page++) {
    const response = page === 1 ? firstResult.value : await transport(`https://api.github.com/repos/${config.repository}/releases?per_page=100&page=${page}`, {
      headers: { ...headers, 'If-None-Match': '' }, redirect: 'manual', signal: AbortSignal.timeout(15000),
    });
    if (page === 1 && response.status === 304 && previous) {
      await response.body?.cancel();
      releases = previous.releases; etag = previous.etag; break;
    }
    if (!response.ok) {
      await response.body?.cancel();
      const limited = response.status === 429 || (response.status === 403 && response.headers.get('x-ratelimit-remaining') === '0');
      throw new SourceError(limited ? 'GITHUB_RATE_LIMIT' : 'GITHUB_UNAVAILABLE', limited ? 'GitHub API 已限流，请稍后重试' : `无法读取 GitHub Release（HTTP ${response.status}）`, 422, limited || response.status >= 500);
    }
    // Release notes are capped before persistence; token and transient API headers never persist.
    const reader = response.body.getReader();
    const chunks = []; let count = 0;
    for (;;) {
      const { value, done } = await reader.read(); if (done) break;
      count += value.length;
      if (count > 4 * 1024 * 1024) { await reader.cancel(); throw new SourceError('RELEASE_RESPONSE_LIMIT', 'GitHub Release 响应超过处理限额'); }
      chunks.push(value);
    }
    const bytes = new Uint8Array(count); let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
    let raw;
    try { raw = JSON.parse(new TextDecoder().decode(bytes)); } catch { throw new SourceError('GITHUB_RESPONSE_INVALID', 'GitHub Release 返回内容无效'); }
    if (!Array.isArray(raw)) throw new SourceError('GITHUB_RESPONSE_INVALID', 'GitHub Release 返回内容无效');
    if (page === 1) etag = response.headers.get('etag');
    releases.push(...raw.filter(x => !x.draft).map(x => ({
      id: x.id, tag: x.tag_name, prerelease: x.prerelease, publishedAt: x.published_at,
      notes: String(x.body ?? '').slice(0, 2000),
      assets: (x.assets ?? []).filter(a => /\.ipa$/i.test(a.name)).map(a => ({
        id: a.id, name: a.name, size: a.size, url: a.browser_download_url, updatedAt: a.updated_at,
      })),
    })));
    if (JSON.stringify(releases).length > 1024 * 1024) throw new SourceError('RELEASE_SCAN_LIMIT', 'Release 列表超过处理限额，请缩小仓库范围');
    if (!response.headers.get('link')?.includes('rel="next"')) break;
    if (page === 10) throw new SourceError('RELEASE_SCAN_LIMIT', 'Release 列表超过扫描限额，请缩小仓库范围');
  }
  await cache.put(cacheKey, { etag, releases, requiresAuthentication, checkedAt: Date.now() });
  return { releases, requiresAuthentication };
}

async function eligibleReleases(config, env, cache, transport = fetch) {
  const prefixes = tagPrefixes(config.tagPrefix);
  // Cache a bounded complete release listing, shared by subscriptions to this repo.
  const cacheKey = `github:${config.repository.toLowerCase()}`;
  const pending = inFlightMap(cache);
  let load = pending.get(cacheKey);
  if (!load) {
    load = loadRepositoryReleases(config, env, cache, cacheKey, transport).finally(() => {
      if (pending.get(cacheKey) === load) pending.delete(cacheKey);
    });
    pending.set(cacheKey, load);
  }
  const { releases, requiresAuthentication } = await load;
  const eligible = releases.filter(x => (config.includePrereleases || !x.prerelease) && (!prefixes.length || prefixes.some(prefix => x.tag.startsWith(prefix))));
  eligible.sort((a, b) => Date.parse(b.publishedAt) - Date.parse(a.publishedAt) || b.id - a.id);
  if (!eligible.length) throw new SourceError('RELEASE_NOT_FOUND', '没有找到符合 tag 和预发布规则的 Release');
  return { eligible, prefixes, requiresAuthentication };
}

function mapReleaseAssets(release, config, requiresAuthentication, extra = {}) {
  return release.assets.filter(a => !config.assetPattern || glob(config.assetPattern, a.name)).map(a => ({
    ...a, url: publicURL(a.url), releaseId: release.id, tag: release.tag, publishedAt: release.publishedAt, notes: release.notes,
    ...extra,
    ...(requiresAuthentication ? { privateAsset: { repository: config.repository, id: a.id, name: a.name, size: a.size } } : {}),
  }));
}

export async function releaseCandidates(config, env, cache, transport = fetch) {
  const { eligible, requiresAuthentication } = await eligibleReleases(config, env, cache, transport);
  // Android-only releases and unrelated IPA variants must not hide an older matching IPA.
  const release = eligible.find(x => x.assets.some(a => !config.assetPattern || glob(config.assetPattern, a.name)));
  if (!release) throw new SourceError('ASSET_NOT_FOUND', '符合 tag 和预发布规则的 Release 中没有符合匹配规则的 IPA 附件');
  return mapReleaseAssets(release, config, requiresAuthentication);
}

// Discovery returns the latest release per distinct tag prefix family so multi-app
// archive repositories surface every app for selection with an inferred tagPrefix.
export async function discoverCandidates(config, env, cache, transport = fetch) {
  const { eligible, prefixes, requiresAuthentication } = await eligibleReleases(config, env, cache, transport);
  const withAssets = eligible.filter(x => x.assets.some(a => !config.assetPattern || glob(config.assetPattern, a.name)));
  if (!withAssets.length) throw new SourceError('ASSET_NOT_FOUND', '符合 tag 和预发布规则的 Release 中没有符合匹配规则的 IPA 附件');
  const resolvedPrefix = (inferred, multipleFamilies) => {
    const safeInferred = inferred.length <= 100 ? inferred : '';
    if (!prefixes.length) return safeInferred;
    if (multipleFamilies && safeInferred && prefixes.some(prefix => safeInferred.startsWith(prefix))) return safeInferred;
    return config.tagPrefix ?? '';
  };
  if (config.assetPattern) {
    const release = withAssets[0];
    const suggestedTagPrefix = resolvedPrefix(inferTagPrefix(release.tag), false);
    return mapReleaseAssets(release, config, requiresAuthentication, { suggestedTagPrefix });
  }
  const selected = [];
  const seenFamilies = new Set();
  for (const release of withAssets) {
    const inferred = inferTagPrefix(release.tag);
    const family = inferred.toLowerCase();
    if (seenFamilies.has(family)) continue;
    seenFamilies.add(family);
    selected.push({ release, inferred });
    if (selected.length >= 50) break;
  }
  const multipleFamilies = selected.length > 1;
  return selected.flatMap(({ release, inferred }) =>
    mapReleaseAssets(release, config, requiresAuthentication, {
      suggestedTagPrefix: resolvedPrefix(inferred, multipleFamilies),
    }));
}

export function chooseCandidate(candidates) {
  if (candidates.length !== 1) throw new SourceError('ASSET_AMBIGUOUS', '匹配到多个 IPA，请选择附件或调整匹配规则', 422, false, candidates);
  return candidates[0];
}
