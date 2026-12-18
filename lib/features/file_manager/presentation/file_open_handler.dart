import 'dart:io';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../app/router.dart';
import '../../../core/file_detection/file_type_detector.dart';
import '../domain/universal_file.dart';

class FileOpenHandler {
  const FileOpenHandler._();

  /// Opens a file from a string file path (e.g. from external intent, CLI args, or recents).
  static void openFilePath(
    BuildContext context,
    String rawPath, {
    String? mimeType,
  }) {
    final path = _normalizePath(rawPath);
    final file = File(path);
    final exists = file.existsSync();

    if (!exists) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not access file: ${p.basename(path)}'),
          ),
        );
      }
      return;
    }

    final detector = DefaultFileTypeDetector();
    final inspection = detector.inspectFile(path, mimeType: mimeType);
    final name = p.basename(path);
    final size = file.statSync().size;

    final uFile = UniversalFile(
      name: name,
      path: path,
      extension: inspection.extension.isNotEmpty ? inspection.extension : null,
      mimeType: mimeType,
      size: size,
      fileType: inspection.fileType,
      isDirectory: false,
    );
    openFile(context, uFile);
  }

  static void openFile(BuildContext context, UniversalFile file) {
    if (file.fileType == FileType.folder) {
      return;
    }

    final normalizedPath = _normalizePath(file.path);

    // Record in recent files
    SharedPreferences.getInstance().then((prefs) {
      final list = prefs.getStringList('recent_files') ?? [];
      final updated = [
        normalizedPath,
        ...list.where((entry) => entry != normalizedPath),
      ];
      if (updated.length > 50) updated.removeLast();
      prefs.setStringList('recent_files', updated);
    }).catchError((_) {});

    var ext =
        (file.extension?.toLowerCase() ?? _extractExtension(file.name)).trim();
    var resolvedType = file.fileType;

    // Re-inspect header bytes when the type is unknown, generic document, or lacks extension
    if (ext.isEmpty ||
        ext == 'doc' ||
        ext == 'tmp' ||
        ext == 'bin' ||
        resolvedType == FileType.unknown ||
        resolvedType == FileType.document) {
      final inspected = DefaultFileTypeDetector().inspectFile(
        normalizedPath,
        mimeType: file.mimeType,
      );
      if (inspected.fileType != FileType.unknown) {
        resolvedType = inspected.fileType;
      }
      if (inspected.extension.isNotEmpty) {
        ext = inspected.extension;
      }
    }

    // In-app PDF Viewer
    if (ext == 'pdf' || resolvedType == FileType.pdf) {
      AppRouter.router.push('/viewer/pdf', extra: normalizedPath);
      return;
    }

    // In-app Word / RTF / legacy DOC Document Viewer
    if (ext == 'docx' ||
        ext == 'doc' ||
        ext == 'rtf' ||
        resolvedType == FileType.document) {
      if (ext == 'odt') {
        _openWithExternalFallback(context, normalizedPath, ext);
        return;
      }
      AppRouter.router.push('/viewer/docx', extra: normalizedPath);
      return;
    }

    // In-app XLSX / XLS / CSV Spreadsheet Viewer
    if (ext == 'xlsx' ||
        ext == 'xls' ||
        ext == 'csv' ||
        resolvedType == FileType.spreadsheet) {
      AppRouter.router.push('/viewer/xlsx', extra: normalizedPath);
      return;
    }

    // In-app PPTX / PPT PowerPoint Presentation Viewer
    if (ext == 'pptx' ||
        ext == 'ppt' ||
        resolvedType == FileType.presentation) {
      AppRouter.router.push('/viewer/pptx', extra: normalizedPath);
      return;
    }

    if (resolvedType == FileType.unknown) {
      _openWithExternalFallback(context, normalizedPath, ext);
      return;
    }

    final route = AppRouter.viewerRouteForFileType(
      resolvedType,
      extension: ext,
    );

    if (resolvedType == FileType.video) {
      AppRouter.router.push(route, extra: {'path': normalizedPath, 'isAudio': false});
    } else {
      AppRouter.router.push(route, extra: normalizedPath);
    }
  }

  static void _openWithExternalFallback(
    BuildContext context,
    String path,
    String ext,
  ) {
    OpenFilex.open(path).then((result) {
      if (result.type != ResultType.done && context.mounted) {
        final label = ext.isNotEmpty ? '.$ext' : 'this';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'No viewer available for $label file (${result.message}).',
            ),
          ),
        );
      }
    });
  }

  static String _normalizePath(String rawPath) {
    if (rawPath.startsWith('file://')) {
      final parsed = Uri.tryParse(rawPath);
      if (parsed != null && parsed.scheme == 'file') {
        try {
          return parsed.toFilePath();
        } catch (_) {
          return parsed.path;
        }
      }
    }
    return rawPath;
  }

  /// Extracts extension from filename when [UniversalFile.extension] is null.
  static String _extractExtension(String name) {
    final dotIndex = name.lastIndexOf('.');
    if (dotIndex > 0 && dotIndex < name.length - 1) {
      return name.substring(dotIndex + 1).toLowerCase();
    }
    return '';
  }
}
