#!/usr/bin/env python3
"""Remove broken SwiftPM .artifactbundle caches (missing info.json) and reset workspace-state.json so xcodebuild restores them."""
import json
from pathlib import Path
import shutil
import sys


def prune(source_packages: Path) -> bool:
    repaired = False
    artifacts = source_packages / 'artifacts'
    if artifacts.is_dir():
        for bundle in sorted(artifacts.rglob('*.artifactbundle')):
            if bundle.is_dir() and not (bundle / 'info.json').is_file():
                print(f'Removing incomplete artifactbundle cache: {bundle}', file=sys.stderr)
                shutil.rmtree(bundle, ignore_errors=True)
                repaired = True

    state_file = source_packages / 'workspace-state.json'
    if state_file.is_file():
        try:
            state = json.loads(state_file.read_text())
            entries = state.get('object', {}).get('artifacts', [])
        except (OSError, ValueError, AttributeError):
            entries = []
        for entry in entries:
            raw_path = entry.get('path') if isinstance(entry, dict) else None
            if not isinstance(raw_path, str) or not raw_path.endswith('.artifactbundle'):
                continue
            bundle = Path(raw_path)
            if not (bundle / 'info.json').is_file():
                if bundle.exists():
                    print(f'Removing incomplete artifactbundle cache: {bundle}', file=sys.stderr)
                    shutil.rmtree(bundle, ignore_errors=True)
                else:
                    print(f'Resetting SwiftPM workspace state for missing artifactbundle: {bundle}', file=sys.stderr)
                repaired = True

    if repaired and state_file.exists():
        state_file.unlink()
    return repaired


def main() -> int:
    if len(sys.argv) != 2:
        print('Usage: python3 scripts/prune_broken_spm_artifacts.py /path/to/SourcePackages', file=sys.stderr)
        return 1
    prune(Path(sys.argv[1]))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
