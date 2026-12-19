import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logging/app_logger.dart';
import '../data/github_update_service.dart';
import '../data/update_preferences.dart';
import '../data/updater_platform_service.dart';
import '../domain/app_version.dart';
import '../domain/update_release.dart';

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  permissionRequired,
  error,
}

class UpdateState {
  final UpdateStatus status;
  final AppVersion? currentVersion;
  final UpdateRelease? availableRelease;
  final UpdateAsset? selectedAsset;
  final String? downloadedFilePath;
  final int receivedBytes;
  final int totalBytes;
  final String? errorMessage;
  final bool autoCheckEnabled;
  final DateTime? lastCheckedAt;
  final bool promptPending;

  const UpdateState({
    this.status = UpdateStatus.idle,
    this.currentVersion,
    this.availableRelease,
    this.selectedAsset,
    this.downloadedFilePath,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
    this.autoCheckEnabled = true,
    this.lastCheckedAt,
    this.promptPending = false,
  });

  double? get downloadProgress {
    if (totalBytes <= 0) return null;
    final ratio = receivedBytes / totalBytes;
    if (ratio < 0) return 0;
    if (ratio > 1) return 1;
    return ratio;
  }

  bool get hasUpdate =>
      availableRelease != null &&
      selectedAsset != null &&
      (status == UpdateStatus.available ||
          status == UpdateStatus.downloading ||
          status == UpdateStatus.verifying ||
          status == UpdateStatus.readyToInstall ||
          status == UpdateStatus.permissionRequired);

  UpdateState copyWith({
    UpdateStatus? status,
    AppVersion? currentVersion,
    UpdateRelease? availableRelease,
    bool clearAvailableRelease = false,
    UpdateAsset? selectedAsset,
    bool clearSelectedAsset = false,
    String? downloadedFilePath,
    bool clearDownloadedFilePath = false,
    int? receivedBytes,
    int? totalBytes,
    String? errorMessage,
    bool clearErrorMessage = false,
    bool? autoCheckEnabled,
    DateTime? lastCheckedAt,
    bool? promptPending,
  }) {
    return UpdateState(
      status: status ?? this.status,
      currentVersion: currentVersion ?? this.currentVersion,
      availableRelease: clearAvailableRelease
          ? null
          : (availableRelease ?? this.availableRelease),
      selectedAsset:
          clearSelectedAsset ? null : (selectedAsset ?? this.selectedAsset),
      downloadedFilePath: clearDownloadedFilePath
          ? null
          : (downloadedFilePath ?? this.downloadedFilePath),
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
      autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      promptPending: promptPending ?? this.promptPending,
    );
  }
}

class UpdaterNotifier extends StateNotifier<UpdateState> {
  final GitHubUpdateService _updateService;
  final UpdaterPlatformService _platformService;
  final UpdatePreferences _preferences;

  DownloadCancelToken? _cancelToken;
  Future<void>? _initFuture;
  bool _isChecking = false;

  UpdaterNotifier({
    required GitHubUpdateService updateService,
    required UpdaterPlatformService platformService,
    required UpdatePreferences preferences,
  })  : _updateService = updateService,
        _platformService = platformService,
        _preferences = preferences,
        super(const UpdateState()) {
    initialize();
  }

  Future<void> initialize() {
    return _initFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    final version = await _platformService.getInstalledVersion();
    final autoCheck = await _preferences.isAutoCheckEnabled();
    final lastChecked = await _preferences.getLastCheckedAt();

    if (!mounted) return;
    state = state.copyWith(
      currentVersion: version,
      autoCheckEnabled: autoCheck,
      lastCheckedAt: lastChecked,
    );
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    state = state.copyWith(autoCheckEnabled: enabled);
    await _preferences.setAutoCheckEnabled(enabled);
  }

  /// Runs a silent, throttled background update check (once per 24 hours).
  Future<void> autoCheckIfDue() async {
    if (!_platformService.isSupported) return;
    await initialize();
    final shouldRun = await _preferences.shouldRunAutoCheck();
    if (!shouldRun) return;
    await checkForUpdates(manual: false);
  }

