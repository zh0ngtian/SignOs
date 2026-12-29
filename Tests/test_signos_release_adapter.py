import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import check_release_batch
import signos_release_adapter
from signos_release_adapter import Adapter, version
from release_notes import changelog


def git(root,*args):return subprocess.check_output(['git','-C',str(root),*args],text=True,stderr=subprocess.DEVNULL).strip()


class FrozenManifestTests(unittest.TestCase):
    def test_tasks_ancestry_version_and_exact_introducing_commit(self):
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary);git(root,'init','-b','main');git(root,'config','user.name','Test');git(root,'config','user.email','test@example.invalid')
            (root/'Feather.xcodeproj').mkdir();(root/'Feather.xcodeproj/project.pbxproj').write_text('CURRENT_PROJECT_VERSION = 23;')
            (root/'Feather.xcconfig').write_text('FEATHER_PROJECT_VERSION=1.1.1\n');git(root,'add','.');git(root,'commit','-m','task');task=git(root,'rev-parse','HEAD')
            self.assertEqual(check_release_batch.validate(root, task, main_build=True), {})
            data={'schemaVersion':1,'batchId':'11111111-1111-1111-1111-111111111111','project':'signos-production','scope':'test','target':'com.signos.app','environment':'production',
                  'tasks':[{'id':'task','sha':task,'validation':{'checks':[{'name':'unit','status':'passed'}]}}],
                  'prepared':{'version':'1.1.1','buildNumber':'23'}}
            notes={'schemaVersion':1,'batchId':data['batchId'],'language':'zh-Hans','version':'1.1.1','buildNumber':'23',
                   'tasks':[{'id':'task','sha':task,'changes':['修复更新日志缺失时仍允许发布的问题']}]}
            (root/'.release-notes.json').write_text(json.dumps(notes))
            manifest=root/'.release-batch.json';manifest.write_text(json.dumps(data));git(root,'add','.');git(root,'commit','-m','freeze');frozen=git(root,'rev-parse','HEAD')
            result=check_release_batch.validate(root,frozen);self.assertEqual(result['batchId'],data['batchId'])
            self.assertEqual(check_release_batch.validate(root, frozen, main_build=True), result)
            (root/'README.md').write_text('later docs');git(root,'add','.');git(root,'commit','-m','later')
            self.assertEqual(check_release_batch.validate(root, git(root,'rev-parse','HEAD'), main_build=True), {})
            with self.assertRaisesRegex(ValueError,'exact commit'):check_release_batch.validate(root,git(root,'rev-parse','HEAD'))
            git(root,'checkout',frozen);data['tasks'][0]['sha']='f'*40;manifest.write_text(json.dumps(data));git(root,'add','.');git(root,'commit','-m','invalid participant')
            with self.assertRaisesRegex(ValueError, 'not included'):
                check_release_batch.validate(root, git(root,'rev-parse','HEAD'), main_build=True)
            with self.assertRaisesRegex(ValueError,'not included'):check_release_batch.validate(root,git(root,'rev-parse','HEAD'))


