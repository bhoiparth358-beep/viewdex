import 'dart:io';
import 'package:flutter/services.dart';
import '../domain/app_version.dart';

/// Platform bridge wrapping the native `com.viewdex.app/updater` MethodChannel.
abstract class UpdaterPlatformService {
  bool get isSupported;
  Future<AppVersion?> getInstalledVersion();
  Future<List<String>> getSupportedAbis();
  Future<bool> canInstallPackages();
  Future<bool> openInstallPermissionSettings();
  Future<void> installApk(String filePath);
}

class MethodChannelUpdaterPlatformService implements UpdaterPlatformService {
  static const MethodChannel _channel = MethodChannel('com.viewdex.app/updater');

  @override
  bool get isSupported => Platform.isAndroid;

  @override
  Future<AppVersion?> getInstalledVersion() async {
    if (!isSupported) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getAppVersion');
      if (raw == null) return null;
      final name = raw['versionName'] as String?;
      final code = (raw['versionCode'] as num?)?.toInt();
      if (name == null || name.trim().isEmpty) return null;
      final versionStr = code != null ? '${name.trim()}+$code' : name.trim();
      return AppVersion.tryParse(versionStr);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<List<String>> getSupportedAbis() async {
    if (!isSupported) return const [];
    try {
      final raw = await _channel.invokeListMethod<String>('getSupportedAbis');
      return raw ?? const [];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<bool> canInstallPackages() async {
    if (!isSupported) return false;
    try {
      final allowed = await _channel.invokeMethod<bool>('canInstallPackages');
      return allowed ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> openInstallPermissionSettings() async {
    if (!isSupported) return false;
    try {
      final opened =
          await _channel.invokeMethod<bool>('openInstallPermissionSettings');
      return opened ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> installApk(String filePath) async {
    if (!isSupported) {
      throw UnsupportedError('In-app APK installation is only supported on Android.');
    }
    await _channel.invokeMethod<void>('installApk', {'path': filePath});
  }
}
