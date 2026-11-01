#!/usr/bin/env python3
"""BW1300 E18-B3: build isolated signed, version-labelled macOS app.

Build ONLY from the committed versioned macOS/main.swift source. Preserve
existing E17F5G app, repository, helpers, Git references, media, and caches.
Never request/connect to a network or read stored Wi-Fi secret during build.
"""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HOME = Path.home()
REPO = HOME / 'Projects/BW1300-AI-Glass-Bridge'
OLD_ROOT = HOME / 'Projects/AI-Glass-Bridge-R6'
OLD_FOLDER = OLD_ROOT / 'wifi-cache-metadata-r6e16e17f5g'
OLD_APP = OLD_FOLDER / 'BW1300 WiFi Diagnostic.app'
OLD_SOURCE = OLD_FOLDER / 'main.swift'
APP_NAME = 'BW1300 AI Glass Bridge.app'
OUTPUT_ROOT = HOME / 'Projects/BW1300-Versioned-Apps'
REPO_SOURCE = REPO / 'macOS/main.swift'
MANIFEST = REPO / 'release_manifest.json'
VERSION = REPO / 'VERSION.json'
PLIST_TEMPLATE = REPO / 'Packaging/Info.plist.version-template'
MAIN_REL = Path('Contents/MacOS/BW1300WiFiDiagnostic')
NESTED = [
    Path('Contents/MacOS/BW1300AIProbeGuided'),
    Path('Contents/MacOS/BW1300OCRAccurateProbe'),
    Path('Contents/MacOS/BW1300QAHelper'),
]
HELPERS = [
    Path('Contents/Resources/bw1300_analysis_cache_reuse.py'),
    Path('Contents/Resources/bw1300_analysis_cache_safe.py'),
    Path('Contents/Resources/bw1300_download_safe.py'),
    Path('Contents/Resources/bw1300_video_safe.py'),
]
EXPECTED_SOURCE_SHA = 'f2e6d96188f4ed904ba9d5705940e22a98db2a9fc5d209cdc0afc12fccc10fb9'
EXPECTED_FROZEN_SHA = '2de95795dce235605a9f8260fb845b343d19ca8a403aab0c2a70878f8b48fe16'
EXPECTED_TAG = 'v0.1.0-macos-beta.1'
EXPECTED_COMMIT_PREFIX = '8457a36'
BUNDLE_ID = 'local.bw1300.aiglassbridge.macos.beta'


def digest(file: Path) -> str:
    h = hashlib.sha256()
    with file.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def require(ok: bool, reason: str):
    if not ok:
        raise RuntimeError('HOLD_' + reason)


def run(args, timeout=240):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError('HOLD_COMMAND_TIMEOUT_' + Path(args[0]).name) from exc


def git(*args, timeout=30):
    p = run(['git', '-C', str(REPO), *args], timeout)
    require(p.returncode == 0, 'GIT_' + args[0].replace('-', '_').upper())
    return p.stdout.strip()


def signed_apple_identity():
    p = run(['security', 'find-identity', '-v', '-p', 'codesigning'], 30)
    require(p.returncode == 0, 'SIGNING_IDENTITY_QUERY')
    identities = []
    for line in p.stdout.splitlines():
        if 'Apple Development:' in line:
            m = re.search(r'\b[0-9a-fA-F]{40}\b', line)
            if m:
                identities.append(m.group())
    print('APPLE_DEVELOPMENT_IDENTITIES=', len(identities), flush=True)
    require(bool(identities), 'APPLE_DEVELOPMENT_IDENTITY_MISSING')
    return identities[0]