class AdapterRecoveryTests(unittest.TestCase):
    def adapter(self,root):
        a=Adapter.__new__(Adapter);a.root=root;a.artifacts=root;a.repository='owner/repo'
        batch='11111111-1111-1111-1111-111111111111';change='修复更新日志缺失时仍允许发布的问题'
        task={'id':'task','sha':'b'*40,'validation':{'checks':[{'name':'unit','status':'passed'}],
              'releaseNotes':{'language':'zh-Hans','changes':[change]}}}
        a.data={'id':batch,'tasks':[task],'frozen':{'sha':'a'*40,'version':'1.1.1','buildNumber':'23'}}
        manifest={'batchId':batch,'tasks':[task],'prepared':{'version':'1.1.1','buildNumber':'23'}}
        notes={'schemaVersion':1,'batchId':batch,'language':'zh-Hans','version':'1.1.1','buildNumber':'23',
               'tasks':[{'id':'task','sha':'b'*40,'changes':[change]}]}
        (root/'.release-batch.json').write_text(json.dumps(manifest))
        (root/'.release-notes.json').write_text(json.dumps(notes))
        return a
    def test_local_build_requires_frozen_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            a = self.adapter(Path(directory))
            a.cmd = lambda args: 'b' * 40
            with self.assertRaisesRegex(ValueError, 'clean frozen'):
                a.run_build()

    def test_local_build_reuses_verified_package_and_checks_main(self):
        with tempfile.TemporaryDirectory() as directory:
            a = self.adapter(Path(directory))
            self.assertFalse(a.check_build()['done'])
            (a.artifacts / 'local-release').mkdir()
            a.local_package = lambda: (a.root, {'sha256': 'digest'})
            a.cmd = lambda args: 'b' * 40
            self.assertFalse(a.check_build()['done'])
            a.cmd = lambda args: 'a' * 40
            self.assertEqual(a.check_build()['result'], {'source': 'local', 'sha256': 'digest'})

    def test_remote_annotated_tag_requires_expected_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            a = self.adapter(Path(directory))
            a.cmd = lambda args: 'bad refs/tags/v1.1.1'
            with self.assertRaisesRegex(ValueError, 'Remote release tag'):
                a.verify_remote_tag()
            a.cmd = lambda args: 'bad refs/tags/v1.1.1\n' + 'a'*40 + ' refs/tags/v1.1.1^{}'
            a.verify_remote_tag()

    def test_publish_verified_files_without_actions(self):
        with tempfile.TemporaryDirectory() as directory:
            a = self.adapter(Path(directory))
            commands = []
            a.cmd = lambda args: commands.append(args) or ''
            a.verify_remote_tag = lambda: None
            a.api = lambda *args, **kw: None
            a.local_package = lambda: (a.root, {})
            a.run_github()
            self.assertEqual(commands[-1][:4], ['gh', 'release', 'create', 'v1.1.1'])
            self.assertIn('--verify-tag', commands[-1])
            self.assertEqual([Path(f).name for f in commands[-1][-3:]], ['SignOs.ipa','build-metadata.json','SHA256SUMS'])
            self.assertFalse(any(c[:2] == ['gh', 'run'] for c in commands))

    def test_published_tag_is_never_moved(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));commands=[]
            def cmd(args):
                commands.append(args)
                if args[:2]==['git','tag']:return 'v1.1.1'
                if args[:2]==['git','rev-list']:return 'b'*40
                return ''
            a.cmd=cmd
            with self.assertRaisesRegex(ValueError,'cannot move'):a.run_github()
            self.assertFalse(any('push' in c for c in commands))
    def test_bad_downloaded_checksums_are_not_overwritten_into_success(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);a=self.adapter(root);target=root/'github';target.mkdir()
            (target/'SHA256SUMS').write_text('tampered');(target/'SignOs.ipa').write_bytes(b'ipa');(target/'build-metadata.json').write_bytes(b'{}')
            ci=root/'ci';ci.mkdir();(ci/'SignOs.ipa').write_bytes(b'ipa');(ci/'build-metadata.json').write_bytes(b'{}');(ci/'release-batch.json').write_bytes((a.root/'.release-batch.json').read_bytes());(ci/'release-notes.json').write_bytes((a.root/'.release-notes.json').read_bytes())
            a.api=lambda *args,**kw:{'draft':False,'body':changelog(a.release_notes()),'html_url':'https://example.invalid/release','assets':[{'name':n} for n in ['SignOs.ipa','build-metadata.json','SHA256SUMS']]}
            a.verify_remote_tag = lambda: None;a.cmd=lambda args:'';a.local_package=lambda:(ci,{'sha256':'test'})
            with patch('signos_release_adapter.prepare_release'):
                with self.assertRaisesRegex(ValueError,'checksums mismatch'):a.check_github()
    def test_version_format(self):
        self.assertEqual(version('1.1.0'),(1,1,0))
        with self.assertRaises(ValueError):version('v1.1.0')

    def test_read_only_status_query_recovers_from_transient_eof(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));a.log=Path(directory)/'adapter.log'
            replies=[subprocess.CompletedProcess([],1,'','Get "https://api.github.com/test": EOF\n'),
                     subprocess.CompletedProcess([],0,'{"workflow_runs":[]}','')]
            with patch('signos_release_adapter.subprocess.run',side_effect=replies) as run,patch('signos_release_adapter.time.sleep'):
                self.assertEqual(a.api('repos/owner/repo/actions/runs'),{'workflow_runs':[]})
            self.assertEqual(run.call_count,2)

    def test_persistent_query_error_has_bounded_retries(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));a.log=Path(directory)/'adapter.log'
            reply=subprocess.CompletedProcess([],1,'','Get "https://api.github.com/test": EOF\n')
            with patch('signos_release_adapter.subprocess.run',return_value=reply) as run,patch('signos_release_adapter.time.sleep'):
                with self.assertRaisesRegex(RuntimeError,'EOF'):a.api('repos/owner/repo/actions/runs')
            self.assertEqual(run.call_count,3)

    def test_mutating_request_is_not_retried_after_lost_response(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));a.log=Path(directory)/'adapter.log'
            reply=subprocess.CompletedProcess([],1,'','Post "https://api.github.com/test": EOF\n')
            with patch('signos_release_adapter.subprocess.run',return_value=reply) as run,patch('signos_release_adapter.time.sleep'):
                with self.assertRaisesRegex(RuntimeError,'EOF'):a.gh(['api','repos/owner/repo/releases','--method','POST'])
            self.assertEqual(run.call_count,1)

    def test_authentication_failure_is_not_retried(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));a.log=Path(directory)/'adapter.log'
            reply=subprocess.CompletedProcess([],1,'','HTTP 401: Bad credentials')
            with patch('signos_release_adapter.subprocess.run',return_value=reply) as run,patch('signos_release_adapter.time.sleep'):
                with self.assertRaisesRegex(RuntimeError,'401'):a.api('repos/owner/repo/actions/runs')
            self.assertEqual(run.call_count,1)

    def test_verified_new_release_download_recovers_from_visibility_delay(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);a=self.adapter(root);ci=root/'ci';ci.mkdir();commands=[]
            ipa=b'ipa';metadata=b'{}';digest=hashlib.sha256(ipa).hexdigest()
            (ci/'SignOs.ipa').write_bytes(ipa);(ci/'build-metadata.json').write_bytes(metadata);(ci/'release-batch.json').write_bytes((a.root/'.release-batch.json').read_bytes());(ci/'release-notes.json').write_bytes((a.root/'.release-notes.json').read_bytes())
            a.api=lambda *args,**kw:{'draft':False,'body':changelog(a.release_notes()),'html_url':'https://example.invalid/release','assets':[{'name':n} for n in ['SignOs.ipa','build-metadata.json','SHA256SUMS']]}
            a.verify_remote_tag = lambda: None;a.local_package=lambda:(ci,{'sha256':digest})
            def cmd(args):
                commands.append(args)
                if len(commands)==1:raise RuntimeError('gh exited 1: release not found')
                target=Path(args[args.index('-D')+1]);(target/'SignOs.ipa').write_bytes(ipa);(target/'build-metadata.json').write_bytes(metadata)
                (target/'SHA256SUMS').write_text(digest+'  SignOs.ipa\n'+hashlib.sha256(metadata).hexdigest()+'  build-metadata.json\n')
                return ''
            a.cmd=cmd
            with patch('signos_release_adapter.prepare_release'),patch('signos_release_adapter.time.sleep'):
                try:result=a.check_github()
                except RuntimeError:result=None
            self.assertIsNotNone(result,'a verified published release must tolerate one CLI visibility miss')
            self.assertTrue(result['done']);self.assertEqual(len(commands),4)

    def test_incomplete_release_download_only_retries_interrupted_asset(self):
        with tempfile.TemporaryDirectory() as directory:
            a = self.adapter(Path(directory))
            names = []
            def cmd(args):
                names.append(args[args.index('--pattern') + 1])
                if len(names) == 2:
                    raise RuntimeError('unexpected EOF')
            a.cmd = cmd
            with patch('signos_release_adapter.time.sleep'):
                a.download_verified_release(a.root)
            self.assertEqual(names, ['build-metadata.json', 'SHA256SUMS', 'SHA256SUMS', 'SignOs.ipa'])


    def test_release_download_visibility_retries_are_bounded(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));commands=[]
            a.api=lambda *args,**kw:{'draft':False,'body':changelog(a.release_notes()),'assets':[{'name':n} for n in ['SignOs.ipa','build-metadata.json','SHA256SUMS']]}
            a.verify_remote_tag = lambda: None
            def cmd(args):
                commands.append(args);raise RuntimeError('gh exited 1: release not found')
            a.cmd=cmd
            with patch('signos_release_adapter.time.sleep'):
                with self.assertRaisesRegex(RuntimeError,'release not found'):a.check_github()
            self.assertEqual(len(commands),3)

    def test_release_download_authentication_error_is_not_retried(self):
        with tempfile.TemporaryDirectory() as directory:
            a=self.adapter(Path(directory));commands=[]
            a.api=lambda *args,**kw:{'draft':False,'body':changelog(a.release_notes()),'assets':[{'name':n} for n in ['SignOs.ipa','build-metadata.json','SHA256SUMS']]}
            a.verify_remote_tag = lambda: None
            def cmd(args):
                commands.append(args);raise RuntimeError('gh exited 1: HTTP 401 Bad credentials')
            a.cmd=cmd
            with patch('signos_release_adapter.time.sleep'):
                with self.assertRaisesRegex(RuntimeError,'401'):a.check_github()
            self.assertEqual(len(commands),1)

