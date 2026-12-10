"""Check installed resource access and exercise release signing without a real build."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ReleasePackagingTests(unittest.TestCase):
    def test_main_app_uses_installed_resource_resolver(self):
        sources = ROOT / 'Sources' / 'Typeflux'
        resolver = sources / 'App' / 'AppResourceBundle.swift'
        direct_accessor = re.compile(r'\bBundle\s*\.\s*module\b|\bBundle\s*(?:=|\?\?)\s*\.\s*module\b')
        offenders = []
        for source in sorted(sources.rglob('*.swift')):
            if source == resolver:
                continue
            for line_number, line in enumerate(source.read_text().splitlines(), 1):
                code = line.partition('//')[0]
                if direct_accessor.search(code):
                    offenders.append(f'{source.relative_to(ROOT)}:{line_number}')
        self.assertFalse(offenders, 'Use Bundle.appResources in the main app:\n' + '\n'.join(offenders))

    def run_release(self, fail_tokenizer=False, missing_identity=False, build_system_flag=True,
                    help_status=0, sdk='26.5', otool_status=0, arch='native'):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            scripts = root / 'scripts'
            scripts.mkdir()
            for name in ['build_release.sh', 'signing_keychain.sh', 'copy_inference_helper.sh', 'copy_media_helper.sh',
                         'copy_resource_bundles.sh', 'copy_chat_window_helper.sh', 'embed_swift_runtime.py']:
                shutil.copyfile(ROOT / 'scripts' / name, scripts / name)
            app = root / 'app'
            app.mkdir()
            for name in ['Info.plist', 'Typeflux.icns', 'TypefluxRuntime.entitlements', 'TypefluxInferenceHelper.entitlements', 'ChatWindowHelper-Info.plist']:
                shutil.copyfile(ROOT / 'app' / name, app / name)
            products = root / 'products'
            products.mkdir()
            for name in ['Typeflux', 'TypefluxInferenceHelper', 'TypefluxMediaHelper', 'TypefluxChatWindowHelper']:
                binary = products / name
                binary.write_text('#!/bin/sh\nexit 0\n')
                binary.chmod(0o755)
            for name in ['swift-transformers_Hub.bundle', 'Typeflux_Typeflux.bundle',
                         'TypefluxChat_TypefluxChat.bundle', 'PermissionFlow_PermissionFlow.bundle']:
                bundle = products / name
                bundle.mkdir()
                (bundle / 'resource.json').write_text('{}')
            (scripts / 'install_semantic_helper.sh').write_text('#!/bin/sh\nmkdir -p "$1/SemanticSearch"\n')
            (scripts / 'audit_macho_minos.sh').write_text('#!/bin/sh\nexit 0\n')
            (scripts / 'audit_macho_minos.sh').chmod(0o755)
            binaries = root / 'tools'
            binaries.mkdir()
            keychain = root / 'test signing.keychain-db'
            keychain.touch()
            tools = {
                'security': """#!/bin/sh
