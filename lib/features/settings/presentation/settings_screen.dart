import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import '../../../app/app.dart';
import '../../updater/presentation/update_dialog.dart';
import '../../updater/providers/updater_providers.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  int _cacheSizeBytes = 0;
  bool _isCalculating = true;

  @override
  void initState() {
    super.initState();
    _calculateCacheSize();
  }

  Future<void> _calculateCacheSize() async {
    try {
      final tempDir = await getTemporaryDirectory();
      int totalSize = 0;
      if (tempDir.existsSync()) {
        await for (final file in tempDir.list(recursive: true, followLinks: false)) {
          if (file is File) {
            totalSize += await file.length();
          }
        }
      }
      if (mounted) {
        setState(() {
          _cacheSizeBytes = totalSize;
          _isCalculating = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isCalculating = false;
        });
      }
    }
  }

  Future<void> _clearCache() async {
    try {
      final tempDir = await getTemporaryDirectory();
      if (tempDir.existsSync()) {
        await for (final file in tempDir.list(followLinks: false)) {
          try {
            await file.delete(recursive: true);
          } catch (_) {}
        }
      }
      await _calculateCacheSize();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cache cleared successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to clear cache: $e')),
        );
      }
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    final updateState = ref.watch(updaterProvider);
    final updateNotifier = ref.read(updaterProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          _buildSectionHeader(context, 'Theme'),
          RadioListTile<ThemeMode>(
            title: const Text('System'),
            value: ThemeMode.system,
            groupValue: themeMode,
            onChanged: (mode) {
              if (mode != null) {
                ref.read(themeModeProvider.notifier).setThemeMode(mode);
              }
            },
          ),
          RadioListTile<ThemeMode>(
            title: const Text('Light'),
            value: ThemeMode.light,
            groupValue: themeMode,
            onChanged: (mode) {
              if (mode != null) {
                ref.read(themeModeProvider.notifier).setThemeMode(mode);
              }
            },
          ),
          RadioListTile<ThemeMode>(
            title: const Text('Dark'),
            value: ThemeMode.dark,
            groupValue: themeMode,
            onChanged: (mode) {
              if (mode != null) {
                ref.read(themeModeProvider.notifier).setThemeMode(mode);
              }
            },
          ),
          const Divider(),
          _buildSectionHeader(context, 'Storage & Cache'),
          ListTile(
            leading: const Icon(Icons.cleaning_services),
            title: const Text('Clear Temporary Cache'),
            subtitle: Text(_isCalculating
                ? 'Calculating...'
                : '${_formatSize(_cacheSizeBytes)} used'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: _cacheSizeBytes > 0
                  ? () {
                      showDialog(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Clear Cache'),
                          content: const Text(
                              'Are you sure you want to clear temporary viewer previews and cached files?'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () {
                                Navigator.pop(ctx);
                                _clearCache();
                              },
                              child: const Text('Clear'),
                            ),
                          ],
                        ),
                      );
                    }
                  : null,
            ),
          ),
          const Divider(),
          _buildSectionHeader(context, 'Updates'),
          ListTile(
            leading: const Icon(Icons.system_update_rounded),
            title: const Text('Check for Updates'),
            subtitle: Text(_buildUpdateSubtitle(updateState)),
            trailing: updateState.status == UpdateStatus.checking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : (updateState.hasUpdate
                    ? const Icon(Icons.download_for_offline_rounded)
                    : const Icon(Icons.refresh)),
            onTap: () => _handleCheckForUpdates(updateState, updateNotifier),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew_rounded),
            title: const Text('Auto-check for updates'),
            subtitle: const Text('Check silently once a day on startup'),
            value: updateState.autoCheckEnabled,
            onChanged: (enabled) => updateNotifier.setAutoCheckEnabled(enabled),
          ),
          const Divider(),
          _buildSectionHeader(context, 'About'),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Viewdex'),
            subtitle: Text(
              updateState.currentVersion != null
                  ? 'Universal File Viewer • Version ${updateState.currentVersion!.displayName}'
                  : 'Universal File Viewer',
            ),
          ),
        ],
      ),
    );
  }

  String _buildUpdateSubtitle(UpdateState state) {
    switch (state.status) {
      case UpdateStatus.checking:
        return 'Checking GitHub Releases...';
      case UpdateStatus.upToDate:
        return 'You are on the latest version';
      case UpdateStatus.available:
        return 'Update ${state.availableRelease?.tagName ?? ''} available — tap to download';
      case UpdateStatus.downloading:
        final pct = state.downloadProgress != null
            ? ' (${(state.downloadProgress! * 100).toStringAsFixed(0)}%)'
            : '';
        return 'Downloading update$pct...';
      case UpdateStatus.verifying:
        return 'Verifying update integrity...';
      case UpdateStatus.readyToInstall:
        return 'Update downloaded — tap to install';
      case UpdateStatus.permissionRequired:
        return 'Permission required to install update';
      case UpdateStatus.error:
        return state.errorMessage ?? 'Could not check for updates';
      case UpdateStatus.idle:
        if (state.lastCheckedAt != null) {
          return 'Tap to check • Last checked ${_formatRelativeTime(state.lastCheckedAt!)}';
        }
        return 'Check GitHub Releases for a newer version';
    }
  }

  String _formatRelativeTime(DateTime timestamp) {
    final diff = DateTime.now().difference(timestamp);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  Future<void> _handleCheckForUpdates(
    UpdateState currentState,
    UpdaterNotifier notifier,
  ) async {
    if (currentState.hasUpdate) {
      if (mounted) {
        await UpdateDialog.show(context);
      }
      return;
    }

    await notifier.checkForUpdates(manual: true);
    if (!mounted) return;

    final updated = ref.read(updaterProvider);
    if (updated.hasUpdate) {
      await UpdateDialog.show(context);
    } else if (updated.status == UpdateStatus.upToDate) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Viewdex is up to date.')),
      );
    } else if (updated.status == UpdateStatus.error &&
        updated.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(updated.errorMessage!)),
      );
    }
  }

  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }
}
