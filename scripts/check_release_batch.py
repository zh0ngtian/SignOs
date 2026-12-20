#!/usr/bin/env python3
"""Validate the frozen SignOs batch at the exact commit introducing its manifest."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
from release_notes import load_notes


def validate(root, commit, *, main_build=False):
    root = Path(root)
    path = root / '.release-batch.json'
    introduced = subprocess.check_output(
        ['git', '-C', str(root), 'log', '-1', '--format=%H', '--', path.name], text=True
    ).strip()
    if introduced != commit:
        if main_build:
            return {}
        raise ValueError('Build the exact commit introducing this frozen batch; do not borrow a later main commit')

    data = json.loads(path.read_text())
    if data.get('schemaVersion')!=1 or not re.fullmatch(r'[0-9a-f-]{36}',data.get('batchId','')):raise ValueError('Invalid frozen batch manifest')
    if data.get('project')!='signos-production' or data.get('target')!='com.signos.app' or data.get('environment')!='production':raise ValueError('Unexpected SignOs release scope')
    tasks=data.get('tasks',[])
    if not tasks:raise ValueError('No participating tasks')
    for task in tasks:
        if not re.fullmatch('[0-9a-f]{40}',task.get('sha','')):raise ValueError('Task SHA must be immutable')
        if subprocess.run(['git','-C',str(root),'merge-base','--is-ancestor',task['sha'],commit],capture_output=True).returncode:raise ValueError('Participating task not included in release commit')
        checks=task.get('validation',{}).get('checks',[])
        if not checks or any(c.get('status')!='passed' for c in checks):raise ValueError('Missing passed task validation')
    prepared=data['prepared'];version=re.search(r'^FEATHER_PROJECT_VERSION=(.+)$',(root/'Feather.xcconfig').read_text(),re.M).group(1)
    builds=set(re.findall(r'CURRENT_PROJECT_VERSION = (\d+);',(root/'Feather.xcodeproj/project.pbxproj').read_text()))
    if prepared['version']!=version or builds!={prepared['buildNumber']}:raise ValueError('Frozen version/build differs from project')
    notes_path=root/'.release-notes.json';load_notes(notes_path,data)
    return {'batchId':data['batchId'],'batchManifestSha256':hashlib.sha256(path.read_bytes()).hexdigest(),'releaseScope':data['scope'],
            'releaseNotesSha256':hashlib.sha256(notes_path.read_bytes()).hexdigest()}

if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('commit')
    parser.add_argument('--main-build', action='store_true', help='Allow ordinary builds without release metadata')
    args = parser.parse_args()
    try:
        print(json.dumps(validate(Path.cwd(), args.commit, main_build=args.main_build)))
    except (ValueError, KeyError, OSError, IndexError) as e:
        raise SystemExit(str(e))
