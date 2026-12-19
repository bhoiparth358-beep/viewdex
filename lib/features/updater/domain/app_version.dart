/// Parsed semantic version supporting optional `v` prefix, prerelease labels,
/// and build numbers (e.g., `v1.2.3`, `1.2.3+4`, `1.2.3-beta.1+5`).
class AppVersion implements Comparable<AppVersion> {
  final int major;
  final int minor;
  final int patch;
  final String? preRelease;
  final int? buildNumber;

  const AppVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.preRelease,
    this.buildNumber,
  });

  static final RegExp _pattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?(?:\+(\d+))?$',
  );

  static AppVersion? tryParse(String raw) {
    final trimmed = raw.trim();
    final match = _pattern.firstMatch(trimmed);
    if (match == null) return null;

    final major = int.tryParse(match.group(1) ?? '');
    final minor = int.tryParse(match.group(2) ?? '');
    final patch = int.tryParse(match.group(3) ?? '0');
    if (major == null || minor == null || patch == null) return null;

    final preRelease = match.group(4);
    final buildStr = match.group(5);
    final buildNumber = buildStr != null ? int.tryParse(buildStr) : null;

    return AppVersion(
      major: major,
      minor: minor,
      patch: patch,
      preRelease: (preRelease != null && preRelease.isNotEmpty)
          ? preRelease
          : null,
      buildNumber: buildNumber,
    );
  }

  factory AppVersion.parse(String raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Invalid semantic version: "$raw"');
    }
    return parsed;
  }

  String get displayName => preRelease != null
      ? '$major.$minor.$patch-$preRelease'
      : '$major.$minor.$patch';

  String get fullDisplayName =>
      buildNumber != null ? '$displayName+$buildNumber' : displayName;

  bool isNewerThan(AppVersion other) => compareTo(other) > 0;

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    // A stable release has higher precedence than a pre-release.
    if (preRelease == null && other.preRelease != null) return 1;
    if (preRelease != null && other.preRelease == null) return -1;
    if (preRelease != null && other.preRelease != null) {
      final preCmp = _comparePreRelease(preRelease!, other.preRelease!);
      if (preCmp != 0) return preCmp;
    }

    // Only compare build numbers when both versions provide one.
    if (buildNumber != null && other.buildNumber != null) {
      return buildNumber!.compareTo(other.buildNumber!);
    }

    return 0;
  }

  static int _comparePreRelease(String a, String b) {
    final aParts = a.split('.');
    final bParts = b.split('.');
    final minLen = aParts.length < bParts.length ? aParts.length : bParts.length;

    for (var i = 0; i < minLen; i++) {
      final aPart = aParts[i];
      final bPart = bParts[i];
      if (aPart == bPart) continue;

      final aNum = int.tryParse(aPart);
      final bNum = int.tryParse(bPart);

      if (aNum != null && bNum != null) {
        return aNum.compareTo(bNum);
      }
      if (aNum != null && bNum == null) return -1;
      if (aNum == null && bNum != null) return 1;
      return aPart.compareTo(bPart);
    }

    return aParts.length.compareTo(bParts.length);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppVersion &&
        other.major == major &&
        other.minor == minor &&
        other.patch == patch &&
        other.preRelease == preRelease &&
        other.buildNumber == buildNumber;
  }

  @override
  int get hashCode =>
      Object.hash(major, minor, patch, preRelease, buildNumber);

  @override
  String toString() => fullDisplayName;
}
