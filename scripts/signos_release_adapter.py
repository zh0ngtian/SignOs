#!/usr/bin/env python3
"""SignOs adapter for the standalone release-coordinator JSON protocol."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
import uuid

from check_release_batch import validate as validate_batch
from cloud_source import Client as SourceClient, credentials as source_credentials
from prepare_github_release import prepare_release
from release_notes import task_notes, make_notes, load_notes, changelog, verify_log


def atomic(path, value):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    temp=path.with_suffix('.tmp');temp.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n');temp.chmod(0o600);os.replace(temp,path)


def version(value):
    if not re.fullmatch(r'\d+\.\d+\.\d+',value):raise ValueError('Invalid version: '+value)
    return tuple(map(int,value.split('.')))


def fingerprint(root):
    digest=hashlib.sha256()
    names=subprocess.check_output(['git','-C',str(root),'ls-files','-z']).decode().split('\0')
    for name in sorted(filter(None,names)):
        if name=='.release-batch.json':continue
        path=root/name;digest.update(name.encode())
        if path.is_file():digest.update(path.read_bytes())
        elif path.is_dir():digest.update(subprocess.check_output(['git','-C',str(path),'rev-parse','HEAD']))
    return digest.hexdigest()


class Adapter:
    def __init__(self,context):
        self.context_path=Path(context);self.data=json.loads(self.context_path.read_text());self.root=Path(self.data['workspace'])
        self.options=self.data['config'].get('options',{})
        self.repository=self.options.get('github_repository','zh0ngtian/SignOs')
        self.private=Path(self.options['ota_config']).expanduser()
        self.config=json.loads(self.private.read_text())
        self.artifacts=self.context_path.parent.parent/'artifacts'/self.data['id'];self.artifacts.mkdir(parents=True,exist_ok=True,mode=0o700)
        self.log=self.artifacts/'adapter.log';self.log.touch(mode=0o600,exist_ok=True)
        self.tls=ssl.create_default_context(cafile=self.config.get('caFile'))

    def progress(self,phase,**fields):
        path=self.data.get('progressPath')
        if path:atomic(path,{'phase':phase,'updatedAt':time.time(),**fields})

    def cmd(self,args,allow_missing=False):
        p=subprocess.run([str(a) for a in args],cwd=self.root,text=True,capture_output=True,
                         env={**os.environ,'GIT_TERMINAL_PROMPT':'0'})
        # Download failures can include expiring signed CDN query parameters.
        stderr = re.sub(r'(https://[^?\s"]+)\?[^\s"]+', r'\1?[redacted]', p.stderr)
        with self.log.open('a') as f:f.write(p.stdout);f.write(stderr)
        if p.returncode:
            if allow_missing and 'HTTP 404' in p.stderr:return None
            raise RuntimeError(f'{Path(str(args[0])).name} exited {p.returncode}: {stderr[-3000:]}')
        return p.stdout.strip()

    def gh(self,args,missing=False):
        read_only=(len(args)==2 and args[0]=='api') or args[:2]==['release','list']
        for attempt in range(3):
            try:
                out=self.cmd(['gh',*args],allow_missing=missing)
                return json.loads(out) if out is not None else None
            except RuntimeError as error:
                transient=re.search(r'\b(EOF|connection reset by peer|TLS handshake timeout|i/o timeout)\b',str(error))
                # Retry only read queries. Publishing actions retain their
                # existing effect reconciliation and are never replayed here.
                if not read_only or not transient or attempt==2:raise
                time.sleep(attempt+1)

    def api(self,path,missing=False):return self.gh(['api',path],missing)

    def fetch(self,url):
        with urllib.request.urlopen(url,context=self.tls,timeout=60) as response:return response.read()

    def current(self):return json.loads(self.fetch(self.config['baseUrl']+'/current/latest-ios.json'))

    def frozen(self):return self.data['frozen']
    def tag(self):return 'v'+self.frozen()['version']

    def release_notes(self):
        manifest=json.loads((self.root/'.release-batch.json').read_text())
        record=load_notes(self.root/'.release-notes.json',manifest)
        expected=self.frozen()
        if record["batchId"]!=self.data["id"] or record["version"]!=expected["version"] or record["buildNumber"]!=expected["buildNumber"]:
            raise ValueError("冻结中文更新日志不属于当前发布批次")
        if record["tasks"]!=task_notes(self.data["tasks"]):
            raise ValueError("冻结中文更新日志与任务就绪记录不一致")
        return record

    def prepare(self):
        task_notes(self.data.get("tasks"))  # Reject before version reservation, build or publication.
        path=self.artifacts/'prepared.json'
        if path.exists():prepared=json.loads(path.read_text())
        else:
            text=(self.root/'Feather.xcconfig').read_text()
            current=re.search(r'^FEATHER_PROJECT_VERSION=(.+)$',text,re.M).group(1)
            build=max(map(int,re.findall(r'CURRENT_PROJECT_VERSION = (\d+);',(self.root/'Feather.xcodeproj/project.pbxproj').read_text())))
            ota=self.current();floor=[version(current),version(ota['version'])];build=max(build,int(ota['buildNumber']))
            releases=self.gh(['release','list','-R',self.repository,'--limit','100','--json','tagName,isDraft'])
            for release in releases:
                if not release['isDraft'] and re.fullmatch(r'v\d+\.\d+\.\d+',release['tagName']):floor.append(version(release['tagName'][1:]))
            output=Path(self.config['outputRoot'])
            if output.exists():
                for directory in output.iterdir():
                    if directory.is_dir() and re.fullmatch(r'\d+\.\d+\.\d+',directory.name):
                        floor.append(version(directory.name))
                        for metadata in [directory/'ota/latest-ios.json',directory/'signed.ipa.signing.json']:
                            if metadata.exists():build=max(build,int(json.loads(metadata.read_text()).get('buildNumber',0)))
            major,minor,patch=max(floor)
            prepared={'version':f'{major}.{minor}.{patch+1}','buildNumber':str(build+1),'bundleIdentifier':'com.signos.app'}
            atomic(path,prepared)  # Reserve before edits so interruption cannot allocate a second version.
        p=self.root/'Feather.xcconfig';text=p.read_text()
        p.write_text(re.sub(r'^FEATHER_PROJECT_VERSION=.+$', 'FEATHER_PROJECT_VERSION='+prepared['version'],text,flags=re.M))
        p=self.root/'Feather.xcodeproj/project.pbxproj'
        p.write_text(re.sub(r'CURRENT_PROJECT_VERSION = \d+;', 'CURRENT_PROJECT_VERSION = '+prepared['buildNumber']+';',p.read_text()))
        notes=make_notes(self.data["tasks"],self.data["id"],prepared["version"],prepared["buildNumber"])
        atomic(self.root/".release-notes.json",notes)
        before=fingerprint(self.root)
        marker=self.artifacts/'local-validation.json'
        if not marker.exists() or json.loads(marker.read_text())['fingerprint']!=before:
            self.progress('prepare',status='local-validation',version=prepared['version'],buildNumber=prepared['buildNumber'])
            self.cmd(['python3','-B','-m','unittest','discover','-s','Tests','-p','test_release_artifact.py'])
            self.cmd(['python3','-B','-m','unittest','discover','-s','Tests','-p','test_signos_release_adapter.py'])
            self.cmd(['python3','-B','Tests/GitHubReleaseRegression.py'])
            self.cmd(['python3','-B','-m','unittest','discover','-s','Tests','-p','test_release_notes.py'])
            self.cmd(['make','iphoneos'])
            with zipfile.ZipFile(self.root/'packages/SignOs.ipa') as archive:
                info=plistlib.loads(archive.read('Payload/SignOs.app/Info.plist'))
            if info['CFBundleShortVersionString']!=prepared['version'] or info['CFBundleVersion']!=prepared['buildNumber'] or info['CFBundleIdentifier']!='com.signos.app':
                raise ValueError('Local Release package identity or version differs from allocated batch')
            if fingerprint(self.root)!=before:raise ValueError('Build modified tracked source/dependency inputs; inspect retained worktree before resume')
            atomic(marker,{'fingerprint':before,'passed':True})
        return {'done':True,'result':{**prepared,'localValidation':'passed','inputFingerprint':before}}

    def local_package(self):
        target = self.artifacts / 'local-release'
        frozen = self.frozen()
        self.release_notes()
        prepare_release(target, self.tag(), frozen['sha'])
        meta = json.loads((target / 'build-metadata.json').read_text())
        if (meta['batchId'] != self.data['id'] or meta['batchManifestSha256'] != frozen['manifestSha256']
                or meta['buildNumber'] != frozen['buildNumber']
                or (target / 'release-notes.json').read_bytes() != (self.root / '.release-notes.json').read_bytes()):
            raise ValueError('Local release package differs from frozen batch')
        prior = self.data.get('results', {}).get('build')
        if prior and prior['sha256'] != meta['sha256']:
            raise ValueError('IPA changed after local verification')
        return target, meta

    def check_build(self):
        if not (self.artifacts / 'local-release').exists():
            return {'done': False}
        _, meta = self.local_package()
        self.cmd(['git', 'fetch', 'origin', 'main'])
        if self.cmd(['git', 'merge-base', 'origin/main', self.frozen()['sha']]) != self.frozen()['sha']:
            return {'done': False}
        return {'done': True, 'result': {'source': 'local', **meta}}

    def run_build(self):
        sha = self.frozen()['sha']
        if self.cmd(['git', 'rev-parse', 'HEAD']) != sha or self.cmd(['git', 'status', '--porcelain']):
            raise ValueError('Expected clean frozen checkout')
        if validate_batch(self.root, sha)['batchManifestSha256'] != self.frozen()['manifestSha256']:
            raise ValueError('Unexpected frozen manifest')
        self.release_notes()
        target = self.artifacts / 'local-release'
        if not target.exists():
            self.progress('build', status='local-release', commit=sha)
            temp = self.artifacts / ('build-' + uuid.uuid4().hex)
            cache = Path(os.environ.get('SIGNOS_PACKAGE_CACHE') or (Path.home() / 'Library/Caches/SignOs/iphoneos/SourcePackages'))
            self.cmd(['env', 'RELEASE_TAG=' + self.tag(), 'SIGNOS_PACKAGE_CACHE=' + str(cache),
                      'bash', 'scripts/check_ios_build.sh', str(temp), '--package-ipa'])
            if self.cmd(['git', 'status', '--porcelain']) or self.cmd(['git', 'rev-parse', 'HEAD']) != sha:
                raise ValueError('Frozen checkout changed during build')
            prepare_release(temp, self.tag(), sha)
            temp.rename(target)
        self.plan_ota('ota-preflight.json')
        self.cmd(['git', 'push', 'origin', sha + ':refs/heads/main'])
        return {'done': True}

    def verify_remote_tag(self):
        ref = 'refs/tags/' + self.tag()
        lines = self.cmd(['git', 'ls-remote', 'origin', ref, ref + '^{}']).splitlines()
        refs = {name: sha for sha, name in (line.split() for line in lines)}
        if refs.get(ref + '^{}', refs.get(ref)) != self.frozen()['sha']:
            raise ValueError('Remote release tag does not match frozen commit')

    def check_github(self):
        release=self.api(f'repos/{self.repository}/releases/tags/{self.tag()}',missing=True)
        if not release or release['draft']:return {'done':False}
        if not {'SignOs.ipa','build-metadata.json','SHA256SUMS'}<={a['name'] for a in release['assets']}:return {'done':False}
        verify_log(release.get('body'),self.release_notes())
        self.verify_remote_tag()
        asset_state=[{k:a.get(k) for k in ('id','name','size','updated_at','digest')} for a in release['assets']]
        cache=self.artifacts/'github-verified.json'
        if cache.exists():
            previous=json.loads(cache.read_text())
            if previous['assets']==asset_state and previous['commit']==self.frozen()['sha']:
                return {'done':True,'result':previous['result']}
        target=self.artifacts/'github';target.mkdir(exist_ok=True)
        self.download_verified_release(target)
        downloaded_sums=(target/'SHA256SUMS').read_text()
        ci,meta=self.local_package()
        (target/'release-batch.json').write_bytes((ci/'release-batch.json').read_bytes())
        (target/'release-notes.json').write_bytes((ci/'release-notes.json').read_bytes())
        prepare_release(target,self.tag(),self.frozen()['sha'])
        if (target/'SignOs.ipa').read_bytes()!=(ci/'SignOs.ipa').read_bytes() or (target/'build-metadata.json').read_bytes()!=(ci/'build-metadata.json').read_bytes():
            raise ValueError('Release assets differ from the exact frozen local artifact')
        # prepare_release verifies both checksums directly; compare the originally downloaded sums too.
        expected=hashlib.sha256((target/'SignOs.ipa').read_bytes()).hexdigest()+'  SignOs.ipa\n'+hashlib.sha256((target/'build-metadata.json').read_bytes()).hexdigest()+'  build-metadata.json\n'
        if downloaded_sums!=expected:raise ValueError('Release checksums mismatch')
        result={'url':release['html_url'],'tag':self.tag(),'commit':self.frozen()['sha'],'sha256':meta['sha256']}
        atomic(cache,{'assets':asset_state,'commit':self.frozen()['sha'],'result':result})
        return {'done':True,'result':result}

    def download_verified_release(self,target):
        # Retry individual reads only. Never replay a release creation or asset upload.
        for name in ('build-metadata.json', 'SHA256SUMS', 'SignOs.ipa'):
            for attempt in range(5):
                try:
                    self.cmd(['gh', 'release', 'download', self.tag(), '-R', self.repository,
                              '-D', str(target), '--pattern', name, '--clobber'])
                    break
                except RuntimeError as error:
                    transient = re.search(
                        r'EOF|connection reset by peer|TLS handshake timeout|i/o timeout|HTTP 50[234]',
                        str(error), re.IGNORECASE)
                    if not transient and not ('release not found' in str(error) and attempt < 2):
                        raise
                    if attempt == 4:
                        raise
                    time.sleep(2 ** attempt)

    def run_github(self):
        tag=self.tag();sha=self.frozen()['sha']
        self.cmd(['git','fetch','origin','--tags'])
        tags=self.cmd(['git','tag','--list',tag])
        if tags:
            if self.cmd(['git','rev-list','-n','1',tag])!=sha:raise ValueError('Existing tag points to another commit; published tags cannot move')
        target, _ = self.local_package()
        if not tags:
            self.cmd(['git','tag','-a',tag,sha,'-m','SignOs '+self.frozen()['version']])
        if not self.cmd(['git','ls-remote','origin','refs/tags/'+tag]):
            self.cmd(['git','push','origin','refs/tags/'+tag])
        self.verify_remote_tag()
        if self.api(f'repos/{self.repository}/releases/tags/{tag}', missing=True):
            raise ValueError('Existing release is incomplete; refusing to overwrite assets')
        self.progress('github', status='uploading', tag=tag)
        self.cmd(['gh', 'release', 'create', tag, '-R', self.repository, '--verify-tag',
                  '--title', 'SignOs ' + tag, '--notes-file', str(target / 'release-notes.md'),
                  *[str(target / name) for name in ('SignOs.ipa', 'build-metadata.json', 'SHA256SUMS')]])
        return {'done':True}

    def ota_receipt(self,check_fixed=True):
        current=self.current()
        expected=self.frozen()
        if current['version']!=expected['version'] or current['buildNumber']!=expected['buildNumber']:return None
        if current.get('signed') is not True or current['bundleId']!='com.signos.app':raise ValueError('Unexpected OTA identity')
        verify_log(current.get('notes'),self.release_notes(),exact=True)
        cached=self.artifacts/'ota-receipt.json'
        public_keys=['version','buildNumber','bundleId','signed','size','sha256','installUrl','downloadUrl','manifestUrl']
        if cached.exists():
            previous=json.loads(cached.read_text())
            if previous.get('sourceCommit')==expected['sha'] and all(previous.get(k)==current.get(k) for k in public_keys):
                manifest=plistlib.loads(self.fetch(self.config['baseUrl']+'/current/manifest.plist'))['items'][0]
                if manifest['metadata']['bundle-version']!=expected['buildNumber'] or manifest['assets'][0]['url']!=current['downloadUrl']:
                    raise ValueError('Fixed manifest changed after full package verification')
                return previous
        sys.path.insert(0,str(Path(self.options['ota_publisher']).parent))
        from ios_ota import verify_published
        os.environ['IOS_ADHOC_OTA_CA_FILE']=self.config.get('caFile','')
        verify_published(current,fixed=check_fixed)
        blob=self.fetch(self.config['baseUrl']+'/current/latest.ipa')
        if len(blob)!=current['size'] or hashlib.sha256(blob).hexdigest()!=current['sha256']:raise ValueError('Fixed OTA package checksum mismatch')
        local=Path(self.config['outputRoot'])/expected['version']/'signed.ipa'
        if not local.exists() or local.read_bytes()!=blob:raise ValueError('Fixed IPA does not match retained signed original')
        provenance=json.loads((self.artifacts/'ota-input.json').read_text())
        _,ci=self.local_package()
        if provenance['sourceCommit']!=expected['sha'] or provenance['unsignedIpaSha256']!=ci['sha256']:
            raise ValueError('OTA signing intent belongs to another commit or artifact')
        with zipfile.ZipFile(local) as archive:
            info=plistlib.loads(archive.read('Payload/SignOs.app/Info.plist'))
        if info['CFBundleShortVersionString']!=expected['version'] or info['CFBundleVersion']!=expected['buildNumber'] or info['CFBundleIdentifier']!='com.signos.app':raise ValueError('Signed OTA Info.plist mismatch')
        self.cmd(['python3',str(Path(self.options['ota_publisher']).with_name('ios_sign.py')),'--verify-ipa',str(local)])
        result={k:current[k] for k in ['version','buildNumber','bundleId','signed','size','sha256','installUrl','downloadUrl','manifestUrl']}
        result['sourceCommit']=expected['sha']
        atomic(self.artifacts/'ota-receipt.json',result)
        return result

    def check_ota(self):
        receipt=self.ota_receipt()
        return {'done':receipt is not None,'result':receipt or {}}

    def plan_ota(self, filename):
        notes=changelog(self.release_notes())
        target,meta=self.local_package()
        args=['python3',self.options['ota_publisher'],'--config',str(self.private),'--ipa',str(target/'SignOs.ipa'),
              '--version',self.frozen()['version'],'--build-number',self.frozen()['buildNumber'],'--notes',notes]
        plan=self.cmd([*args,'--plan'])
        atomic(self.artifacts / filename, json.loads(plan))
        return args, meta

    def run_ota(self):
        args, meta = self.plan_ota('ota-plan.json')
        output=Path(self.config['outputRoot'])/self.frozen()['version']
        intent=self.artifacts/'ota-input.json'
        expected={'sourceCommit':self.frozen()['sha'],'unsignedIpaSha256':meta['sha256'],'version':self.frozen()['version'],'buildNumber':self.frozen()['buildNumber']}
        if intent.exists() and json.loads(intent.read_text())!=expected:
            raise ValueError('Signing intent does not match this batch')
        if output.exists():
            if not intent.exists():raise ValueError('Existing staged version has no matching signing intent; do not overwrite it')
            # Resume a completely signed immutable stage; incomplete stages are retained for a linked higher-version repair.
            sys.path.insert(0,str(Path(self.options['ota_publisher']).parent))
            from ios_ota import check_package, stage_local, activate_staged, verify_published
            stage=output/'ota';receipt=check_package(stage)
            verify_log(receipt.get('notes'),self.release_notes(),exact=True)
            signed=output/'signed.ipa'
            if hashlib.sha256(signed.read_bytes()).hexdigest()!=receipt['sha256']:raise ValueError('Staged signature package mismatch')
            self.cmd(['python3',str(Path(self.options['ota_publisher']).with_name('ios_sign.py')),'--verify-ipa',str(signed)])
            os.environ['IOS_ADHOC_OTA_CA_FILE']=self.config.get('caFile','')
            channel=Path(self.config['localRoot']);remote=channel/'releases'/receipt['version']
            if remote.exists():
                if check_package(remote)!=receipt:raise ValueError('Immutable channel stage differs from retained publisher output')
            else:stage_local(stage,channel)
            verify_published(receipt,fixed=False)
            activate_staged(stage,channel);verify_published(receipt)
            atomic(self.artifacts/'ota-publication.json',receipt)
        else:
            atomic(intent,expected)
            result=json.loads(self.cmd(args));atomic(self.artifacts/'ota-publication.json',result)
        return {'done':True}

    def source_subscription(self):
        client = SourceClient(source_credentials())
        catalog = client.state()
        matches = [
            entry for entry in catalog['entries']
            if entry.get('published') and (entry.get('presentation') or {}).get('legacyDefault')
            and entry['config'].get('kind') == 'github'
            and entry['config'].get('repository', '').lower() == self.repository.lower()
            and entry['config'].get('assetPattern') == 'SignOs.ipa'
        ]
        if catalog['settings']['id'] != 'yao' or len(matches) != 1:
            raise ValueError('无法唯一确认 Yao App Source 中已发布的 SignOs 订阅')
        return client, matches[0]

    def source_download(self):
        return f'https://github.com/{self.repository}/releases/download/{self.tag()}/SignOs.ipa'

    def source_receipt(self, client, entry_id, github):
        frozen = self.frozen()
        build = self.data['results']['build']
        if build['sha256'] != github['sha256'] or build['commit'] != frozen['sha']:
            raise ValueError('软件源待校验附件与本机发布记录不一致')
        source_url = client.url + '/sources/yao.json'
        download = self.source_download()
        notes = self.release_notes()
        expected = (frozen['version'], frozen['buildNumber'], download, build['size'])
        for url in (source_url, source_url + '?legacy=1'):
            request = urllib.request.Request(
                url, headers={'User-Agent': 'SignOs-App/1', 'Cache-Control': 'no-cache'})
            with urllib.request.urlopen(request, timeout=20) as response:
                document = json.load(response)
            app = next((item for item in document['apps'] if item.get('appID') == entry_id), None)
            if not app or app.get('bundleIdentifier') != 'com.signos.app':
                return None
            head = next(iter(app.get('versions') or []), {})
            for item in (app, head):
                if tuple(item.get(k) for k in ('version','buildVersion','downloadURL','size')) != expected:
                    return None
                if item.get('sha256', github['sha256']) != github['sha256']:
                    raise ValueError('软件源记录的 IPA SHA-256 与 GitHub 附件不一致')
            verify_log(app.get('versionDescription'), notes)
            verify_log(head.get('localizedDescription'), notes)
        return {'sourceURL': source_url, 'legacyURL': source_url + '?legacy=1',
                'subscriptionId': entry_id, 'version': frozen['version'], 'buildNumber': frozen['buildNumber'],
                'downloadURL': download, 'sha256': github['sha256'], 'size': build['size']}

    def check_verify(self):
        github = self.check_github()
        ota = self.check_ota()
        if not github['done'] or not ota['done']:
            return {'done': False}
        client, entry = self.source_subscription()
        source = self.source_receipt(client, entry['id'], github['result'])
        if source is None:
            return {'done': False}
        return {'done': True, 'result': {'github': github['result'], 'ota': ota['result'],
                                        'source': source, 'httpsFullDownloadVerified': True}}

    def run_verify(self):
        github = self.check_github()
        if not github['done'] or not self.check_ota()['done']:
            raise ValueError('同步软件源前须完成 GitHub Release 和固定 OTA 回验')
        client, entry = self.source_subscription()
        download = self.source_download()
        if (entry.get('current') or {}).get('downloadURL') != download:
            if entry['config'].get('paused'):
                raise ValueError('SignOs 软件源订阅已暂停，请确认订阅状态')
            self.progress('verify', status='syncing-source', tag=self.tag())
            client.sync_to(entry['id'], download)
        # A source response can lag the management API after synchronization.
        self.progress('verify', status='checking-source', tag=self.tag())
        for attempt in range(5):
            if self.source_receipt(client, entry['id'], github['result']) is not None:
                return {'done': True}
            if attempt < 4:
                time.sleep(2 ** attempt)
        raise ValueError('Yao App Source 的公开清单尚未显示本批发布版本')

    def call(self,action,phase):
        if phase=='prepare':return self.prepare()
        fn=getattr(self,('check_' if action=='check' else 'run_')+phase,None)
        if not fn:raise ValueError('Unsupported adapter phase')
        return fn()


def main():
    p=argparse.ArgumentParser();p.add_argument('action',choices=['check','run']);p.add_argument('phase');p.add_argument('--context',required=True)
    a=p.parse_args()
    try:result=Adapter(a.context).call(a.action,a.phase)
    except Exception as e:print(str(e),file=sys.stderr);return 1
    print(json.dumps(result,ensure_ascii=False));return 0

if __name__=='__main__':raise SystemExit(main())