def check_static_inputs():
    print('===== BW1300 R6-E18-B3 VERSIONED APP BUILD =====', flush=True)
    print('MODE=ISOLATED_SIGNED_REBUILD', flush=True)
    for name, path in [
        ('REPO', REPO), ('SOURCE', REPO_SOURCE), ('MANIFEST', MANIFEST),
        ('VERSION', VERSION), ('PLIST_TEMPLATE', PLIST_TEMPLATE),
        ('OLD_APP', OLD_APP), ('OLD_SOURCE', OLD_SOURCE),
    ]:
        print(name + '_FOUND=', path.exists(), flush=True)
        require(path.exists() and not path.is_symlink(), name + '_MISSING_OR_SYMLINK')
    require((REPO / '.git').is_dir(), 'GIT_REPO_MISSING')
    require(git('rev-parse', '--show-toplevel') == str(REPO.resolve()), 'WRONG_GIT_ROOT')
    require(git('status', '--porcelain') == '', 'GIT_WORKTREE_DIRTY')
    require(git('branch', '--show-current') == 'main', 'GIT_BRANCH')
    head = git('rev-parse', 'HEAD')
    print('GIT_COMMIT=', head[:12], flush=True)
    require(head.startswith(EXPECTED_COMMIT_PREFIX), 'GIT_COMMIT_CHANGED')
    require(git('rev-list', '-n', '1', EXPECTED_TAG) == head, 'GIT_TAG_CHANGED')
    print('GIT_TAG=PASS', flush=True)
    require(digest(REPO_SOURCE) == EXPECTED_SOURCE_SHA, 'VERSIONED_SOURCE_SHA256')
    require(digest(OLD_SOURCE) == EXPECTED_FROZEN_SHA, 'OLD_SOURCE_SHA256')
    manifest = json.loads(MANIFEST.read_text(encoding='utf-8'))
    require(manifest.get('source_sha256') == EXPECTED_FROZEN_SHA, 'MANIFEST_ORIGINAL_SHA')
    require(manifest.get('versioned_source_sha256') == EXPECTED_SOURCE_SHA, 'MANIFEST_VERSIONED_SHA')
    version = json.loads(VERSION.read_text(encoding='utf-8'))
    require(version.get('app_version') == '0.1.0', 'VERSION_JSON_APP_VERSION')
    require(type(version.get('build')) is int and version['build'] == 1, 'VERSION_JSON_BUILD')
    require(version.get('development_baseline') == 'R6-E17F5G', 'VERSION_JSON_BASELINE')
    require(version.get('git_tag') == EXPECTED_TAG, 'VERSION_JSON_TAG')
    with PLIST_TEMPLATE.open('rb') as stream:
        plist = plistlib.load(stream)
    require(plist.get('CFBundleShortVersionString') == '0.1.0', 'PLIST_VERSION')
    require(str(plist.get('CFBundleVersion')) == '1', 'PLIST_BUILD')
    src = REPO_SOURCE.read_text(encoding='utf-8')
    require(src.count('CFBundleShortVersionString') == 1, 'SOURCE_VERSION_UI')
    require(src.count('CFBundleVersion') == 1, 'SOURCE_BUILD_UI')
    require(src.count('BW1300WiFiKeychainCredential.read()') == 2, 'SOURCE_KEYCHAIN_CALLS')
    require('import Security' in src and 'HOME_SSID_AUTO_SAVED' in src, 'SOURCE_CORE_FEATURES')
    require('bw1300_analysis_cache_reuse' in src, 'SOURCE_CACHE_FEATURE')
    expected_resources = [OLD_APP / MAIN_REL, OLD_APP / 'Contents/Info.plist']
    expected_resources += [OLD_APP / item for item in NESTED + HELPERS]
    require(all(p.is_file() and not p.is_symlink() for p in expected_resources),
            'OLD_APP_RESOURCES_INCOMPLETE')
    require(run(['codesign', '--verify', '--deep', '--strict', str(OLD_APP)], 90).returncode == 0,
            'OLD_APP_SIGNATURE')
    for rel in HELPERS:
        tracked = REPO / 'Helpers' / rel.name
        require(tracked.is_file() and not tracked.is_symlink(), 'TRACKED_HELPER_MISSING_' + rel.name)
        require(digest(tracked) == digest(OLD_APP / rel), 'HELPER_BASELINE_CHANGED_' + rel.name)
    old_hashes = {str(p): digest(p) for p in expected_resources}
    print('FROZEN_E17F5G=PASS', flush=True)
    print('VERSIONED_SOURCE=PASS', flush=True)
    print('HELPERS_MATCH_GITHUB=PASS', flush=True)
    print('VERSION=0.1.0', flush=True)
    print('BASE_BUILD=1', flush=True)
    return plist, old_hashes


