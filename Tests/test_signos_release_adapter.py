import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import check_release_batch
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

if __name__=='__main__':unittest.main()
