import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:viewdex/features/updater/data/github_update_service.dart';
import 'package:viewdex/features/updater/data/update_preferences.dart';
import 'package:viewdex/features/updater/data/updater_platform_service.dart';
import 'package:viewdex/features/updater/domain/app_version.dart';
import 'package:viewdex/features/updater/domain/update_release.dart';
import 'package:viewdex/features/updater/presentation/update_dialog.dart';
import 'package:viewdex/features/updater/providers/updater_providers.dart';

class _FakePlatformService implements UpdaterPlatformService {
  final bool supported;
  final AppVersion? version;
  final List<String> abis;
  bool canInstall;
  String? installedPath;
  bool openedSettings = false;

  _FakePlatformService({
    this.supported = true,
    this.version = const AppVersion(major: 1, minor: 0, patch: 0, buildNumber: 1),
    this.abis = const ['arm64-v8a', 'armeabi-v7a'],
    this.canInstall = true,
  });

  @override
  bool get isSupported => supported;

  @override
  Future<AppVersion?> getInstalledVersion() async => version;

  @override
  Future<List<String>> getSupportedAbis() async => abis;

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<bool> openInstallPermissionSettings() async {
    openedSettings = true;
    return true;
  }

  @override
  Future<void> installApk(String filePath) async {
    installedPath = filePath;
  }
}

Map<String, dynamic> _sampleReleaseJson({
  String tag = 'v1.1.0',
  String body = 'Bug fixes and performance improvements.',
  List<Map<String, dynamic>>? assets,
}) {
  return {
    'tag_name': tag,
    'name': 'Viewdex $tag',
    'body': body,
    'html_url': 'https://github.com/bhoiparth358-beep/viewdex/releases/tag/$tag',
    'published_at': '2026-12-19T10:00:00Z',
    'prerelease': false,
    'assets': assets ??
        [
          {
            'name': 'Viewdex-$tag-universal.apk',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/$tag/Viewdex-$tag-universal.apk',
            'size': 25000000,
            'content_type': 'application/vnd.android.package-archive',
          },
          {
            'name': 'Viewdex-$tag-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/$tag/Viewdex-$tag-arm64-v8a.apk',
            'size': 15000000,
            'content_type': 'application/vnd.android.package-archive',
          },
          {
            'name': 'Viewdex-$tag-armeabi-v7a.apk',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/$tag/Viewdex-$tag-armeabi-v7a.apk',
            'size': 13000000,
            'content_type': 'application/vnd.android.package-archive',
          },
        ],
  };
}