def get_next_build():
    current = []
    if OUTPUT_ROOT.exists():
        require(OUTPUT_ROOT.is_dir() and not OUTPUT_ROOT.is_symlink(), 'UNSAFE_OUTPUT_ROOT')
        for entry in OUTPUT_ROOT.iterdir():
            m = re.fullmatch(r'v0\.1\.0-build([1-9][0-9]*)', entry.name)
            if m:
                require(entry.is_dir() and not entry.is_symlink(), 'UNSAFE_PRIOR_BUILD_DIR')
                require((entry / APP_NAME).is_dir(), 'INCOMPLETE_PRIOR_BUILD')
                current.append(int(m.group(1)))
    build = max(current, default=0) + 1
    print('NEXT_BUILD_NUMBER=', build, flush=True)
    return build, OUTPUT_ROOT / f'v0.1.0-build{build}'


def build():
    plist, old_hashes = check_static_inputs()
    signing_id = signed_apple_identity()
    build_number, target = get_next_build()
    require(not target.exists(), 'BUILD_TARGET_EXISTS')
    with tempfile.TemporaryDirectory(prefix='bw1300_e18b3_') as tmp:
        staging = Path(tmp)
        executable = staging / MAIN_REL.name
        command = [
            'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
            str(REPO_SOURCE), '-framework', 'SwiftUI', '-framework', 'AppKit',
            '-framework', 'Combine', '-framework', 'CoreLocation',
            '-framework', 'CoreWLAN', '-framework', 'CoreBluetooth',
            '-framework', 'Security', '-o', str(executable),
        ]
        compiled = run(command, 300)
        print('APP_BUILD_EXIT=', compiled.returncode, flush=True)
        if compiled.returncode:
            # Source contains no credential literals; show bounded compiler diagnostics.
            print('BUILD_ERROR=', compiled.stderr[-3800:], flush=True)
        require(compiled.returncode == 0, 'SWIFT_BUILD')
        print('VERSIONED_SOURCE_COMPILED=YES', flush=True)

        stage_app = staging / APP_NAME
        shutil.copytree(OLD_APP, stage_app, symlinks=False)
        shutil.copy2(executable, stage_app / MAIN_REL)
        plist['CFBundleIdentifier'] = BUNDLE_ID
        plist['CFBundleName'] = 'BW1300 AI Glass Bridge'
        plist['CFBundleDisplayName'] = 'BW1300 AI Glass Bridge'
        plist['CFBundleShortVersionString'] = '0.1.0'
        plist['CFBundleVersion'] = str(build_number)
        with (stage_app / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump(plist, stream)
        for rel in NESTED + HELPERS:
            require(digest(stage_app / rel) == old_hashes[str(OLD_APP / rel)],
                    'COPIED_HELPER_CHANGED_' + rel.name)
        print('PASSING_HELPERS_UNCHANGED=YES', flush=True)

        for rel in NESTED:
            result = run(['codesign', '--force', '--sign', signing_id,
                          str(stage_app / rel)], 90)
            print(rel.name + '_SIGN_EXIT=', result.returncode, flush=True)
            require(result.returncode == 0, 'NESTED_SIGN_' + rel.name)
        signed = run(['codesign', '--force', '--sign', signing_id, str(stage_app)], 120)
        print('APP_SIGN_EXIT=', signed.returncode, flush=True)
        require(signed.returncode == 0, 'APP_SIGN')
        verified = run(['codesign', '--verify', '--deep', '--strict', str(stage_app)], 90)
        print('SIGN_VERIFY_EXIT=', verified.returncode, flush=True)
        require(verified.returncode == 0, 'SIGN_VERIFY')
        with (stage_app / 'Contents/Info.plist').open('rb') as stream:
            readback = plistlib.load(stream)
        require(readback.get('CFBundleShortVersionString') == '0.1.0', 'VERSION_READBACK')
        require(str(readback.get('CFBundleVersion')) == str(build_number), 'BUILD_READBACK')
        require(readback.get('CFBundleDisplayName') == 'BW1300 AI Glass Bridge', 'NAME_READBACK')
        require(run(['codesign', '--verify', '--deep', '--strict', str(OLD_APP)], 60).returncode == 0,
                'OLD_APP_SIGNATURE_AFTER_BUILD')
        require(all(digest(Path(p)) == value for p, value in old_hashes.items()),
                'OLD_APP_CHANGED_DURING_BUILD')
        require(digest(OLD_SOURCE) == EXPECTED_FROZEN_SHA, 'FROZEN_SOURCE_CHANGED')
        require(digest(REPO_SOURCE) == EXPECTED_SOURCE_SHA, 'GITHUB_SOURCE_CHANGED')
        require(git('status', '--porcelain') == '', 'GITHUB_WORKTREE_CHANGED')

        output_report = {
            'app_version': '0.1.0', 'build': build_number,
            'development_baseline': 'R6-E17F5G', 'source_git_commit': git('rev-parse', 'HEAD'),
            'source_sha256': EXPECTED_SOURCE_SHA,
            'sign_verify': 'PASS', 'app_name': APP_NAME,
            'keychain_item_read_during_build': False,
            'manual_runtime_smoke_test': 'PENDING',
        }
        (staging / 'build-report.json').write_text(
            json.dumps(output_report, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')

        OUTPUT_ROOT.mkdir(parents=True, exist_ok=True)
        require(not target.exists(), 'TARGET_CREATED_CONCURRENTLY')
        # Atomic move on same volume is likely but not guaranteed across temp locations;
        # copy into a fresh hidden folder under destination then rename into place.
        pending = OUTPUT_ROOT / ('.pending-v0.1.0-build' + str(build_number))
        require(not pending.exists(), 'PENDING_BUILD_EXISTS')
        pending.mkdir()
        try:
            shutil.copytree(stage_app, pending / APP_NAME)
            shutil.copy2(staging / 'build-report.json', pending / 'build-report.json')
            require(run(['codesign', '--verify', '--deep', '--strict', str(pending / APP_NAME)], 90).returncode == 0,
                    'DEPLOYED_APP_SIGNATURE')
            pending.rename(target)
        except BaseException:
            # Preserve pending output for diagnosis; never delete prior builds.
            print('INCOMPLETE_STAGING_DIR=', pending, flush=True)
            raise
    print('\n===== FINAL =====', flush=True)
    print('RESULT=PASS_E18_B3_VERSIONED_APP_BUILD', flush=True)
    print('APP_VERSION=0.1.0', flush=True)
    print('BUILD_NUMBER=', build_number, flush=True)
    print('APP_PATH=', target / APP_NAME, flush=True)
    print('BUNDLE_IDENTIFIER=', BUNDLE_ID, flush=True)
    print('VERSION_UI=READS_INFO_PLIST', flush=True)
    print('APPLE_DEVELOPMENT_SIGNED=YES', flush=True)
    print('SIGN_VERIFY=PASS', flush=True)
    print('KEYCHAIN_LOOKUP_SOURCE=ENABLED', flush=True)
    print('KEYCHAIN_CREDENTIAL_ACCESSED_DURING_BUILD=NO', flush=True)
    print('PREVIOUS_APP_UNCHANGED=YES', flush=True)
    print('GITHUB_WORKTREE_UNCHANGED=YES', flush=True)
    print('GIT_PUSH_EXECUTED=NO', flush=True)
    print('WIFI_CHANGED_DURING_BUILD=NO', flush=True)
    print('BLE_COMMAND_SENT_DURING_BUILD=NO', flush=True)
    print('HTTP_REQUEST_SENT_DURING_BUILD=NO', flush=True)
    print('PHOTO_DOWNLOADED=NO', flush=True)
    print('REMOTE_DELETE=NO', flush=True)
    print('R6_E18_B3_COMPLETE=YES', flush=True)


if __name__ == '__main__':
    try:
        build()
    except (RuntimeError, OSError, ValueError, KeyError, json.JSONDecodeError, plistlib.InvalidFileException) as exc:
        # Errors never include embedded credentials.
        print('RESULT=' + str(exc), flush=True)
        sys.exit(1)
