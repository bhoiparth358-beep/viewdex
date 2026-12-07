import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../features/file_manager/domain/universal_file.dart';

class FileInspectionResult {
  final FileType fileType;
  final String extension;

  const FileInspectionResult({
    required this.fileType,
    required this.extension,
  });
}

abstract class FileTypeDetector {
  FileType detectType(String path, {String? mimeType});
}

class DefaultFileTypeDetector implements FileTypeDetector {
  static const Map<String, FileType> _extensionMap = {
    // PDF
    'pdf': FileType.pdf,

    // Archives
    'zip': FileType.archive,
    '7z': FileType.archive,
    'rar': FileType.archive,
    'tar': FileType.archive,
    'gz': FileType.archive,
    'tgz': FileType.archive,
    'bz2': FileType.archive,
    'xz': FileType.archive,

    // Documents
    'doc': FileType.document,
    'docx': FileType.document,
    'rtf': FileType.document,
    'odt': FileType.document,

    // Spreadsheets
    'xls': FileType.spreadsheet,
    'xlsx': FileType.spreadsheet,
    'ods': FileType.spreadsheet,
    'csv': FileType.spreadsheet,

    // Presentations
    'ppt': FileType.presentation,
    'pptx': FileType.presentation,
    'odp': FileType.presentation,

    // Images
    'jpg': FileType.image,
    'jpeg': FileType.image,
    'png': FileType.image,
    'gif': FileType.image,
    'bmp': FileType.image,
    'webp': FileType.image,
    'svg': FileType.image,
    'heic': FileType.image,
    'tiff': FileType.image,

    // Video
    'mp4': FileType.video,
    'avi': FileType.video,
    'mkv': FileType.video,
    'mov': FileType.video,
    'wmv': FileType.video,
    'flv': FileType.video,
    'webm': FileType.video,

    // Audio
    'mp3': FileType.audio,
    'wav': FileType.audio,
    'flac': FileType.audio,
    'm4a': FileType.audio,
    'aac': FileType.audio,
    'ogg': FileType.audio,

    // Text
    'txt': FileType.text,
    'md': FileType.text,
    'json': FileType.text,
    'xml': FileType.text,
    'html': FileType.text,
    'htm': FileType.text,
    'css': FileType.text,
    'dart': FileType.text,
    'yaml': FileType.text,
    'yml': FileType.text,
    'log': FileType.text,
  };

  @override
  FileType detectType(String path, {String? mimeType}) {
    final ext = extractExtension(path);
    if (ext.isNotEmpty && _extensionMap.containsKey(ext)) {
      return _extensionMap[ext]!;
    }

    if (mimeType != null && mimeType.trim().isNotEmpty) {
      final mimeTypeLower = mimeType.split(';').first.trim().toLowerCase();
      final byMime = _detectTypeFromMime(mimeTypeLower);
      if (byMime != null) return byMime;
    }

    return FileType.unknown;
  }