class SourcePublicationTests(unittest.TestCase):
    def setUp(self):
        self.adapter = Adapter.__new__(Adapter)
        self.adapter.repository = 'owner/SignOs'
        self.adapter.data = {
            'frozen': {'sha': 'a' * 40, 'version': '1.1.1', 'buildNumber': '23'},
            'results': {'build': {'commit': 'a' * 40, 'sha256': 'b' * 64, 'size': 100}},
        }
        record = {
            'schemaVersion': 1, 'batchId': '11111111-1111-1111-1111-111111111111',
            'language': 'zh-Hans', 'version': '1.1.1', 'buildNumber': '23',
            'tasks': [{'id': 'task', 'sha': 'c' * 40, 'changes': ['改进发布后的软件源同步']}],
        }
        notes = changelog(record)
        self.adapter.release_notes = Mock(return_value=record)
        self.adapter.check_github = Mock(return_value={'done': True, 'result': {'sha256': 'b' * 64}})
        self.adapter.check_ota = Mock(return_value={'done': True, 'result': {'version': '1.1.1'}})
        self.download = 'https://github.com/owner/SignOs/releases/download/v1.1.1/SignOs.ipa'
        self.source = 'https://source.example/sources/yao.json'
        self.entry = {
            'id': 'signos', 'published': True, 'presentation': {'legacyDefault': True},
            'config': {'kind': 'github', 'repository': 'owner/SignOs', 'assetPattern': 'SignOs.ipa'},
            'current': {'downloadURL': 'previous'},
        }
        self.client = Mock(url='https://source.example')
        self.client.state.return_value = {
            'settings': {'id': 'yao'},
            'entries': [self.entry, {**self.entry, 'id': 'archive', 'config': {'kind': 'url'}}],
        }
        version = {'version': '1.1.1', 'buildVersion': '23', 'downloadURL': self.download,
                   'size': 100, 'localizedDescription': notes}
        self.app = {**version, 'appID': 'signos', 'bundleIdentifier': 'com.signos.app',
                    'versionDescription': notes, 'versions': [dict(version)]}
        self.manifests = {self.source: self.app, self.source + '?legacy=1': self.app}
        self.reads = []
        for target, kwargs in [
            ('source_credentials', {'return_value': {}}),
            ('SourceClient', {'return_value': self.client}),
            ('urllib.request.urlopen', {'side_effect': self.open_source}),
            ('time.sleep', {}),
        ]:
            hook = patch('signos_release_adapter.' + target, **kwargs)
            hook.start()
            self.addCleanup(hook.stop)

    def open_source(self, request, **_):
        self.assertEqual(request.get_header('User-agent'), 'SignOs-App/1')
        self.assertIsNone(request.get_header('Authorization'))
        url = request.full_url
        self.reads.append(url)
        return io.BytesIO(json.dumps({'apps': [self.manifests[url]]}).encode())

    def test_sync_runs_after_both_channels_and_verifies_the_existing_subscription(self):
        for channel in (self.adapter.check_github, self.adapter.check_ota):
            result = channel.return_value
            channel.return_value = {'done': False}
            with self.assertRaisesRegex(ValueError, '须完成'):
                self.adapter.call('run', 'verify')
            channel.return_value = result
        self.client.sync_to.assert_not_called()
        self.assertEqual(self.reads, [])
        self.assertTrue(self.adapter.call('run', 'verify')['done'])
        self.client.sync_to.assert_called_once_with('signos', self.download)
        verified = self.adapter.call('check', 'verify')
        self.assertTrue(verified['done'])
        self.assertEqual(verified['result']['source']['sha256'], 'b' * 64)
        self.assertEqual(self.reads, [self.source, self.source + '?legacy=1'] * 2)

    def test_already_synced_subscription_needs_no_mutation(self):
        self.entry['current']['downloadURL'] = self.download
        self.assertTrue(self.adapter.call('run', 'verify')['done'])
        self.client.sync_to.assert_not_called()

    def test_stale_legacy_manifest_does_not_complete_release(self):
        self.manifests[self.source + '?legacy=1'] = {**self.app, 'version': '1.1.0'}
        self.assertFalse(self.adapter.call('check', 'verify')['done'])
        with self.assertRaisesRegex(ValueError, '清单尚未显示'):
            self.adapter.call('run', 'verify')
        self.client.sync_to.assert_called_once()

    def test_mismatched_manifest_notes_fail_verification(self):
        self.app['versions'][0]['localizedDescription'] = '错误的日志'
        with self.assertRaisesRegex(ValueError, '日志.*不一致'):
            self.adapter.call('check', 'verify')

    def test_failed_sync_is_reported_without_retrying_other_subscriptions(self):
        self.client.sync_to.side_effect = RuntimeError('upstream unavailable')
        with self.assertRaisesRegex(RuntimeError, 'upstream unavailable'):
            self.adapter.call('run', 'verify')
        self.client.sync_to.assert_called_once_with('signos', self.download)
        self.assertEqual(self.reads, [])

    def test_ambiguous_subscription_does_not_sync(self):
        self.client.state.return_value['entries'].append({**self.entry, 'id': 'duplicate'})
        with self.assertRaisesRegex(ValueError, '唯一确认'):
            self.adapter.call('run', 'verify')
        self.client.sync_to.assert_not_called()


