import 'app_version.dart';

/// Represents a downloadable file attached to a GitHub Release.
class UpdateAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;
  final String contentType;
  final String? sha256;

  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.contentType,
    this.sha256,
  });

  bool get isApk => name.toLowerCase().endsWith('.apk');

  /// Infers ABI label from common split APK naming conventions.
  String? get abiLabel {
    final lower = name.toLowerCase();
    if (lower.contains('arm64-v8a')) return 'arm64-v8a';
    if (lower.contains('armeabi-v7a')) return 'armeabi-v7a';
    if (lower.contains('x86_64')) return 'x86_64';
    if (lower.contains('universal')) return 'universal';
    return null;
  }

  UpdateAsset copyWith({String? sha256}) {
    return UpdateAsset(
      name: name,
      downloadUrl: downloadUrl,
      sizeBytes: sizeBytes,
      contentType: contentType,
      sha256: sha256 ?? this.sha256,
    );
  }

  factory UpdateAsset.fromJson(Map<String, dynamic> json) {
    return UpdateAsset(
      name: json['name'] as String? ?? '',
      downloadUrl: json['browser_download_url'] as String? ?? '',
      sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
      contentType: json['content_type'] as String? ?? '',
    );
  }
}

/// Represents a published GitHub Release for Viewdex.
class UpdateRelease {
  final String tagName;
  final AppVersion version;
  final String name;
  final String releaseNotes;
  final String htmlUrl;
  final DateTime? publishedAt;
  final bool isPrerelease;
  final List<UpdateAsset> assets;

  const UpdateRelease({
    required this.tagName,
    required this.version,
    required this.name,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.publishedAt,
    required this.isPrerelease,
    required this.assets,
  });

  /// Parses a GitHub Releases API JSON payload.
  /// Returns `null` if the tag is missing or not a valid semantic version.
  static UpdateRelease? tryFromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String? ?? '').trim();
    final version = AppVersion.tryParse(tagName);
    if (version == null) return null;

    final rawAssets = json['assets'];
    final assets = <UpdateAsset>[];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is Map<String, dynamic>) {
          final asset = UpdateAsset.fromJson(item);
          if (asset.name.isNotEmpty && asset.downloadUrl.isNotEmpty) {
            assets.add(asset);
          }
        }
      }
    }

    final publishedStr = json['published_at'] as String?;
    final publishedAt =
        publishedStr != null ? DateTime.tryParse(publishedStr) : null;

    final rawName = (json['name'] as String? ?? '').trim();
    final body = (json['body'] as String? ?? '').trim();

    return UpdateRelease(
      tagName: tagName,
      version: version,
      name: rawName.isNotEmpty ? rawName : tagName,
      releaseNotes: body,
      htmlUrl: (json['html_url'] as String? ?? '').trim(),
      publishedAt: publishedAt,
      isPrerelease: json['prerelease'] as bool? ?? false,
      assets: assets,
    );
  }

  /// Finds the optional `SHA256SUMS.txt` asset attached to this release.
  UpdateAsset? findChecksumAsset() {
    for (final asset in assets) {
      if (asset.name.toLowerCase() == 'sha256sums.txt') {
        return asset;
      }
    }
    return null;
  }

  /// Returns a copy of this release with SHA-256 checksums attached to matching assets.
  UpdateRelease withChecksums(Map<String, String> checksumsByFileName) {
    if (checksumsByFileName.isEmpty) return this;
    final lowerMap = <String, String>{
      for (final entry in checksumsByFileName.entries)
        entry.key.toLowerCase(): entry.value.toLowerCase(),
    };
    final updatedAssets = assets.map((asset) {
      final hash = lowerMap[asset.name.toLowerCase()];
      return hash != null ? asset.copyWith(sha256: hash) : asset;
    }).toList(growable: false);

    return UpdateRelease(
      tagName: tagName,
      version: version,
      name: name,
      releaseNotes: releaseNotes,
      htmlUrl: htmlUrl,
      publishedAt: publishedAt,
      isPrerelease: isPrerelease,
      assets: updatedAssets,
    );
  }

  /// Selects the smallest matching split APK for the device's supported ABIs,
  /// falling back to a universal APK when no ABI-specific split exists.
  UpdateAsset? selectBestApk(List<String> supportedAbis) {
    final apkAssets =
        assets.where((asset) => asset.isApk).toList(growable: false);
    if (apkAssets.isEmpty) return null;

    // Try device ABIs in priority order (first entry is preferred ABI).
    for (final abi in supportedAbis) {
      final normalizedAbi = abi.trim().toLowerCase();
      if (normalizedAbi.isEmpty) continue;
      for (final asset in apkAssets) {
        if (asset.name.toLowerCase().contains(normalizedAbi)) {
          return asset;
        }
      }
    }

    // Fallback: explicit universal APK.
    for (final asset in apkAssets) {
      final lower = asset.name.toLowerCase();
      if (lower.contains('universal') || lower == 'app-release.apk') {
        return asset;
      }
    }

    // Final fallback: avoid picking a known mismatched ABI if possible.
    final genericApks = apkAssets.where((asset) {
      final lower = asset.name.toLowerCase();
      return !lower.contains('arm64-v8a') &&
          !lower.contains('armeabi-v7a') &&
          !lower.contains('x86_64');
    }).toList(growable: false);

    return genericApks.isNotEmpty ? genericApks.first : null;
  }
}

/// Parses lines in standard `sha256sum` output format (`<64-hex>  <filename>`).
Map<String, String> parseSha256Sums(String content) {
  final result = <String, String>{};
  final linePattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$');
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final match = linePattern.firstMatch(line);
    if (match == null) continue;
    final hash = match.group(1)!.toLowerCase();
    final fileName = match.group(2)!.trim();
    if (fileName.isNotEmpty) {
      result[fileName] = hash;
    }
  }
  return result;
}