void main() {
  group('AppVersion tests', () {
    test('parses v-prefixed, plain, prerelease, and build numbers', () {
      final v1 = AppVersion.tryParse('v1.2.3');
      expect(v1, isNotNull);
      expect(v1!.major, 1);
      expect(v1.minor, 2);
      expect(v1.patch, 3);
      expect(v1.buildNumber, isNull);

      final v2 = AppVersion.tryParse('2.0.1+14');
      expect(v2, isNotNull);
      expect(v2!.buildNumber, 14);
      expect(v2.fullDisplayName, '2.0.1+14');

      final pre = AppVersion.tryParse('1.3.0-beta.2');
      expect(pre, isNotNull);
      expect(pre!.preRelease, 'beta.2');
      expect(pre.displayName, '1.3.0-beta.2');

      expect(AppVersion.tryParse('invalid-tag'), isNull);
    });

    test('compares semantic versions accurately', () {
      expect(
        AppVersion.parse('1.0.1').isNewerThan(AppVersion.parse('1.0.0')),
        isTrue,
      );
      expect(
        AppVersion.parse('1.10.0').isNewerThan(AppVersion.parse('1.2.9')),
        isTrue,
      );
      expect(
        AppVersion.parse('1.0.0').isNewerThan(AppVersion.parse('1.0.0-beta.1')),
        isTrue,
      );
      expect(
        AppVersion.parse('1.0.0-beta.10')
            .isNewerThan(AppVersion.parse('1.0.0-beta.2')),
        isTrue,
      );
      expect(
        AppVersion.parse('1.0.0+2').isNewerThan(AppVersion.parse('1.0.0+1')),
        isTrue,
      );
      expect(
        AppVersion.parse('v1.0.0').isNewerThan(AppVersion.parse('1.0.0+5')),
        isFalse,
      );
    });
  });

  group('UpdateRelease & ABI selection tests', () {
    test('selects matching split APK in ABI priority order', () {
      final release = UpdateRelease.tryFromGitHubJson(_sampleReleaseJson());
      expect(release, isNotNull);

      final arm64 = release!.selectBestApk(['arm64-v8a', 'armeabi-v7a']);
      expect(arm64?.name, 'Viewdex-v1.1.0-arm64-v8a.apk');

      final armv7 = release.selectBestApk(['armeabi-v7a']);
      expect(armv7?.name, 'Viewdex-v1.1.0-armeabi-v7a.apk');
    });

    test('falls back to universal APK when ABI split is unavailable', () {
      final release = UpdateRelease.tryFromGitHubJson(_sampleReleaseJson());
      expect(release, isNotNull);

      final fallback = release!.selectBestApk(['x86_64']);
      expect(fallback?.name, 'Viewdex-v1.1.0-universal.apk');
    });

    test('parses SHA256SUMS.txt and attaches checksums to assets', () {
      const fakeHash =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final parsed = parseSha256Sums(
        '# comment line\n$fakeHash  Viewdex-v1.1.0-arm64-v8a.apk\n',
      );
      expect(parsed['Viewdex-v1.1.0-arm64-v8a.apk'], fakeHash);

      final release = UpdateRelease.tryFromGitHubJson(_sampleReleaseJson())!
          .withChecksums(parsed);
      final arm64 = release.selectBestApk(['arm64-v8a']);
      expect(arm64?.sha256, fakeHash);
    });
  });

  group('GitHubUpdateService tests', () {
    test('trusts only HTTPS GitHub hosts', () {
      expect(
        GitHubUpdateService.isTrustedGitHubUrl(
          Uri.parse('https://github.com/bhoiparth358-beep/viewdex/releases'),
        ),
        isTrue,
      );
      expect(
        GitHubUpdateService.isTrustedGitHubUrl(
          Uri.parse('https://objects.githubusercontent.com/file.apk'),
        ),
        isTrue,
      );
      expect(
        GitHubUpdateService.isTrustedGitHubUrl(
          Uri.parse('http://github.com/insecure.apk'),
        ),
        isFalse,
      );
      expect(
        GitHubUpdateService.isTrustedGitHubUrl(
          Uri.parse('https://evil.example.com/fake.apk'),
        ),
        isFalse,
      );
    });

    test('sanitizes APK filenames against path traversal', () {
      expect(
        GitHubUpdateService.sanitizeApkFileName('../../bad name?.apk'),
        'bad_name_.apk',
      );
    });

    test('fetches latest release and attaches SHA256SUMS.txt', () async {
      final apkBytes = utf8.encode('fake-apk-content');
      final expectedHash = sha256.convert(apkBytes).toString();
      final jsonPayload = _sampleReleaseJson(
        assets: [
          {
            'name': 'Viewdex-v1.1.0-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/Viewdex-v1.1.0-arm64-v8a.apk',
            'size': apkBytes.length,
            'content_type': 'application/vnd.android.package-archive',
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/SHA256SUMS.txt',
            'size': 100,
            'content_type': 'text/plain',
          },
        ],
      );

      final client = MockClient((request) async {
        if (request.url.path.endsWith('/releases/latest')) {
          return http.Response(jsonEncode(jsonPayload), 200);
        }
        if (request.url.path.endsWith('/SHA256SUMS.txt')) {
          return http.Response(
            '$expectedHash  Viewdex-v1.1.0-arm64-v8a.apk\n',
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = GitHubUpdateService(client: client);
      final release = await service.fetchLatestRelease();
      expect(release.tagName, 'v1.1.0');
      expect(release.selectBestApk(['arm64-v8a'])?.sha256, expectedHash);
      service.dispose();
    });

    test('maps 404 to noReleases error', () async {
      final client = MockClient((_) async => http.Response('Not Found', 404));
      final service = GitHubUpdateService(client: client);
      addTearDown(service.dispose);
      await expectLater(
        () => service.fetchLatestRelease(),
        throwsA(
          isA<UpdateException>()
              .having((e) => e.kind, 'kind', UpdateErrorKind.noReleases),
        ),
      );
    });

    test('fails closed when SHA256SUMS.txt is missing', () async {
      final client = MockClient(
        (_) async => http.Response(jsonEncode(_sampleReleaseJson()), 200),
      );
      final service = GitHubUpdateService(client: client);
      addTearDown(service.dispose);
      await expectLater(
        () => service.fetchLatestRelease(),
        throwsA(
          isA<UpdateException>()
              .having((e) => e.kind, 'kind', UpdateErrorKind.checksumMismatch),
        ),
      );
    });

    test('downloads APK, verifies valid checksum, and rejects mismatch', () async {
      final tempDir = await Directory.systemTemp.createTemp('viewdex_upd_test_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = utf8.encode('hello-viewdex-apk-bytes');
      final validHash = sha256.convert(payload).toString();

      final client = MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          Stream.value(payload),
          200,
          contentLength: payload.length,
        );
      });

      final service = GitHubUpdateService(
        client: client,
        cacheDirProvider: () async => tempDir,
      );

      final validAsset = UpdateAsset(
        name: 'Viewdex-v1.1.0-arm64-v8a.apk',
        downloadUrl:
            'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/Viewdex-v1.1.0-arm64-v8a.apk',
        sizeBytes: payload.length,
        contentType: 'application/vnd.android.package-archive',
        sha256: validHash,
      );

      final progressEvents = <int>[];
      final file = await service.downloadApk(
        validAsset,
        onProgress: (received, _) => progressEvents.add(received),
      );
      expect(file.existsSync(), isTrue);
      expect(await file.readAsBytes(), payload);
      expect(progressEvents.last, payload.length);

      final tamperedAsset = validAsset.copyWith(sha256: '0' * 64);
      await expectLater(
        () => service.downloadApk(
          tamperedAsset,
          onProgress: (_, __) {},
        ),
        throwsA(
          isA<UpdateException>()
              .having((e) => e.kind, 'kind', UpdateErrorKind.checksumMismatch),
        ),
      );
      expect(file.existsSync(), isFalse);
      service.dispose();
    });

    test('blocks redirect to untrusted host', () async {
      final tempDir = await Directory.systemTemp.createTemp('viewdex_redir_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final client = MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://malicious.example.com/payload.apk'},
        );
      });

      final service = GitHubUpdateService(
        client: client,
        cacheDirProvider: () async => tempDir,
      );
      addTearDown(service.dispose);

      const asset = UpdateAsset(
        name: 'Viewdex-v1.1.0-universal.apk',
        downloadUrl:
            'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/Viewdex-v1.1.0-universal.apk',
        sizeBytes: 10,
        contentType: 'application/vnd.android.package-archive',
        sha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      );

      await expectLater(
        () => service.downloadApk(asset, onProgress: (_, __) {}),
        throwsA(
          isA<UpdateException>()
              .having((e) => e.kind, 'kind', UpdateErrorKind.untrustedUrl),
        ),
      );
    });
  });

  group('UpdateDialog widget test', () {
    testWidgets('displays release notes and action buttons when update is available',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fakePlatform = _FakePlatformService();
      const fakeHash =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final releaseJson = _sampleReleaseJson(
        assets: [
          {
            'name': 'Viewdex-v1.1.0-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/Viewdex-v1.1.0-arm64-v8a.apk',
            'size': 15000000,
            'content_type': 'application/vnd.android.package-archive',
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url':
                'https://github.com/bhoiparth358-beep/viewdex/releases/download/v1.1.0/SHA256SUMS.txt',
            'size': 100,
            'content_type': 'text/plain',
          },
        ],
      );
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/SHA256SUMS.txt')) {
          return http.Response(
            '$fakeHash  Viewdex-v1.1.0-arm64-v8a.apk\n',
            200,
          );
        }
        return http.Response(jsonEncode(releaseJson), 200);
      });
      final service = GitHubUpdateService(client: client);
      addTearDown(service.dispose);
      final prefs = UpdatePreferences();
      final notifier = UpdaterNotifier(
        updateService: service,
        platformService: fakePlatform,
        preferences: prefs,
      );

      await notifier.checkForUpdates(manual: true);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            updaterProvider.overrideWith((_) => notifier),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: UpdateDialog(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Update Available (v1.1.0)'), findsOneWidget);
      expect(find.text('Bug fixes and performance improvements.'), findsOneWidget);
      expect(find.text('Update Now'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
    });
  });
}
