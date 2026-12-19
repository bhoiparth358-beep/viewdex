import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../features/file_manager/presentation/file_open_handler.dart';
import '../features/updater/presentation/update_dialog.dart';
import '../features/updater/providers/updater_providers.dart';
import 'router.dart';
import 'theme/app_theme.dart';

/// Manages and persists the application's [ThemeMode] using [SharedPreferences].
class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  static const String _themeKey = 'theme_mode';

  ThemeModeNotifier() : super(ThemeMode.system) {
    _loadTheme();
  }

  /// Loads the persisted theme mode from SharedPreferences.
  Future<void> _loadTheme() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedTheme = prefs.getString(_themeKey);
      if (savedTheme != null) {
        switch (savedTheme) {
          case 'light':
            state = ThemeMode.light;
            break;
          case 'dark':
            state = ThemeMode.dark;
            break;
          case 'system':
          default:
            state = ThemeMode.system;
            break;
        }
      }
    } catch (_) {
      // Gracefully fallback to ThemeMode.system on any read error
      state = ThemeMode.system;
    }
  }

  /// Updates the current theme mode and saves the preference to SharedPreferences.
  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      String value;
      switch (mode) {
        case ThemeMode.light:
          value = 'light';
          break;
        case ThemeMode.dark:
          value = 'dark';
          break;
        case ThemeMode.system:
          value = 'system';
          break;
      }
      await prefs.setString(_themeKey, value);
    } catch (_) {
      // Gracefully handle storage errors
    }
  }
}

/// Provider exposing the [ThemeModeNotifier] and current [ThemeMode].
final themeModeProvider =
    StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier();
});

class ViewdexApp extends ConsumerStatefulWidget {
  final String? initialFilePath;

  const ViewdexApp({super.key, this.initialFilePath});

  @override
  ConsumerState<ViewdexApp> createState() => _ViewdexAppState();
}

class _ViewdexAppState extends ConsumerState<ViewdexApp> {
  static const _fileChannel = MethodChannel('com.viewdex.app/file_open');

  String? _lastOpenedPath;
  DateTime? _lastOpenedAt;
  bool _updateDialogVisible = false;

  @override
  void initState() {
    super.initState();
    _fileChannel.setMethodCallHandler(_handleNativeFileMethod);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final cliPath = widget.initialFilePath;
      if (cliPath != null && cliPath.isNotEmpty) {
        _dispatchExternalFile(path: cliPath);
      }
      _checkInitialFile();
      ref.read(updaterProvider.notifier).autoCheckIfDue();
    });
  }

  Future<void> _checkInitialFile() async {
    try {
      final result = await _fileChannel.invokeMethod<dynamic>('getInitialFile');
      _handleNativePayload(result);
    } catch (_) {}
  }

  Future<dynamic> _handleNativeFileMethod(MethodCall call) async {
    if (call.method == 'onFileOpened') {
      _handleNativePayload(call.arguments);
    }
  }

  void _handleNativePayload(dynamic payload) {
    if (payload == null) return;
    if (payload is String && payload.isNotEmpty) {
      _dispatchExternalFile(path: payload);
      return;
    }
    if (payload is Map) {
      final path = payload['path'] as String?;
      final mimeType = payload['mimeType'] as String?;
      final error = payload['error'] as String?;
      if (path != null && path.isNotEmpty) {
        _dispatchExternalFile(path: path, mimeType: mimeType);
      } else if (error != null && error.isNotEmpty) {
        _showExternalErrorWhenReady(error);
      }
    }
  }

  void _dispatchExternalFile({
    required String path,
    String? mimeType,
    int attempt = 0,
  }) {
    if (!mounted) return;
    final context = AppRouter.rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      if (attempt < 20) {
        Future<void>.delayed(const Duration(milliseconds: 50), () {
          _dispatchExternalFile(
            path: path,
            mimeType: mimeType,
            attempt: attempt + 1,
          );
        });
      }
      return;
    }

    final now = DateTime.now();
    if (_lastOpenedPath == path &&
        _lastOpenedAt != null &&
        now.difference(_lastOpenedAt!) < const Duration(milliseconds: 800)) {
      return;
    }
    _lastOpenedPath = path;
    _lastOpenedAt = now;

    FileOpenHandler.openFilePath(context, path, mimeType: mimeType);
  }

  void _showExternalErrorWhenReady(String error, {int attempt = 0}) {
    if (!mounted) return;
    final context = AppRouter.rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      if (attempt < 20) {
        Future<void>.delayed(const Duration(milliseconds: 50), () {
          _showExternalErrorWhenReady(error, attempt: attempt + 1);
        });
      }
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not open file: $error')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);

    ref.listen<UpdateState>(updaterProvider, (previous, next) {
      if (next.promptPending && next.hasUpdate && !_updateDialogVisible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _updateDialogVisible) return;
          ref.read(updaterProvider.notifier).consumePrompt();
          _showUpdateDialogWhenReady();
        });
      }
    });

    return MaterialApp.router(
      title: 'Viewdex',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: AppRouter.router,
    );
  }

  void _showUpdateDialogWhenReady({int attempt = 0}) {
    if (!mounted || _updateDialogVisible) return;
    final context = AppRouter.rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      if (attempt < 20) {
        Future<void>.delayed(const Duration(milliseconds: 100), () {
          _showUpdateDialogWhenReady(attempt: attempt + 1);
        });
      }
      return;
    }

    _updateDialogVisible = true;
    UpdateDialog.show(context).whenComplete(() {
      _updateDialogVisible = false;
    });
  }
}