class BuildCacheSelfHealingTests(unittest.TestCase):
    def test_local_build_uses_persistent_library_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            a = AdapterRecoveryTests().adapter(Path(directory))
            a.data['frozen']['manifestSha256'] = 'm'
            commands = []
            def cmd(args):
                commands.append(args)
                if args[:3] == ['git', 'rev-parse', 'HEAD']:
                    return 'a' * 40
                if args[:2] == ['git', 'status']:
                    return ''
                if args and args[0] == 'env' and 'scripts/check_ios_build.sh' in args:
                    out = Path(args[args.index('scripts/check_ios_build.sh') + 1])
                    out.mkdir(parents=True, exist_ok=True)
                return ''
            a.cmd = cmd
            a.plan_ota = lambda name: None
            with patch.object(signos_release_adapter, 'validate_batch', return_value={'batchManifestSha256': 'm'}), \
                 patch.object(signos_release_adapter, 'prepare_release', return_value=None), \
                 patch.dict(os.environ, {'TMPDIR': '/tmp/ephemeral-test-dir'}, clear=False):
                os.environ.pop('SIGNOS_PACKAGE_CACHE', None)
                a.run_build()
            build_cmd = next(c for c in commands if c and c[0] == 'env' and 'scripts/check_ios_build.sh' in c)
            expected_cache = str(Path.home() / 'Library/Caches/SignOs/iphoneos/SourcePackages')
            self.assertIn('SIGNOS_PACKAGE_CACHE=' + expected_cache, build_cmd)

    def test_check_ios_build_prunes_incomplete_artifactbundle(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cache = root / 'SourcePackages'
            broken = cache / 'artifacts/licenseplist/LicensePlistBinary/LicensePlistBinary.artifactbundle'
            (broken / 'license-plist-3.27.1-macos/bin').mkdir(parents=True)
            (broken / 'license-plist-3.27.1-macos/bin/license-plist').write_text('bin')
            healthy = cache / 'artifacts/other/ValidTool/ValidTool.artifactbundle'
            healthy.mkdir(parents=True)
            (healthy / 'info.json').write_text('{"schemaVersion":"1.0"}')
            state = cache / 'workspace-state.json'
            state.write_text(json.dumps({
                'object': {'artifacts': [{'path': str(broken)}, {'path': str(healthy)}]}
            }))
            stub_bin = root / 'bin'
            stub_bin.mkdir()
            recorded = root / 'xcodebuild.args'
            stub = stub_bin / 'xcodebuild'
            stub.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > "{recorded}"\nexit 0\n')
            stub.chmod(0o755)
            out = root / 'out'
            env = {**os.environ, 'PATH': f'{stub_bin}:{os.environ["PATH"]}', 'SIGNOS_PACKAGE_CACHE': str(cache)}
            result = subprocess.run(['bash', str(ROOT / 'scripts/check_ios_build.sh'), str(out)],
                                    cwd=ROOT, env=env, capture_output=True, text=True, check=True)
            self.assertFalse(broken.exists(), 'Incomplete artifactbundle without info.json must be removed before xcodebuild')
            self.assertFalse(state.exists(), 'workspace-state.json must be reset when an artifactbundle is broken')
            self.assertTrue((healthy / 'info.json').is_file(), 'Healthy artifactbundle must be preserved')
            self.assertIn('Removing incomplete artifactbundle cache:', result.stderr)
            args = recorded.read_text().splitlines()
            self.assertIn('-clonedSourcePackagesDirPath', args)
            self.assertEqual(args[args.index('-clonedSourcePackagesDirPath') + 1], str(cache))

            # Second case: artifactbundle already deleted on disk while workspace-state.json still references it.
            state.write_text(json.dumps({'object': {'artifacts': [{'path': str(broken)}]}}))
            result2 = subprocess.run(['bash', str(ROOT / 'scripts/check_ios_build.sh'), str(root / 'out2')],
                                     cwd=ROOT, env=env, capture_output=True, text=True, check=True)
            self.assertFalse(state.exists(), 'workspace-state.json must be reset when a referenced artifactbundle is missing')
            self.assertIn('Resetting SwiftPM workspace state', result2.stderr)


if __name__=='__main__':unittest.main()