[ "$*" = "find-identity -v -p codesigning $TYPEFLUX_CODESIGN_KEYCHAIN" ] || exit 2
[ "$FIXTURE_MISSING_IDENTITY" = 0 ] || exit 0
echo '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Developer ID Application: fixture"'
""",
                'swift': '''#!/bin/sh
case "$*" in
  *--help*) printf '%s\\n' "$FIXTURE_HELP"; exit "$FIXTURE_HELP_STATUS";;
esac
echo "$*" >> "$FIXTURE_SWIFT_LOG"
case "$*" in *--show-bin-path*) echo "$FIXTURE_PRODUCTS";; esac
''',
                'otool': '''#!/bin/sh
[ "$1 $2 $3" = "-arch all -l" ] || exit 2
[ "$FIXTURE_OTOOL_STATUS" = 0 ] || exit "$FIXTURE_OTOOL_STATUS"
for sdk in $FIXTURE_SDK; do printf ' platform 1\\n    minos 13.0\\n      sdk %s\\n' "$sdk"; done
''',
                'lipo': '#!/bin/sh\necho arm64 x86_64\n',
                'ditto': '#!/bin/sh\nexit 0\n',
                'codesign': '''#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
target = args[-1]
log = pathlib.Path(os.environ['FIXTURE_SIGNATURES'])
rows = json.loads(log.read_text()) if log.exists() else []
rows.append(args)
log.write_text(json.dumps(rows))
if target.endswith('swift-transformers_Hub.bundle') and os.environ['FIXTURE_FAIL'] == '1':
    sys.exit(23)
if target.endswith('/MacOS/Typeflux') or target.endswith('.app'):
    if not any(row[-1].endswith('swift-transformers_Hub.bundle') for row in rows[:-1]):
        sys.exit(24)
''',
            }
            for name, text in tools.items():
                path = binaries / name
                path.write_text(text)
                path.chmod(0o755)
            env = {key: value for key, value in os.environ.items() if not key.startswith('TYPEFLUX_')}
            env.update(PATH=str(binaries) + os.pathsep + env['PATH'],
                       TYPEFLUX_RELEASE_VARIANT='app-only', TYPEFLUX_CODESIGN_IDENTITY='Developer ID Application: fixture',
                       TYPEFLUX_CODESIGN_KEYCHAIN=str(keychain), FIXTURE_MISSING_IDENTITY=str(int(missing_identity)),
                       FIXTURE_PRODUCTS=str(products), FIXTURE_SIGNATURES=str(root / 'signatures.json'),
                       FIXTURE_FAIL='1' if fail_tokenizer else '0',
                       FIXTURE_HELP='  --build-system <build-system>' if build_system_flag else '  --arch <arch>',
                       FIXTURE_HELP_STATUS=str(help_status), FIXTURE_SDK=sdk,
                       FIXTURE_OTOOL_STATUS=str(otool_status), FIXTURE_SWIFT_LOG=str(root / 'swift.log'),
                       TYPEFLUX_RELEASE_ARCH=arch)
            trace_env = root / 'trace-env'
            trace_env.write_text("PS4='+${BASH_SOURCE}:${LINENO}:'\n")
            env['BASH_ENV'] = str(trace_env)
            result = subprocess.run(['bash', '-x', str(scripts / 'build_release.sh')], env=env,
                                    capture_output=True, text=True, timeout=30)
            if os.environ.get('SHELL_COVERAGE_TRACE'):
                with open(os.environ['SHELL_COVERAGE_TRACE'], 'a') as trace:
                    trace.write(result.stderr)
            log = root / 'signatures.json'
            rows = json.loads(log.read_text()) if log.exists() else []
            swift_log = root / 'swift.log'
            result.swift_calls = swift_log.read_text().splitlines() if swift_log.exists() else []
            return result, rows

    def test_tokenizer_is_signed_before_workers_and_host_without_host_entitlements(self):
        result, rows = self.run_release()
        self.assertEqual(result.returncode, 0, result.stderr)
        tokenizer = next(i for i, row in enumerate(rows) if row[-1].endswith('swift-transformers_Hub.bundle'))
        host = next(i for i, row in enumerate(rows) if row[-1].endswith('/MacOS/Typeflux'))
        worker = next(i for i, row in enumerate(rows) if row[-1].endswith('/TypefluxInferenceHelper'))
        for row in rows:
            if '--sign' in row:
                self.assertTrue(row[row.index('--keychain') + 1].endswith('/test signing.keychain-db'))
        self.assertLess(tokenizer, worker)
        self.assertLess(worker, host)
        self.assertIn('--timestamp', rows[tokenizer])
        self.assertIn('runtime', rows[tokenizer])
        self.assertNotIn('--entitlements', rows[tokenizer])
        self.assertTrue(any('--verify' in row and '--strict' in row for row in rows))

    def test_missing_identity_stops_before_building_or_signing(self):
        result, rows = self.run_release(missing_identity=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(rows, [])
        self.assertNotIn('Building Typeflux release bundle', result.stdout)
        self.assertIn('No matching Developer ID', result.stderr)

    def test_tokenizer_signature_failure_stops_before_signing_host(self):
        result, rows = self.run_release(fail_tokenizer=True)
        self.assertEqual(result.returncode, 23)
        self.assertEqual(len(rows), 1)
        self.assertTrue(rows[0][-1].endswith('swift-transformers_Hub.bundle'))

    def test_native_build_system_is_used_for_the_build_and_its_bin_path(self):
        for arch in ['native', 'arm64', 'x86_64']:
            with self.subTest(arch=arch):
                result, _ = self.run_release(arch=arch)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(result.swift_calls), 2)
                for call in result.swift_calls:
                    self.assertIn('--build-system native', call)
                self.assertIn('Build system: native', result.stdout)
                self.assertIn('Main executable SDK: 26.5', result.stdout)

    def test_toolchain_without_build_system_flag_builds_with_its_default(self):
        for kwargs in [{'build_system_flag': False}, {'build_system_flag': False, 'help_status': 1}]:
            with self.subTest(kwargs=kwargs):
                result, _ = self.run_release(**kwargs)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(result.swift_calls), 2)
                for call in result.swift_calls:
                    self.assertNotIn('--build-system', call)
                self.assertIn('toolchain default', result.stdout)

    def test_supported_sdk_versions_pass(self):
        for sdk in ['26', '26.0', '27.2', '26.5 27.2']:
            with self.subTest(sdk=sdk):
                result, _ = self.run_release(sdk=sdk)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'Main executable SDK: {sdk}\n', result.stdout)

    def test_old_or_unreadable_sdk_stops_before_signing(self):
        cases = [({'sdk': '13.0'}, 'has SDK 13.0'), ({'sdk': '25.9'}, 'has SDK 25.9'),
                 ({'sdk': '27.2 13.0'}, 'has SDK 13.0'), ({'sdk': 'n/a'}, 'has SDK n/a'),
                 ({'sdk': ''}, 'no SDK version found'), ({'otool_status': 1}, 'cannot read the load commands')]
        for kwargs, message in cases:
            with self.subTest(kwargs=kwargs):
                result, rows = self.run_release(**kwargs)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertEqual(rows, [])
                self.assertNotIn('Release archive created', result.stdout)


if __name__ == '__main__':
    unittest.main()
