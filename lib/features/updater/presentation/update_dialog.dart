import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/updater_providers.dart';

class UpdateDialog extends ConsumerWidget {
  const UpdateDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const UpdateDialog(),
    );
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(updaterProvider);
    final notifier = ref.read(updaterProvider.notifier);
    final theme = Theme.of(context);
    final release = state.availableRelease;
    final asset = state.selectedAsset;

    final isBusy = state.status == UpdateStatus.downloading ||
        state.status == UpdateStatus.verifying;

    return PopScope(
      canPop: !isBusy,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.system_update_rounded,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                release != null
                    ? 'Update Available (${release.tagName})'
                    : 'App Update',
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (state.currentVersion != null && release != null)
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          'v${state.currentVersion!.displayName} → ${release.tagName}',
                        ),
                      ),
                      if (asset != null)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            asset.abiLabel != null
                                ? '${asset.abiLabel} • ${formatBytes(asset.sizeBytes)}'
                                : formatBytes(asset.sizeBytes),
                          ),
                        ),
                    ],
                  ),
                const SizedBox(height: 12),
                if (release != null && release.releaseNotes.isNotEmpty) ...[
                  Text(
                    "What's New",
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      release.releaseNotes,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (state.status == UpdateStatus.downloading) ...[
                  LinearProgressIndicator(value: state.downloadProgress),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        state.totalBytes > 0
                            ? '${formatBytes(state.receivedBytes)} / ${formatBytes(state.totalBytes)}'
                            : formatBytes(state.receivedBytes),
                        style: theme.textTheme.bodySmall,
                      ),
                      if (state.downloadProgress != null)
                        Text(
                          '${(state.downloadProgress! * 100).toStringAsFixed(0)}%',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                    ],
                  ),
                ],
                if (state.status == UpdateStatus.verifying) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  Text(
                    'Verifying downloaded APK integrity (SHA-256)...',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (state.status == UpdateStatus.permissionRequired) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Allow "Install unknown apps" for Viewdex, then tap Install to finish updating.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
                if (state.status == UpdateStatus.readyToInstall) ...[
                  Text(
                    'Update downloaded and ready to install.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (state.status == UpdateStatus.error &&
                    state.errorMessage != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      state.errorMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: _buildActions(context, state, notifier),
      ),
    );
  }

  List<Widget> _buildActions(
    BuildContext context,
    UpdateState state,
    UpdaterNotifier notifier,
  ) {
    switch (state.status) {
      case UpdateStatus.downloading:
        return [
          TextButton(
            onPressed: notifier.cancelDownload,
            child: const Text('Cancel'),
          ),
        ];

      case UpdateStatus.verifying:
        return const [
          TextButton(
            onPressed: null,
            child: Text('Verifying...'),
          ),
        ];

      case UpdateStatus.permissionRequired:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          OutlinedButton(
            onPressed: notifier.openPermissionSettings,
            child: const Text('Open Settings'),
          ),
          FilledButton(
            onPressed: notifier.installDownloadedApk,
            child: const Text('Install'),
          ),
        ];

      case UpdateStatus.readyToInstall:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: notifier.installDownloadedApk,
            child: const Text('Install Now'),
          ),
        ];

      case UpdateStatus.error:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (state.selectedAsset != null)
            FilledButton(
              onPressed: state.downloadedFilePath != null
                  ? notifier.installDownloadedApk
                  : notifier.downloadUpdate,
              child: const Text('Retry'),
            )
          else
            FilledButton(
              onPressed: () => notifier.checkForUpdates(manual: true),
              child: const Text('Retry'),
            ),
        ];

      case UpdateStatus.available:
      default:
        return [
          TextButton(
            onPressed: () async {
              await notifier.skipCurrentUpdate();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Skip'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: notifier.downloadUpdate,
            child: const Text('Update Now'),
          ),
        ];
    }
  }
}
