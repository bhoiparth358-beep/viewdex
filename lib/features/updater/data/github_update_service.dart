import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/logging/app_logger.dart';
import '../domain/update_release.dart';

enum UpdateErrorKind {
  network,
  rateLimit,
  noReleases,
  invalidResponse,
  untrustedUrl,
  checksumMismatch,
  cancelled,
  storage,
}

class UpdateException implements Exception {
  final UpdateErrorKind kind;
  final String message;

  const UpdateException(this.kind, this.message);

  @override
  String toString() => message;
}

class DownloadCancelToken {
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;

  void cancel() {
    _isCancelled = true;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Fetches latest Viewdex releases from GitHub Releases and securely downloads
/// APK updates with redirect-host validation and optional SHA-256 verification.
class GitHubUpdateService {
  static const String repoOwner = 'bhoiparth358-beep';
  static const String repoName = 'viewdex';
  static const String latestReleaseEndpoint =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
  static const String updatesDirName = 'updates';
  static const Duration requestTimeout = Duration(seconds: 15);
  static const Duration downloadTimeout = Duration(seconds: 45);
  static const int maxRedirects = 5;
  static const int maxReleaseJsonBytes = 1024 * 1024; // 1 MB
  static const int maxChecksumBytes = 64 * 1024; // 64 KB
  static const int maxApkSizeBytes = 300 * 1024 * 1024; // 300 MB

  static const Set<String> _trustedHosts = {
    'github.com',
    'api.github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  final http.Client _client;
  final Future<Directory> Function()? _cacheDirProvider;

  GitHubUpdateService({
    http.Client? client,
    Future<Directory> Function()? cacheDirProvider,
  })  : _client = client ?? http.Client(),
        _cacheDirProvider = cacheDirProvider;

  /// Validates that [uri] uses HTTPS, default port, no userinfo, and an
  /// allowlisted GitHub host.
  static bool isTrustedGitHubUrl(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    return _trustedHosts.contains(host);
  }

  /// Sanitizes an asset filename to prevent path traversal or invalid characters.
  static String sanitizeApkFileName(String rawName) {
    final base = p.basename(rawName).trim();
    final cleaned = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'viewdex-update.apk';
    }
    return cleaned.toLowerCase().endsWith('.apk') ? cleaned : '$cleaned.apk';
  }

  /// Fetches the latest published GitHub Release and requires valid checksums
  /// from `SHA256SUMS.txt` (fails closed).
  Future<UpdateRelease> fetchLatestRelease() async {
    final uri = Uri.parse(latestReleaseEndpoint);
    http.StreamedResponse response;
    try {
      response = await _sendFollowingTrustedRedirects(
        uri,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Viewdex-Updater',
        },
        timeout: requestTimeout,
      );
    } on UpdateException {
      rethrow;
    } on TimeoutException {
      throw const UpdateException(
        UpdateErrorKind.network,
        'Update check timed out. Please try again.',
      );
    } on SocketException {
      throw const UpdateException(
        UpdateErrorKind.network,
        'No internet connection. Please check your network.',
      );
    } on http.ClientException catch (e) {
      throw UpdateException(
        UpdateErrorKind.network,
        'Could not reach GitHub: ${e.message}',
      );
    }

    if (response.statusCode == 404) {
      await response.stream.drain<void>();
      throw const UpdateException(
        UpdateErrorKind.noReleases,
        'No published releases found yet.',
      );
    }
    if (response.statusCode == 403 || response.statusCode == 429) {
      await response.stream.drain<void>();
      throw const UpdateException(
        UpdateErrorKind.rateLimit,
        'GitHub rate limit reached. Please try again later.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw UpdateException(
        UpdateErrorKind.invalidResponse,
        'Failed to check for updates (HTTP ${response.statusCode}).',
      );
    }

    final body = await _readStreamAsUtf8(
      response.stream,
      maxBytes: maxReleaseJsonBytes,
      timeout: requestTimeout,
    );
    final decoded = _tryDecodeJsonObject(body);
    if (decoded == null) {
      throw const UpdateException(
        UpdateErrorKind.invalidResponse,
        'Received invalid release data from GitHub.',
      );
    }

    final release = UpdateRelease.tryFromGitHubJson(decoded);
    if (release == null) {
      throw const UpdateException(
        UpdateErrorKind.invalidResponse,
        'Latest release tag is not a valid version.',
      );
    }

    final checksumAsset = release.findChecksumAsset();
    if (checksumAsset == null) {
      throw const UpdateException(
        UpdateErrorKind.checksumMismatch,
        'Release is missing SHA256SUMS.txt integrity checksums.',
      );
    }

    final checksums = await _fetchChecksums(checksumAsset.downloadUrl);
    if (checksums.isEmpty) {
      throw const UpdateException(
        UpdateErrorKind.checksumMismatch,
        'Could not read valid checksums from SHA256SUMS.txt.',
      );
    }

    return release.withChecksums(checksums);
  }

  Future<String> _readStreamAsUtf8(
    Stream<List<int>> stream, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    final buffer = <int>[];
    try {
      await for (final chunk in stream.timeout(timeout)) {
        if (buffer.length + chunk.length > maxBytes) {
          throw const UpdateException(
            UpdateErrorKind.invalidResponse,
            'Server response exceeded maximum allowed size.',
          );
        }
        buffer.addAll(chunk);
      }
      return utf8.decode(buffer);
    } on TimeoutException {
      throw const UpdateException(
        UpdateErrorKind.network,
        'Request timed out while reading response.',
      );
    } on FormatException {
      throw const UpdateException(
        UpdateErrorKind.invalidResponse,
        'Received malformed UTF-8 response from server.',
      );
    }
  }

  Map<String, dynamic>? _tryDecodeJsonObject(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, String>> _fetchChecksums(String url) async {
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || !isTrustedGitHubUrl(uri)) {
        throw const UpdateException(
          UpdateErrorKind.untrustedUrl,
          'Blocked checksum download from an untrusted URL.',
        );
      }

      final response = await _sendFollowingTrustedRedirects(
        uri,
        headers: const {'User-Agent': 'Viewdex-Updater'},
        timeout: requestTimeout,
      );

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.drain<void>();
        throw UpdateException(
          UpdateErrorKind.checksumMismatch,
          'Failed to fetch SHA256SUMS.txt (HTTP ${response.statusCode}).',
        );
      }
      final body = await _readStreamAsUtf8(
        response.stream,
        maxBytes: maxChecksumBytes,
        timeout: requestTimeout,
      );
      return parseSha256Sums(body);
    } on UpdateException {
      rethrow;
    } catch (e) {
      AppLogger.warning(
        'Could not fetch SHA256SUMS.txt',
        tag: 'Updater',
        error: e,
      );
      throw const UpdateException(
        UpdateErrorKind.checksumMismatch,
        'Could not verify release checksums.',
      );
    }
  }

  Future<http.StreamedResponse> _sendFollowingTrustedRedirects(
    Uri initialUri, {
    required Map<String, String> headers,
    Duration timeout = downloadTimeout,
  }) async {
    var currentUri = initialUri;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (!isTrustedGitHubUrl(currentUri)) {
        throw const UpdateException(
          UpdateErrorKind.untrustedUrl,
          'Blocked download from an untrusted URL.',
        );
      }

      final request = http.Request('GET', currentUri)
        ..followRedirects = false
        ..headers.addAll(headers);

      final response = await _client.send(request).timeout(timeout);
      final status = response.statusCode;

      if (status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308) {
        // Drain the redirect response body so sockets are released cleanly.
        await response.stream.drain<void>();
        final location = response.headers['location'];
        if (location == null || location.isEmpty) {
          throw const UpdateException(
            UpdateErrorKind.invalidResponse,
            'Redirect response did not include a target location.',
          );
        }
        currentUri = currentUri.resolve(location);
        continue;
      }

      return response;
    }

    throw const UpdateException(
      UpdateErrorKind.invalidResponse,
      'Too many redirects while contacting GitHub.',
    );
  }

  Future<Directory> _resolveUpdatesDirectory() async {
    final provider = _cacheDirProvider;
    final cacheDir =
        provider != null ? await provider() : await getTemporaryDirectory();
    final updatesDir = Directory(p.join(cacheDir.path, updatesDirName));
    if (!updatesDir.existsSync()) {
      await updatesDir.create(recursive: true);
    }
    return updatesDir;
  }

  /// Removes old downloaded APKs and leftover `.part` files inside `updates/`.
  Future<void> clearDownloadedApks({String? keepFileName}) async {
    try {
      final updatesDir = await _resolveUpdatesDirectory();
      await for (final entity in updatesDir.list(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (keepFileName != null && name == keepFileName) continue;
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Downloads [asset] into `<cacheDir>/updates/<safeName>`, verifies SHA-256
  /// (required / fail-closed), and returns the completed local [File].
  Future<File> downloadApk(
    UpdateAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    DownloadCancelToken? cancelToken,
    void Function()? onVerifying,
  }) async {
    final uri = Uri.tryParse(asset.downloadUrl);
    if (uri == null || !isTrustedGitHubUrl(uri)) {
      throw const UpdateException(
        UpdateErrorKind.untrustedUrl,
        'Blocked download from an untrusted URL.',
      );
    }

    final expectedSha = asset.sha256?.trim().toLowerCase();
    if (expectedSha == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha)) {
      throw const UpdateException(
        UpdateErrorKind.checksumMismatch,
        'Missing valid SHA-256 checksum for this APK. Download blocked for safety.',
      );
    }

    final Directory updatesDir;
    try {
      updatesDir = await _resolveUpdatesDirectory();
    } catch (e) {
      throw UpdateException(
        UpdateErrorKind.storage,
        'Could not access update cache directory: $e',
      );
    }

    final safeName = sanitizeApkFileName(asset.name);
    final finalFile = File(p.join(updatesDir.path, safeName));
    final partFile = File('${finalFile.path}.part');

    http.StreamedResponse response;
    try {
      response = await _sendFollowingTrustedRedirects(
        uri,
        headers: const {
          'Accept': 'application/octet-stream',
          'User-Agent': 'Viewdex-Updater',
        },
      );
    } on UpdateException {
      rethrow;
    } on TimeoutException {
      throw const UpdateException(
        UpdateErrorKind.network,
        'Download timed out. Please try again.',
      );
    } on SocketException {
      throw const UpdateException(
        UpdateErrorKind.network,
        'Network error while downloading update.',
      );
    } on http.ClientException catch (e) {
      throw UpdateException(
        UpdateErrorKind.network,
        'Download failed: ${e.message}',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw UpdateException(
        UpdateErrorKind.invalidResponse,
        'Failed to download update (HTTP ${response.statusCode}).',
      );
    }

    final totalBytes =
        response.contentLength != null && response.contentLength! > 0
            ? response.contentLength!
            : asset.sizeBytes;
    if (totalBytes > maxApkSizeBytes) {
      await response.stream.drain<void>();
      throw const UpdateException(
        UpdateErrorKind.invalidResponse,
        'Update file exceeds the maximum allowed size.',
      );
    }

    await clearDownloadedApks();

    var receivedBytes = 0;
    IOSink? fileSink;
    final digestSink = _DigestSink();
    final hashSink = sha256.startChunkedConversion(digestSink);

    try {
      fileSink = partFile.openWrite();

      await for (final chunk in response.stream.timeout(downloadTimeout)) {
        if (cancelToken?.isCancelled ?? false) {
          throw const UpdateException(
            UpdateErrorKind.cancelled,
            'Download cancelled.',
          );
        }
        receivedBytes += chunk.length;
        if (receivedBytes > maxApkSizeBytes) {
          throw const UpdateException(
            UpdateErrorKind.invalidResponse,
            'Update file exceeded the maximum allowed size.',
          );
        }
        fileSink.add(chunk);
        hashSink.add(chunk);
        onProgress(receivedBytes, totalBytes);
      }

      await fileSink.flush();
      await fileSink.close();
      fileSink = null;
      hashSink.close();

      if (receivedBytes <= 0) {
        throw const UpdateException(
          UpdateErrorKind.invalidResponse,
          'Downloaded file is empty.',
        );
      }

      onVerifying?.call();
      final actualSha = digestSink.value?.toString().toLowerCase();
      if (actualSha != expectedSha) {
        throw const UpdateException(
          UpdateErrorKind.checksumMismatch,
          'Checksum verification failed. The download may be corrupted.',
        );
      }

      if (finalFile.existsSync()) {
        await finalFile.delete();
      }
      return await partFile.rename(finalFile.path);
    } on UpdateException {
      await _cleanupPartFile(fileSink, partFile);
      rethrow;
    } on TimeoutException {
      await _cleanupPartFile(fileSink, partFile);
      throw const UpdateException(
        UpdateErrorKind.network,
        'Download stalled and timed out. Please retry.',
      );
    } on FileSystemException catch (e) {
      await _cleanupPartFile(fileSink, partFile);
      throw UpdateException(
        UpdateErrorKind.storage,
        'Could not save update file: ${e.message}',
      );
    } catch (e) {
      await _cleanupPartFile(fileSink, partFile);
      throw UpdateException(
        UpdateErrorKind.network,
        'Download interrupted: $e',
      );
    }
  }

  Future<void> _cleanupPartFile(IOSink? sink, File partFile) async {
    try {
      await sink?.close();
    } catch (_) {}
    try {
      if (partFile.existsSync()) {
        await partFile.delete();
      }
    } catch (_) {}
  }

  void dispose() {
    _client.close();
  }
}
