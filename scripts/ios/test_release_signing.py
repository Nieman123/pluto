import datetime as dt
import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import sys
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('signing', Path(__file__).with_name('release-signing.py'))
signing = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(signing)


def selected(environment='production'):
    return {'environment': environment, 'bundleId': 'events.pluto.app' + ('.staging' if environment == 'staging' else ''),
            'team': 'TEAM123456', 'prefix': 'W9Z7U26894', 'buildNumber': '2.1.0',
            'host': 'pluto-staging-92eb7.web.app' if environment == 'staging' else 'pluto.events'}


def profile(value):
    identifier = f"{value['prefix']}.{value['bundleId']}"
    return {'TeamIdentifier': [value['team']], 'ApplicationIdentifierPrefix': [value['prefix']],
            'ExpirationDate': dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=60),
            'UUID': '12345678-abcd-1234-abcd-123456789abc', 'DeveloperCertificates': [b'fixture certificate'],
            'Entitlements': {'application-identifier': identifier, 'com.apple.developer.team-identifier': value['team'],
                             'get-task-allow': False, 'beta-reports-active': True,
                             'com.apple.developer.applesignin': ['Default'], 'com.apple.developer.associated-domains': ['*'],
                             'keychain-access-groups': [value['prefix'] + '.*'],
                             'com.apple.developer.devicecheck.appattest-environment': 'production',
                             'aps-environment': 'production'}}


def archive(value):
    firebase = plistlib.loads((signing.ROOT / f"ios/Firebase/{value['environment']}/GoogleService-Info.plist").read_bytes())
    pubspec = (signing.ROOT / 'pubspec.yaml').read_text(encoding='utf-8')
    version_line = next(line for line in pubspec.splitlines() if line.startswith('version:'))
    version = version_line.split(':', 1)[1].split('+', 1)[0].strip()
    info = {'CFBundleIdentifier': value['bundleId'], 'CFBundleVersion': value['buildNumber'],
            'CFBundleShortVersionString': version, 'CFBundleSupportedPlatforms': ['iPhoneOS'], 'UIDeviceFamily': [1, 2],
            'DTSDKName': 'iphoneos26.2', 'DTXcode': '2630', 'CFBundleURLTypes': [{'CFBundleURLSchemes': [value['bundleId'], firebase['REVERSED_CLIENT_ID']]}]}
    ent = profile(value)['Entitlements']
    ent['com.apple.developer.associated-domains'] = ['applinks:' + value['host']]
    ent['keychain-access-groups'] = [value['prefix'] + '.' + value['bundleId']]
    return info, ent, firebase


class UploadTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        directory = root / 'tmp/ios-release'
        directory.mkdir(parents=True)
        self.ipa = root / 'Pluto Events.ipa'
        self.ipa.write_bytes(b'verified IPA fixture')
        self.value = {**selected(), 'operation': 'upload-testflight'}
        self.evidence = directory / 'verification.json'
        self.evidence.write_text(json.dumps({**self.value, 'verified': True,
            'ipaSha256': hashlib.sha256(self.ipa.read_bytes()).hexdigest()}))
        self.report = directory / 'upload-result.json'
        for mock in (patch.object(signing, 'ROOT', root),
                     patch.object(signing, 'settings', return_value=self.value),
                     patch.object(signing, 'ipa_file', return_value=self.ipa),
                     patch.dict(os.environ, {'ASC_KEY_ID': 'KEY123', 'ASC_ISSUER_ID': 'issuer'}),
                     patch('builtins.print')):
            mock.start()
            self.addCleanup(mock.stop)

    def result(self, stdout='', stderr='', code=0):
        return subprocess.CompletedProcess([], code, stdout, stderr)

    def test_receipt_on_either_stream_confirms_upload_and_preserves_both_steps(self):
        receipt = 'UPLOAD SUCCEEDED with no errors\nDelivery UUID: 8455186c-8b1a-402b-b4b7-0028e3e93dec'
        for stream in ('stdout', 'stderr'):
            with self.subTest(stream=stream), patch.object(signing.subprocess, 'run', side_effect=[
                    self.result(stderr='No errors validating archive'), self.result(**{stream: receipt})]) as run:
                signing.upload()
                report = json.loads(self.report.read_text())
                self.assertTrue(report['uploaded'])
                self.assertEqual(report['deliveryId'], '8455186c-8b1a-402b-b4b7-0028e3e93dec')
                self.assertEqual(report['steps'][0]['stderr'], 'No errors validating archive')
                self.assertEqual(report['steps'][1][stream], receipt)
                self.assertEqual([call[0][0][-1] for call in run.call_args_list], ['--validate-app', '--upload-app'])
                self.assertNotIn('--output-format', run.call_args[0][0])

    def test_legacy_upload_confirmation_is_supported(self):
        with patch.object(signing.subprocess, 'run', side_effect=[self.result(),
                self.result(stderr="No errors uploading archive at '/tmp/app.ipa'.")]):
            signing.upload()
        self.assertTrue(json.loads(self.report.read_text())['uploaded'])

    def test_zero_exit_without_upload_receipt_is_unconfirmed(self):
        for output in ('', 'Usage: altool --upload-app', 'ERROR: Invalid API key',
                       'No errors validating archive', '{"product-errors": [{"message": "Rejected"}]}'):
            with self.subTest(output=output), patch.object(signing.subprocess, 'run', side_effect=[
                    self.result(), self.result(stderr=output)]):
                with self.assertRaisesRegex(ValueError, 'no explicit upload confirmation'):
                    signing.upload()
                report = json.loads(self.report.read_text())
                self.assertIsNone(report['uploaded'])
                self.assertEqual(report['status'], 'unconfirmed')
                self.assertEqual(report['steps'][1]['stderr'], output)

    def test_failed_validation_never_uploads_and_keeps_diagnostics(self):
        with patch.object(signing.subprocess, 'run', return_value=self.result(stderr='Validation failed', code=1)) as run:
            with self.assertRaisesRegex(ValueError, '--validate-app exited 1'):
                signing.upload()
            self.assertEqual(run.call_count, 1)
        report = json.loads(self.report.read_text())
        self.assertIsNone(report['uploaded'])
        self.assertEqual(report['steps'][0]['stderr'], 'Validation failed')

    def test_nonzero_upload_exit_keeps_diagnostics_even_with_success_text(self):
        with patch.object(signing.subprocess, 'run', side_effect=[self.result(),
                self.result(stdout='UPLOAD SUCCEEDED', stderr='Connection lost', code=1)]):
            with self.assertRaisesRegex(ValueError, '--upload-app exited 1'):
                signing.upload()
        report = json.loads(self.report.read_text())
        self.assertIsNone(report['uploaded'])
        self.assertEqual(report['steps'][1]['exitCode'], 1)
        self.assertEqual(report['steps'][1]['stdout'], 'UPLOAD SUCCEEDED')
        self.assertEqual(report['steps'][1]['stderr'], 'Connection lost')

    def test_changed_ipa_is_rejected_before_contacting_apple(self):
        self.ipa.write_bytes(b'tampered')
        with patch.object(signing.subprocess, 'run') as run:
            with self.assertRaisesRegex(ValueError, 'exact verified IPA'):
                signing.upload()
            run.assert_not_called()

    def test_artifact_and_console_diagnostics_redact_authentication(self):
        output = ('Authorization: Bearer secret-token\nAuthorization: Basic secret-basic\n'
                  'eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJ0ZXN0In0.signature\n'
                  'https://apple.example/upload?signature=secret-query\n'
                  '-----BEGIN PRIVATE KEY-----\nsecret-key\n-----END PRIVATE KEY-----')
        with patch.object(signing.subprocess, 'run', side_effect=[self.result(), self.result(stderr=output)]), patch('builtins.print') as printed:
            with self.assertRaises(ValueError):
                signing.upload()
        diagnostic = self.report.read_text() + str(printed.call_args_list)
        for secret in ('secret-token', 'secret-basic', 'eyJhbGci', 'secret-query', 'secret-key'):
            self.assertNotIn(secret, diagnostic)
        self.assertIn('[REDACTED', diagnostic)