  Future<void> checkForUpdates({bool manual = true}) async {
    if (_isChecking ||
        state.status == UpdateStatus.checking ||
        state.status == UpdateStatus.downloading ||
        state.status == UpdateStatus.verifying) {
      return;
    }
    _isChecking = true;

    try {
      await initialize();

      if (!_platformService.isSupported) {
        if (manual && mounted) {
          state = state.copyWith(
            status: UpdateStatus.error,
            errorMessage: 'In-app updates are currently supported on Android only.',
          );
        }
        return;
      }

      final currentVersion = state.currentVersion;
      if (currentVersion == null) {
        if (manual && mounted) {
          state = state.copyWith(
            status: UpdateStatus.error,
            errorMessage: 'Unable to determine the installed app version.',
          );
        }
        return;
      }

      if (mounted) {
        state = state.copyWith(
          status: UpdateStatus.checking,
          clearErrorMessage: true,
          promptPending: false,
        );
      }

      final release = await _updateService.fetchLatestRelease();
      final now = DateTime.now();
      await _preferences.setLastCheckedAt(now);

      if (!mounted) return;

      if (!release.version.isNewerThan(currentVersion)) {
        state = state.copyWith(
          status: UpdateStatus.upToDate,
          lastCheckedAt: now,
          clearAvailableRelease: true,
          clearSelectedAsset: true,
          clearDownloadedFilePath: true,
          clearErrorMessage: true,
          promptPending: false,
        );
        return;
      }

      if (!manual) {
        final skipped = await _preferences.getSkippedVersion();
        if (skipped == release.tagName) {
          state = state.copyWith(
            status: UpdateStatus.idle,
            lastCheckedAt: now,
            availableRelease: release,
            clearSelectedAsset: true,
            promptPending: false,
          );
          return;
        }
      }

      final abis = await _platformService.getSupportedAbis();
      final bestApk = release.selectBestApk(abis);
      if (bestApk == null) {
        if (manual) {
          state = state.copyWith(
            status: UpdateStatus.error,
            lastCheckedAt: now,
            errorMessage:
                'A new version (${release.tagName}) was found, but no compatible APK is attached.',
          );
        } else {
          state = state.copyWith(
            status: UpdateStatus.idle,
            lastCheckedAt: now,
          );
        }
        return;
      }

      if (bestApk.sha256 == null || bestApk.sha256!.isEmpty) {
        if (manual) {
          state = state.copyWith(
            status: UpdateStatus.error,
            lastCheckedAt: now,
            errorMessage:
                'Release ${release.tagName} is missing a SHA-256 checksum for ${bestApk.name}.',
          );
        } else {
          state = state.copyWith(
            status: UpdateStatus.idle,
            lastCheckedAt: now,
          );
        }
        return;
      }

      state = state.copyWith(
        status: UpdateStatus.available,
        lastCheckedAt: now,
        availableRelease: release,
        selectedAsset: bestApk,
        clearDownloadedFilePath: true,
        receivedBytes: 0,
        totalBytes: bestApk.sizeBytes,
        clearErrorMessage: true,
        promptPending: !manual,
      );
    } on UpdateException catch (e) {
      if (!mounted) return;
      if (manual) {
        state = state.copyWith(
          status: UpdateStatus.error,
          errorMessage: e.message,
        );
      } else {
        AppLogger.debug(
          'Background update check skipped: ${e.message}',
          tag: 'Updater',
        );
        state = state.copyWith(status: UpdateStatus.idle);
      }
    } catch (e) {
      if (!mounted) return;
      if (manual) {
        state = state.copyWith(
          status: UpdateStatus.error,
          errorMessage: 'Unexpected error while checking for updates.',
        );
      } else {
        AppLogger.warning(
          'Unexpected background update check error',
          tag: 'Updater',
          error: e,
        );
        state = state.copyWith(status: UpdateStatus.idle);
      }
    } finally {
      _isChecking = false;
    }
  }

  void consumePrompt() {
    if (state.promptPending) {
      state = state.copyWith(promptPending: false);
    }
  }

  Future<void> skipCurrentUpdate() async {
    final release = state.availableRelease;
    if (release != null) {
      await _preferences.setSkippedVersion(release.tagName);
    }
    if (!mounted) return;
    state = state.copyWith(
      status: UpdateStatus.idle,
      clearSelectedAsset: true,
      promptPending: false,
      clearErrorMessage: true,
    );
  }