  /// Inspects extension, MIME type, and file header bytes (magic signatures)
  /// so files opened from external apps without extensions or with misleading
  /// extensions still route to the correct viewer.
  FileInspectionResult inspectFile(String path, {String? mimeType}) {
    final ext = extractExtension(path);
    final initialType = detectType(path, mimeType: mimeType);

    final shouldInspectHeader = ext.isEmpty ||
        ext == 'tmp' ||
        ext == 'bin' ||
        ext == 'dat' ||
        initialType == FileType.unknown ||
        initialType == FileType.document ||
        initialType == FileType.spreadsheet ||
        initialType == FileType.presentation ||
        initialType == FileType.archive;

    if (!shouldInspectHeader) {
      return FileInspectionResult(fileType: initialType, extension: ext);
    }

    final file = File(path);
    if (!file.existsSync()) {
      final fallbackExt =
          ext.isNotEmpty ? ext : (extensionFromMime(mimeType) ?? '');
      return FileInspectionResult(fileType: initialType, extension: fallbackExt);
    }

    try {
      final raf = file.openSync(mode: FileMode.read);
      try {
        final length = raf.lengthSync();
        final headSize = length < 16384 ? length : 16384;
        final headBytes = raf.readSync(headSize);

        // 1. PDF signature: %PDF-
        if (_startsWithAscii(headBytes, '%PDF-')) {
          return const FileInspectionResult(
            fileType: FileType.pdf,
            extension: 'pdf',
          );
        }

        // 2. RTF signature: {\rtf
        if (_startsWithAscii(headBytes, r'{\rtf')) {
          return const FileInspectionResult(
            fileType: FileType.document,
            extension: 'rtf',
          );
        }

        // 3. ZIP / OOXML container: PK\x03\x04 or PK\x05\x06 (empty zip)
        if (headBytes.length >= 4 &&
            headBytes[0] == 0x50 &&
            headBytes[1] == 0x4B &&
            ((headBytes[2] == 0x03 && headBytes[3] == 0x04) ||
                (headBytes[2] == 0x05 && headBytes[3] == 0x06))) {
          Uint8List? tailBytes;
          if (length > headSize) {
            final tailSize = length < 32768 ? length : 32768;
            raf.setPositionSync(length - tailSize);
            tailBytes = raf.readSync(tailSize);
          }
          final ooxml = _detectOoxmlFromSlices(headBytes, tailBytes);
          if (ooxml != null) return ooxml;

          if (ext == 'docx' || ext == 'xlsx' || ext == 'pptx') {
            return FileInspectionResult(fileType: initialType, extension: ext);
          }
          return const FileInspectionResult(
            fileType: FileType.archive,
            extension: 'zip',
          );
        }

        // 4. OLE2 Compound File (legacy .doc / .xls / .ppt)
        if (headBytes.length >= 8 &&
            headBytes[0] == 0xD0 &&
            headBytes[1] == 0xCF &&
            headBytes[2] == 0x11 &&
            headBytes[3] == 0xE0 &&
            headBytes[4] == 0xA1 &&
            headBytes[5] == 0xB1 &&
            headBytes[6] == 0x1A &&
            headBytes[7] == 0xE1) {
          if (ext == 'xls' || initialType == FileType.spreadsheet) {
            return const FileInspectionResult(
              fileType: FileType.spreadsheet,
              extension: 'xls',
            );
          }
          if (ext == 'ppt' || initialType == FileType.presentation) {
            return const FileInspectionResult(
              fileType: FileType.presentation,
              extension: 'ppt',
            );
          }
          return const FileInspectionResult(
            fileType: FileType.document,
            extension: 'doc',
          );
        }

        // 5. RAR / 7z / GZIP
        if (_startsWithAscii(headBytes, 'Rar!')) {
          return const FileInspectionResult(
            fileType: FileType.archive,
            extension: 'rar',
          );
        }
        if (headBytes.length >= 6 &&
            headBytes[0] == 0x37 &&
            headBytes[1] == 0x7A &&
            headBytes[2] == 0xBC &&
            headBytes[3] == 0xAF &&
            headBytes[4] == 0x27 &&
            headBytes[5] == 0x1C) {
          return const FileInspectionResult(
            fileType: FileType.archive,
            extension: '7z',
          );
        }
        if (headBytes.length >= 2 &&
            headBytes[0] == 0x1F &&
            headBytes[1] == 0x8B) {
          return const FileInspectionResult(
            fileType: FileType.archive,
            extension: 'gz',
          );
        }

        // 6. Common images
        if (headBytes.length >= 8 &&
            headBytes[0] == 0x89 &&
            headBytes[1] == 0x50 &&
            headBytes[2] == 0x4E &&
            headBytes[3] == 0x47) {
          return const FileInspectionResult(
            fileType: FileType.image,
            extension: 'png',
          );
        }
        if (headBytes.length >= 3 &&
            headBytes[0] == 0xFF &&
            headBytes[1] == 0xD8 &&
            headBytes[2] == 0xFF) {
          return const FileInspectionResult(
            fileType: FileType.image,
            extension: 'jpg',
          );
        }
        if (_startsWithAscii(headBytes, 'GIF8')) {
          return const FileInspectionResult(
            fileType: FileType.image,
            extension: 'gif',
          );
        }
        if (headBytes.length >= 12 &&
            _startsWithAscii(headBytes, 'RIFF') &&
            _containsAscii(headBytes.sublist(8, 12), 'WEBP')) {
          return const FileInspectionResult(
            fileType: FileType.image,
            extension: 'webp',
          );
        }

        // 7. HTML-disguised .doc or plain text fallback when type is still unknown
        if (initialType == FileType.unknown && _looksLikeUtf8Text(headBytes)) {
          final preview = utf8.decode(headBytes, allowMalformed: true).trimLeft();
          final lower = preview.toLowerCase();
          if (lower.startsWith('{') || lower.startsWith('[')) {
            return const FileInspectionResult(
              fileType: FileType.text,
              extension: 'json',
            );
          }
          if (lower.startsWith('<!doctype html') || lower.startsWith('<html')) {
            return const FileInspectionResult(
              fileType: FileType.text,
              extension: 'html',
            );
          }
          if (lower.startsWith('<?xml')) {
            return const FileInspectionResult(
              fileType: FileType.text,
              extension: 'xml',
            );
          }
          return const FileInspectionResult(
            fileType: FileType.text,
            extension: 'txt',
          );
        }
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      // Fall back to extension / MIME detection if header read fails
    }

    final effectiveExt =
        ext.isNotEmpty ? ext : (extensionFromMime(mimeType) ?? '');
    return FileInspectionResult(fileType: initialType, extension: effectiveExt);
  }

  static String extractExtension(String path) {
    final lastSlash = path.lastIndexOf(RegExp(r'[/\\]'));
    final fileName = lastSlash >= 0 ? path.substring(lastSlash + 1) : path;
    final lastDotIndex = fileName.lastIndexOf('.');
    if (lastDotIndex > 0 && lastDotIndex < fileName.length - 1) {
      return fileName.substring(lastDotIndex + 1).toLowerCase();
    }
    return '';
  }

  static String? extensionFromMime(String? mimeType) {
    if (mimeType == null) return null;
    final normalized = mimeType.split(';').first.trim().toLowerCase();
    return switch (normalized) {
      'application/pdf' ||
      'application/x-pdf' ||
      'application/acrobat' ||
      'application/vnd.pdf' => 'pdf',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ||
      'application/docx' => 'docx',
      'application/msword' ||
      'application/doc' ||
      'application/vnd.ms-word' ||
      'application/x-msword' => 'doc',
      'application/rtf' || 'text/rtf' => 'rtf',
      'application/vnd.oasis.opendocument.text' => 'odt',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' =>
        'xlsx',
      'application/vnd.ms-excel' => 'xls',
      'text/csv' ||
      'application/csv' ||
      'application/comma-separated-values' => 'csv',
      'application/vnd.openxmlformats-officedocument.presentationml.presentation' =>
        'pptx',
      'application/vnd.ms-powerpoint' => 'ppt',
      'application/zip' || 'application/x-zip-compressed' => 'zip',
      'application/x-7z-compressed' => '7z',
      'application/x-rar-compressed' ||
      'application/vnd.rar' ||
      'application/rar' => 'rar',
      'application/json' => 'json',
      'application/xml' || 'text/xml' => 'xml',
      'text/html' => 'html',
      'text/plain' => 'txt',
      _ => null,
    };
  }

  FileType? _detectTypeFromMime(String mimeTypeLower) {
    if (mimeTypeLower == 'application/pdf' ||
        mimeTypeLower == 'application/x-pdf' ||
        mimeTypeLower == 'application/acrobat' ||
        mimeTypeLower == 'application/vnd.pdf') {
      return FileType.pdf;
    }
    if (mimeTypeLower ==
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ||
        mimeTypeLower == 'application/msword' ||
        mimeTypeLower == 'application/doc' ||
        mimeTypeLower == 'application/docx' ||
        mimeTypeLower == 'application/vnd.ms-word' ||
        mimeTypeLower == 'application/x-msword' ||
        mimeTypeLower == 'application/rtf' ||
        mimeTypeLower == 'text/rtf' ||
        mimeTypeLower == 'application/vnd.oasis.opendocument.text') {
      return FileType.document;
    }
    if (mimeTypeLower ==
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' ||
        mimeTypeLower == 'application/vnd.ms-excel' ||
        mimeTypeLower == 'application/vnd.oasis.opendocument.spreadsheet' ||
        mimeTypeLower == 'text/csv' ||
        mimeTypeLower == 'application/csv' ||
        mimeTypeLower == 'application/comma-separated-values') {
      return FileType.spreadsheet;
    }
    if (mimeTypeLower ==
            'application/vnd.openxmlformats-officedocument.presentationml.presentation' ||
        mimeTypeLower == 'application/vnd.ms-powerpoint' ||
        mimeTypeLower == 'application/vnd.oasis.opendocument.presentation') {
      return FileType.presentation;
    }
    if (mimeTypeLower.startsWith('image/')) return FileType.image;
    if (mimeTypeLower.startsWith('video/')) return FileType.video;
    if (mimeTypeLower.startsWith('audio/')) return FileType.audio;
    if (mimeTypeLower == 'application/json' ||
        mimeTypeLower == 'application/xml' ||
        mimeTypeLower.startsWith('text/')) {
      return FileType.text;
    }
    if (mimeTypeLower.contains('zip') ||
        mimeTypeLower.contains('archive') ||
        mimeTypeLower.contains('rar') ||
        mimeTypeLower.contains('7z') ||
        mimeTypeLower.contains('tar') ||
        mimeTypeLower.contains('gzip')) {
      return FileType.archive;
    }
    return null;
  }

  FileInspectionResult? _detectOoxmlFromSlices(
    Uint8List headBytes,
    Uint8List? tailBytes,
  ) {
    bool containsEntry(String marker) =>
        _containsAscii(headBytes, marker) ||
        (tailBytes != null && _containsAscii(tailBytes, marker));

    if (containsEntry('word/document.xml') || containsEntry('word/styles.xml')) {
      return const FileInspectionResult(
        fileType: FileType.document,
        extension: 'docx',
      );
    }
    if (containsEntry('xl/workbook.xml') || containsEntry('xl/worksheets/')) {
      return const FileInspectionResult(
        fileType: FileType.spreadsheet,
        extension: 'xlsx',
      );
    }
    if (containsEntry('ppt/presentation.xml') || containsEntry('ppt/slides/')) {
      return const FileInspectionResult(
        fileType: FileType.presentation,
        extension: 'pptx',
      );
    }
    return null;
  }

  bool _startsWithAscii(Uint8List bytes, String prefix) {
    if (bytes.length < prefix.length) return false;
    for (int i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix.codeUnitAt(i)) return false;
    }
    return true;
  }

  bool _containsAscii(Uint8List haystack, String needle) {
    if (needle.isEmpty || haystack.length < needle.length) return false;
    final needleBytes = ascii.encode(needle);
    final limit = haystack.length - needleBytes.length;
    for (int i = 0; i <= limit; i++) {
      bool matched = true;
      for (int j = 0; j < needleBytes.length; j++) {
        if (haystack[i + j] != needleBytes[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return true;
    }
    return false;
  }

  bool _looksLikeUtf8Text(Uint8List bytes) {
    if (bytes.isEmpty) return true;
    int nonPrintable = 0;
    final sampleCount = bytes.length < 512 ? bytes.length : 512;
    for (int i = 0; i < sampleCount; i++) {
      final b = bytes[i];
      if (b == 0) return false;
      if (b < 0x09 || (b > 0x0D && b < 0x20)) {
        nonPrintable++;
      }
    }
    return nonPrintable <= (sampleCount * 0.05);
  }
}