class ReleaseSigningTests(unittest.TestCase):
    def test_certificate_prefix_is_attached_and_missing_certificate_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            app, prefix = Path('Runner.app'), Path(temp) / 'leaf-'
            leaf = Path(str(prefix) + '0')
            with patch.object(signing, 'run') as run:
                with self.assertRaisesRegex(ValueError, 'No leaf signing certificate'):
                    signing.read_signing_certificate(app, prefix)
                run.assert_called_once_with('codesign', '--display', '--extract-certificates=' + str(prefix), str(app))
            leaf.write_bytes(b'fixture certificate')
            with patch.object(signing, 'run'):
                self.assertEqual(signing.read_signing_certificate(app, prefix), leaf.read_bytes())
            leaf.write_bytes(b'')
            with patch.object(signing, 'run'):
                with self.assertRaisesRegex(ValueError, 'No leaf signing certificate'):
                    signing.read_signing_certificate(app, prefix)

    def test_codesign_failures_identify_operation_and_preserve_diagnostic(self):
        with patch.object(signing.subprocess, 'run') as run:
            run.return_value.returncode = 1
            run.return_value.stderr = b'/tmp/leaf-: No such file or directory\n'
            with self.assertRaisesRegex(ValueError, 'codesign --display failed.*No such file or directory'):
                signing.run('codesign', '--display', '--extract-certificates', '/tmp/leaf-', 'Runner.app')

    def test_password_receiving_tools_keep_diagnostics_private(self):
        with patch.object(signing.subprocess, 'run') as run:
            run.return_value.returncode = 1
            run.return_value.stderr = b'sensitive diagnostic fixture'
            with self.assertRaises(ValueError) as error:
                signing.run('security', 'import', 'distribution.p12', '-P', 'password fixture')
            self.assertNotIn('sensitive diagnostic', str(error.exception))
            self.assertNotIn('password fixture', str(error.exception))

    def test_reads_p12_with_old_and_new_encryption_and_rejects_a_wrong_password(self):
        password = {**os.environ, 'IOS_DISTRIBUTION_P12_PASSWORD': 'test-only-p12-password'}
        with tempfile.TemporaryDirectory() as temp:
            key, certificate = str(Path(temp) / 'key.pem'), str(Path(temp) / 'cert.pem')
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', certificate,
                            '-days', '1', '-subj', '/CN=Synthetic signing test'], check=True, capture_output=True)
            export = ['pkcs12', '-export', '-inkey', key, '-in', certificate, '-passout', 'env:IOS_DISTRIBUTION_P12_PASSWORD', '-out']
            modern, legacy = Path(temp) / 'modern.p12', Path(temp) / 'legacy.p12'
            subprocess.run(['openssl', *export, str(modern)], env=password, check=True, capture_output=True)
            # RC2 is the OpenSSL 1.1 default; newer versions write it with -legacy.
            rc2 = ['-certpbe', 'PBE-SHA1-RC2-40', '-keypbe', 'PBE-SHA1-3DES', '-macalg', 'sha1']
            made = [subprocess.run([*tool, *export, str(legacy), *rc2, *extra], env=password, capture_output=True).returncode == 0
                    for tool, extra in ((['openssl'], []), (['openssl'], ['-legacy'])) if not legacy.exists() or not legacy.stat().st_size]
            self.assertTrue(any(made), 'could not create the RC2 fixture')
            with patch.dict(os.environ, password):
                for p12 in (modern, legacy):
                    self.assertIn(b'BEGIN CERTIFICATE', signing.read_p12_certificate(p12))
            with patch.dict(os.environ, {'IOS_DISTRIBUTION_P12_PASSWORD': 'wrong password'}):
                with self.assertRaisesRegex(ValueError, 'IOS_DISTRIBUTION_P12_PASSWORD'):
                    signing.read_p12_certificate(legacy)

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires real macOS signed code and codesign.')
    def test_real_macos_certificate_extraction_with_custom_prefix(self):
        # The selected Xcode bundle is already distribution-signed by Apple;
        # certificate extraction needs no Pluto signing keys or account access.
        xcode = Path(signing.run('xcode-select', '--print-path')).parents[1]
        with tempfile.TemporaryDirectory() as temp:
            prefix = Path(temp) / 'xcode-certificate-'
            broken = signing.subprocess.run(['codesign', '--display', '--extract-certificates', str(prefix), str(xcode)], cwd=temp, capture_output=True)
            self.assertNotEqual(broken.returncode, 0, 'a separate optional prefix must be rejected as an input path')
            self.assertIn(str(prefix).encode(), broken.stderr)
            self.assertTrue(signing.read_signing_certificate(xcode, prefix))
            signing.run('openssl', 'x509', '-inform', 'DER', '-in', str(prefix) + '0', '-noout')

    def test_entitlements_use_explicit_plain_xml_stdout_and_reject_invalid_output(self):
        app = Path('Runner.app')
        entitlements = archive(selected())[1]
        with patch.object(signing, 'run', return_value=plistlib.dumps(entitlements)) as run:
            self.assertEqual(signing.read_entitlements(app), entitlements)
            run.assert_called_once_with('codesign', '--display', '--entitlements', '-', '--xml', str(app), binary=True)
        xml = plistlib.dumps(entitlements)
        wrapped = bytes.fromhex('fade7171') + (len(xml) + 8).to_bytes(4, 'big') + xml
        for invalid in (wrapped, b'', b'<plist><dict>', plistlib.dumps(['wrong shape'])):
            with patch.object(signing, 'run', return_value=invalid):
                with self.assertRaisesRegex(ValueError, 'entitlements'):
                    signing.read_entitlements(app)

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires the real macOS codesign tool.')
    def test_real_macos_codesign_xml_extraction(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            executable, entitlements_file = root / 'signing-probe', root / 'probe.plist'
            shutil.copyfile('/usr/bin/true', executable)
            executable.chmod(0o755)
            expected = {'com.apple.security.app-sandbox': True}
            entitlements_file.write_bytes(plistlib.dumps(expected))
            signing.run('codesign', '--force', '--sign', '-', '--entitlements', str(entitlements_file), str(executable))
            signing.run('codesign', '--verify', '--strict', str(executable))
            self.assertEqual(signing.read_entitlements(executable), expected)

    def test_verify_reads_xml_from_both_archive_and_export_before_producing_upload_evidence(self):
        value = {**selected(), 'operation': 'upload-testflight', 'revision': 'a' * 40}
        info, entitlements, firebase = archive(value)
        with tempfile.TemporaryDirectory() as temp:
            root, work = Path(temp), Path(temp) / 'signing'
            work.mkdir()
            app = root / 'build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app'
            app.mkdir(parents=True)
            (app / 'Info.plist').write_bytes(plistlib.dumps(info))
            (app / 'GoogleService-Info.plist').write_bytes(plistlib.dumps(firebase))
            config = root / 'ios/Firebase/production'
            config.mkdir(parents=True)
            (config / 'GoogleService-Info.plist').write_bytes(plistlib.dumps(firebase))
            (root / 'pubspec.yaml').write_text(f"version: {info['CFBundleShortVersionString']}+1\n", encoding='utf-8')
            (root / 'tmp/ios-release').mkdir(parents=True)
            ipa = root / 'build/ios/ipa/Runner.ipa'
            ipa.parent.mkdir(parents=True)
            with zipfile.ZipFile(ipa, 'w') as bundle:
                bundle.writestr('Payload/Runner.app/Info.plist', plistlib.dumps(info))
                bundle.writestr('Payload/Runner.app/GoogleService-Info.plist', plistlib.dumps(firebase))
                bundle.writestr('Payload/Runner.app/embedded.mobileprovision', b'profile fixture')

            def tools(*args, **kwargs):
                if args[:3] == ('codesign', '--display', '--entitlements'):
                    self.assertEqual(args[2:5], ('--entitlements', '-', '--xml'))
                    self.assertTrue(kwargs['binary'])
                    return plistlib.dumps(entitlements)
                if args[:2] == ('codesign', '--verify'):
                    return ''
                if args[:2] == ('codesign', '--display') and args[2].startswith('--extract-certificates='):
                    self.assertEqual(len(args), 4, 'the certificate prefix must not become an extra input path')
                    Path(args[2].split('=', 1)[1] + '0').write_bytes(b'fixture certificate')
                    return ''
                if args[0] == 'ditto':
                    with zipfile.ZipFile(args[3]) as bundle:
                        bundle.extractall(args[4])
                    return ''
                if args[0] == 'security':
                    return plistlib.dumps(profile(value))
                if args[0] == 'openssl':
                    return b'fixture certificate'
                self.fail('Unexpected signing command: ' + args[0])

            with patch.object(signing, 'ROOT', root), patch.object(signing, 'folder', return_value=work), patch.object(signing, 'settings', return_value=value), patch.object(signing, 'run', side_effect=tools) as run:
                signing.verify()
                extraction = [call for call in run.call_args_list if call[0][0:3] == ('codesign', '--display', '--entitlements')]
                self.assertEqual(len(extraction), 2)
                self.assertEqual(Path(extraction[0][0][-1]), app)
                self.assertEqual(Path(extraction[1][0][-1]), work / 'exported/Payload/Runner.app')
            evidence = json.loads((root / 'tmp/ios-release/verification.json').read_text())
            self.assertTrue(evidence['verified'])
            self.assertEqual(evidence['bundleId'], value['bundleId'])
            self.assertEqual(len(evidence['ipaSha256']), 64)

    def test_profiles_allow_real_app_prefix_distinct_from_team_and_both_flavors(self):
        for environment in ('production', 'staging'):
            value = selected(environment)
            self.assertEqual(signing.validate_profile(profile(value), value, b'fixture certificate'), '12345678-abcd-1234-abcd-123456789abc')
            signing.validate_archive(*archive(value)[:2], value, archive(value)[2])

    def test_profiles_reject_crossed_identity_expiration_wrong_certificate_and_non_store_types(self):
        value = selected()
        for change in [{'TeamIdentifier': ['OTHER12345']}, {'ApplicationIdentifierPrefix': ['OTHER12345']},
                       {'ExpirationDate': dt.datetime(2020, 1, 1)}, {'ProvisionedDevices': ['device']},
                       {'ProvisionsAllDevices': True}, {'DeveloperCertificates': [b'wrong certificate']}]:
            with self.assertRaises(ValueError): signing.validate_profile({**profile(value), **change}, value, b'fixture certificate')
        with self.assertRaises(ValueError): signing.validate_profile(profile(selected('staging')), value)

    def test_profiles_require_all_native_capabilities_and_an_exact_app_id(self):
        value = selected()
        for key, bad in [('application-identifier', 'W9Z7U26894.*'), ('get-task-allow', True), ('beta-reports-active', False),
                         ('com.apple.developer.applesignin', []), ('com.apple.developer.associated-domains', []), ('keychain-access-groups', ['OTHER.*']),
                         ('com.apple.developer.devicecheck.appattest-environment', 'development'),
                         ('aps-environment', 'development'), ('aps-environment', None)]:
            current = profile(value)
            current['Entitlements'][key] = bad
            with self.assertRaises(ValueError): signing.validate_profile(current, value)

    def test_archive_rejects_simulator_old_sdk_replaced_build_crossed_firebase_and_lost_capabilities(self):
        value = selected()
        for change in [{'CFBundleVersion': '2.2.0'}, {'CFBundleIdentifier': 'events.pluto.app.staging'},
                       {'CFBundleShortVersionString': '9.0.0'}, {'DTSDKName': 'iphoneos18.5'}, {'DTXcode': '1640'},
                       {'CFBundleSupportedPlatforms': ['iPhoneSimulator']}, {'UIDeviceFamily': [1]}, {'CFBundleURLTypes': []}]:
            info, ent, firebase = archive(value)
            with self.assertRaises(ValueError): signing.validate_archive({**info, **change}, ent, value, firebase)
        info, ent, firebase = archive(value)
        with self.assertRaises(ValueError): signing.validate_archive(info, ent, value, {**firebase, 'PROJECT_ID': 'wrong'})
        for change in [{'application-identifier': 'OTHER.events.pluto.app'}, {'get-task-allow': True},
                       {'com.apple.developer.associated-domains': []}, {'com.apple.developer.applesignin': []}, {'keychain-access-groups': []},
                       {'com.apple.developer.devicecheck.appattest-environment': 'development'},
                       {'aps-environment': 'development'}, {'aps-environment': None}]:
            with self.assertRaises(ValueError): signing.validate_archive(info, {**ent, **change}, value, firebase)

    def test_attempt_mismatch_is_rejected_before_signing_credentials_are_read(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'tmp/ios-release').mkdir(parents=True)
            (root / 'tmp/ios-release/manifest.json').write_text(json.dumps({'environment': 'production', 'operation': 'build-only',
                'revision': 'a' * 40, 'bundleId': 'events.pluto.app', 'buildNumber': '2.1.0'}))
            env = {'IOS_ENVIRONMENT': 'production', 'IOS_OPERATION': 'build-only', 'IOS_REVISION': 'a' * 40,
                   'GITHUB_RUN_NUMBER': '2', 'GITHUB_RUN_ATTEMPT': '2'}
            with patch.object(signing, 'ROOT', root), patch.dict(os.environ, env, clear=True):
                with self.assertRaisesRegex(ValueError, 'workflow attempt'): signing.settings()

    def test_cleanup_removes_only_owned_files_and_restores_original_keychain_list(self):
        with tempfile.TemporaryDirectory() as temp:
            root, home = Path(temp), Path(temp) / 'home'
            work = root / 'pluto-ios-signing'
            work.mkdir()
            config = root / 'config/Signing.generated.xcconfig'
            files = {'config': config, 'profile': home / 'Library/MobileDevice/Provisioning Profiles/demo.mobileprovision',
                     'apiKey': home / '.private_keys/AuthKey_1234567890.p8', 'keychain': work / 'distribution.keychain-db'}
            for file in files.values():
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text('fixture')
            state = {k: str(v) for k, v in files.items()}
            state['keychains'] = ['/original/login.keychain-db']
            signing.save_state(work, state)
            with patch.dict(os.environ, {'RUNNER_TEMP': temp}), patch.object(Path, 'home', return_value=home), patch.object(signing, 'SIGNING_CONFIG', config), patch.object(signing.subprocess, 'run') as run:
                run.return_value.returncode = 0
                signing.cleanup()
                self.assertEqual(run.call_args_list[0][0][0], ('security', 'list-keychains', '-d', 'user', '-s', '/original/login.keychain-db'))
            self.assertFalse(work.exists())
            self.assertTrue(all(not file.exists() for file in files.values()))

    def test_cleanup_rejects_tampered_paths_before_deleting_anything(self):
        for key in ('keychain', 'profile', 'apiKey', 'config'):
            with tempfile.TemporaryDirectory() as temp:
                work = Path(temp) / 'pluto-ios-signing'
                work.mkdir()
                external = Path(temp) / 'keep.txt'
                external.write_text('keep')
                signing.save_state(work, {key: str(external), 'keychains': []})
                with patch.dict(os.environ, {'RUNNER_TEMP': temp}), patch.object(signing.subprocess, 'run') as run:
                    with self.assertRaises(ValueError): signing.cleanup()
                    run.assert_not_called()
                self.assertEqual(external.read_text(), 'keep')


if __name__ == '__main__': unittest.main()