  Future<void> downloadUpdate() async {
    final asset = state.selectedAsset;
    if (asset == null) return;
    if (state.status == UpdateStatus.downloading ||
        state.status == UpdateStatus.verifying) {
      return;
    }

    _cancelToken = DownloadCancelToken();
    state = state.copyWith(
      status: UpdateStatus.downloading,
      receivedBytes: 0,
      totalBytes: asset.sizeBytes,
      clearErrorMessage: true,
      clearDownloadedFilePath: true,
      promptPending: false,
    );

    var lastEmitTime = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      final apkFile = await _updateService.downloadApk(
        asset,
        cancelToken: _cancelToken,
        onProgress: (received, total) {
          if (!mounted) return;
          final now = DateTime.now();
          final isComplete = total > 0 && received >= total;
          if (!isComplete &&
              now.difference(lastEmitTime) < const Duration(milliseconds: 100)) {
            return;
          }
          lastEmitTime = now;
          state = state.copyWith(
            receivedBytes: received,
            totalBytes: total > 0 ? total : state.totalBytes,
          );
        },
        onVerifying: () {
          if (!mounted) return;
          state = state.copyWith(status: UpdateStatus.verifying);
        },
      );

      if (!mounted) return;
      state = state.copyWith(
        status: UpdateStatus.readyToInstall,
        downloadedFilePath: apkFile.path,
        clearErrorMessage: true,
      );

      await installDownloadedApk();
    } on UpdateException catch (e) {
      if (!mounted) return;
      if (e.kind == UpdateErrorKind.cancelled) {
        state = state.copyWith(
          status: UpdateStatus.available,
          receivedBytes: 0,
          clearErrorMessage: true,
        );
      } else {
        state = state.copyWith(
          status: UpdateStatus.error,
          errorMessage: e.message,
        );
      }
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(
        status: UpdateStatus.error,
        errorMessage: 'Download failed: $e',
      );
    } finally {
      _cancelToken = null;
    }
  }

  void cancelDownload() {
    _cancelToken?.cancel();
  }

  Future<void> installDownloadedApk() async {
    final path = state.downloadedFilePath;
    if (path == null || path.isEmpty) return;

    final canInstall = await _platformService.canInstallPackages();
    if (!canInstall) {
      if (!mounted) return;
      state = state.copyWith(
        status: UpdateStatus.permissionRequired,
        clearErrorMessage: true,
      );
      return;
    }

    try {
      await _platformService.installApk(path);
      if (!mounted) return;
      state = state.copyWith(
        status: UpdateStatus.readyToInstall,
        clearErrorMessage: true,
      );
    } on PlatformException catch (e) {
      if (!mounted) return;
      if (e.code == 'PERMISSION_REQUIRED') {
        state = state.copyWith(
          status: UpdateStatus.permissionRequired,
          clearErrorMessage: true,
        );
      } else {
        state = state.copyWith(
          status: UpdateStatus.error,
          errorMessage: e.message ?? 'Could not launch Android installer.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(
        status: UpdateStatus.error,
        errorMessage: 'Could not launch Android installer: $e',
      );
    }
  }

  Future<void> openPermissionSettings() async {
    await _platformService.openInstallPermissionSettings();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }
}

final updaterPlatformServiceProvider = Provider<UpdaterPlatformService>((ref) {
  return MethodChannelUpdaterPlatformService();
});

final updatePreferencesProvider = Provider<UpdatePreferences>((ref) {
  return UpdatePreferences();
});

final githubUpdateServiceProvider = Provider<GitHubUpdateService>((ref) {
  final service = GitHubUpdateService();
  ref.onDispose(service.dispose);
  return service;
});

final updaterProvider =
    StateNotifierProvider<UpdaterNotifier, UpdateState>((ref) {
  return UpdaterNotifier(
    updateService: ref.watch(githubUpdateServiceProvider),
    platformService: ref.watch(updaterPlatformServiceProvider),
    preferences: ref.watch(updatePreferencesProvider),
  );
});
