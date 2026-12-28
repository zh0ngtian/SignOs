import { SourceError } from './errors.mjs';
import { glob, publicURL, tagPrefixes } from './urls.mjs';
import { githubHeaders, privateRepository } from './github-assets.mjs';

// Match the whole tag, including optional project/platform prefixes. Require
// a v or a dotted core so an isolated build number is not a release version.
export function versionFromTag(tag) {
  if (typeof tag !== 'string') return null;
  const candidate = tag.replace(/^(?:[a-z][a-z0-9]*[-_/])*?(?=v?\d)/i, '');
  if (!/^v?\d+\./i.test(candidate) && !/^v\d/i.test(candidate)) return null;
  const version = candidate.replace(/^v/i, '');
  return /^\d+(?:\.\d+)*(?:-[a-z0-9-]+(?:\.[a-z0-9-]+)*)?(?:\+[a-z0-9-]+(?:\.[a-z0-9-]+)*)?$/i.test(version) ? version : null;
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

export async function releaseCandidates(config, env, cache, transport = fetch) {
  const prefixes = tagPrefixes(config.tagPrefix);
  // Cache a bounded complete release listing, shared by subscriptions to this repo.
  const cacheKey = `github:${config.repository.toLowerCase()}`;
  const previous = await cache.get(cacheKey);
  let releases, requiresAuthentication = previous?.requiresAuthentication;
  if (previous && typeof requiresAuthentication === 'boolean' && Date.now() - previous.checkedAt < 60000) releases = previous.releases;
  else {
    requiresAuthentication = await privateRepository(config.repository, env, transport);
    const headers = githubHeaders(env);
    if (previous?.etag) headers['If-None-Match'] = previous.etag;
    let etag = null;
    releases = [];
    for (let page = 1; page <= 10; page++) {
      const response = await transport(`https://api.github.com/repos/${config.repository}/releases?per_page=100&page=${page}`, {
        headers: page === 1 ? headers : { ...headers, 'If-None-Match': '' }, redirect: 'manual', signal: AbortSignal.timeout(15000),
      });
      if (page === 1 && response.status === 304 && previous) { releases = previous.releases; etag = previous.etag; break; }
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
  }
  const eligible = releases.filter(x => (config.includePrereleases || !x.prerelease) && (!prefixes.length || prefixes.some(prefix => x.tag.startsWith(prefix))));
  eligible.sort((a, b) => Date.parse(b.publishedAt) - Date.parse(a.publishedAt) || b.id - a.id);
  if (!eligible.length) throw new SourceError('RELEASE_NOT_FOUND', '没有找到符合 tag 和预发布规则的 Release');
  // Android-only releases and unrelated IPA variants must not hide an older matching IPA.
  const release = eligible.find(x => x.assets.some(a => !config.assetPattern || glob(config.assetPattern, a.name)));
  if (!release) throw new SourceError('ASSET_NOT_FOUND', '符合 tag 和预发布规则的 Release 中没有符合匹配规则的 IPA 附件');
  const candidates = release.assets.filter(a => !config.assetPattern || glob(config.assetPattern, a.name)).map(a => ({
    ...a, url: publicURL(a.url), releaseId: release.id, tag: release.tag, publishedAt: release.publishedAt, notes: release.notes,
    ...(requiresAuthentication ? { privateAsset: { repository: config.repository, id: a.id, name: a.name, size: a.size } } : {}),
  }));
  return candidates;
}

export function chooseCandidate(candidates) {
  if (candidates.length !== 1) throw new SourceError('ASSET_AMBIGUOUS', '匹配到多个 IPA，请选择附件或调整匹配规则', 422, false, candidates);
  return candidates[0];
}
