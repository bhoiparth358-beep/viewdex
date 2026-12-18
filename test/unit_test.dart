import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewdex/app/router.dart';
import 'package:viewdex/core/file_detection/file_type_detector.dart';
import 'package:viewdex/features/file_manager/domain/universal_file.dart';
import 'package:viewdex/features/office_viewer/presentation/docx_viewer_screen.dart';
import 'package:viewdex/core/errors/result.dart';

void main() {
  group('FileTypeDetector tests', () {
    final detector = DefaultFileTypeDetector();

    test('detects PDF files correctly', () {
      expect(detector.detectType('document.pdf'), FileType.pdf);
      expect(detector.detectType('my_file.PDF'), FileType.pdf);
    });

    test('detects Archive files correctly', () {
      expect(detector.detectType('data.zip'), FileType.archive);
      expect(detector.detectType('backup.tar'), FileType.archive);
      expect(detector.detectType('package.7z'), FileType.archive);
      expect(detector.detectType('archive.tar.gz'), FileType.archive);
    });

    test('detects Images correctly', () {
      expect(detector.detectType('photo.png'), FileType.image);
      expect(detector.detectType('picture.jpg'), FileType.image);
      expect(detector.detectType('graphic.webp'), FileType.image);
    });

    test('detects Videos and Audio correctly', () {
      expect(detector.detectType('movie.mp4'), FileType.video);
      expect(detector.detectType('track.mp3'), FileType.audio);
    });

    test('detects Text and Code correctly', () {
      expect(detector.detectType('main.dart'), FileType.text);
      expect(detector.detectType('config.json'), FileType.text);
      expect(detector.detectType('readme.md'), FileType.text);
    });

    test('detects Office documents correctly', () {
      expect(detector.detectType('doc.docx'), FileType.document);
      expect(detector.detectType('sheet.xlsx'), FileType.spreadsheet);
      expect(detector.detectType('slides.pptx'), FileType.presentation);
    });
  });

  group('Result<T> error handling tests', () {
    test('Success returns data and folds properly', () {
      const result = Success('success_data');
      expect(result.isSuccess, true);
      expect(result.isFailure, false);
      expect(result.data, 'success_data');

      final folded = result.fold(
        (data) => 'got $data',
        (error) => 'failed',
      );
      expect(folded, 'got success_data');
    });

    test('Failure returns error and folds properly', () {
      const result = Failure<String>(FileError('File missing'));
      expect(result.isSuccess, false);
      expect(result.isFailure, true);
      expect(result.error.message, 'File missing');

      final folded = result.fold(
        (data) => 'success',
        (error) => 'got error: ${error.message}',
      );
      expect(folded, 'got error: File missing');
    });
  });

  group('AppRouter viewer route tests', () {
    test('routes office documents to dedicated in-app viewers', () {
      expect(
        AppRouter.viewerRouteForFileType(FileType.document, extension: 'docx'),
        '/viewer/docx',
      );
      expect(
        AppRouter.viewerRouteForFileType(FileType.spreadsheet, extension: 'xlsx'),
        '/viewer/xlsx',
      );
      expect(
        AppRouter.viewerRouteForFileType(FileType.spreadsheet, extension: 'xls'),
        '/viewer/xlsx',
      );
      expect(
        AppRouter.viewerRouteForFileType(FileType.presentation, extension: 'pptx'),
        '/viewer/pptx',
      );
      expect(
        AppRouter.viewerRouteForFileType(FileType.presentation, extension: 'ppt'),
        '/viewer/pptx',
      );
    });
  });

  group('FileTypeDetector MIME & magic signature inspection tests', () {
    final detector = DefaultFileTypeDetector();

    test('detects Office and PDF MIME types when filename lacks extension', () {
      expect(
        detector.detectType('opened_file', mimeType: 'application/pdf'),
        FileType.pdf,
      );
      expect(
        detector.detectType(
          'document',
          mimeType:
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        ),
        FileType.document,
      );
      expect(
        detector.detectType('legacy', mimeType: 'application/msword'),
        FileType.document,
      );
      expect(
        detector.detectType(
          'sheet',
          mimeType:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        ),
        FileType.spreadsheet,
      );
      expect(
        detector.detectType(
          'slides',
          mimeType:
              'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        ),
        FileType.presentation,
      );
    });

    test('inspectFile identifies extensionless PDF, DOCX, and RTF by magic bytes', () {
      final tempDir = Directory.systemTemp.createTempSync('viewdex_detect_test_');
      try {
        // Extensionless PDF
        final pdfFile = File('${tempDir.path}${Platform.pathSeparator}whatsapp_doc');
        pdfFile.writeAsBytesSync(utf8.encode('%PDF-1.7\n%sample'));
        final pdfResult = detector.inspectFile(pdfFile.path);
        expect(pdfResult.fileType, FileType.pdf);
        expect(pdfResult.extension, 'pdf');

        // Extensionless DOCX (ZIP containing word/document.xml)
        final archive = Archive();
        final docXml = utf8.encode('<w:document><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p></w:body></w:document>');
        archive.addFile(ArchiveFile('word/document.xml', docXml.length, docXml));
        final docxBytes = ZipEncoder().encode(archive)!;
        final docxFile = File('${tempDir.path}${Platform.pathSeparator}attachment');
        docxFile.writeAsBytesSync(docxBytes);
        final docxResult = detector.inspectFile(docxFile.path);
        expect(docxResult.fileType, FileType.document);
        expect(docxResult.extension, 'docx');

        // .doc file that actually contains RTF
        final rtfFile = File('${tempDir.path}${Platform.pathSeparator}misnamed.doc');
        rtfFile.writeAsStringSync(r'{\rtf1\ansi{\b Hello RTF}\par Second line}');
        final rtfResult = detector.inspectFile(rtfFile.path);
        expect(rtfResult.fileType, FileType.document);
        expect(rtfResult.extension, 'rtf');
      } finally {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });
  });

  group('DocxViewerScreen multi-format document rendering', () {
    testWidgets('renders RTF document opened via DocxViewerScreen', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('viewdex_rtf_test_');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });

      final rtfFile = File('${tempDir.path}${Platform.pathSeparator}notes.rtf');
      rtfFile.writeAsStringSync(r'{\rtf1\ansi First RTF paragraph\par Second RTF line}');

      await tester.pumpWidget(
        MaterialApp(
          home: DocxViewerScreen(filePath: rtfFile.path),
        ),
      );

      for (int i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
      await tester.pumpAndSettle();

      expect(find.textContaining('First RTF paragraph'), findsOneWidget);
      expect(find.textContaining('Second RTF line'), findsOneWidget);
    });
  });
}
