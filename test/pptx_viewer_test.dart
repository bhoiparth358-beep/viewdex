import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewdex/features/office_viewer/presentation/pptx_viewer_screen.dart';

File _createSamplePptx(Directory dir, {required int slideCount}) {
  final archive = Archive();

  final relsBuffer = StringBuffer()
    ..write(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
    );
  final presBuffer = StringBuffer()
    ..write(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<p:sldIdLst>',
    );

  for (int i = 1; i <= slideCount; i++) {
    relsBuffer.write(
      '<Relationship Id="rId$i" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" '
      'Target="slides/slide$i.xml"/>',
    );
    presBuffer.write('<p:sldId id="${255 + i}" r:id="rId$i"/>');

    final slideXml =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
        '<p:cSld><p:spTree>'
        '<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
        '<p:txBody><a:p><a:r><a:t>Title Slide $i</a:t></a:r></a:p></p:txBody></p:sp>'
        '<p:sp><p:txBody><a:p><a:r><a:t>Body text on slide $i</a:t></a:r></a:p></p:txBody></p:sp>'
        '</p:spTree></p:cSld></p:sld>';
    final slideBytes = utf8.encode(slideXml);
    archive.addFile(ArchiveFile('ppt/slides/slide$i.xml', slideBytes.length, slideBytes));
  }

  relsBuffer.write('</Relationships>');
  presBuffer.write('</p:sldIdLst></p:presentation>');

  final relsBytes = utf8.encode(relsBuffer.toString());
  final presBytes = utf8.encode(presBuffer.toString());
  archive.addFile(ArchiveFile('ppt/_rels/presentation.xml.rels', relsBytes.length, relsBytes));
  archive.addFile(ArchiveFile('ppt/presentation.xml', presBytes.length, presBytes));

  final zipBytes = ZipEncoder().encode(archive)!;
  final file = File('${dir.path}${Platform.pathSeparator}sample_$slideCount.pptx');
  file.writeAsBytesSync(zipBytes);
  return file;
}

Future<void> _pumpUntilLoaded(WidgetTester tester) async {
  for (int i = 0; i < 40; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('Multi-slide PPTX renders AppBar, Slide Card, and compact bottom Slider',
      (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('viewdex_pptx_test_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pptxFile = _createSamplePptx(tempDir, slideCount: 3);

    await tester.pumpWidget(
      MaterialApp(
        home: PptxViewerScreen(filePath: pptxFile.path),
      ),
    );
    await _pumpUntilLoaded(tester);

    // AppBar and slide card content must be visible
    expect(find.text('Title Slide 1'), findsOneWidget);
    expect(find.text('Body text on slide 1'), findsOneWidget);
    expect(find.text('Slide 1 of 3'), findsOneWidget);

    // Slider must stay compact inside the bottom bar (not full screen height)
    final sliderFinder = find.byType(Slider);
    expect(sliderFinder, findsOneWidget);
    final sliderRect = tester.getRect(sliderFinder);
    expect(sliderRect.height, lessThanOrEqualTo(56.0));
    expect(sliderRect.top, greaterThan(400.0));

    // Tap next slide button
    await tester.tap(find.byTooltip('Next slide'));
    await tester.pumpAndSettle();
    expect(find.text('Title Slide 2'), findsOneWidget);
    expect(find.text('Slide 2 of 3'), findsOneWidget);
  });

  testWidgets('Single-slide PPTX renders slide cleanly without empty bottom bar overlay',
      (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('viewdex_pptx_single_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pptxFile = _createSamplePptx(tempDir, slideCount: 1);

    await tester.pumpWidget(
      MaterialApp(
        home: PptxViewerScreen(filePath: pptxFile.path),
      ),
    );
    await _pumpUntilLoaded(tester);

    expect(find.text('Title Slide 1'), findsOneWidget);
    expect(find.text('Body text on slide 1'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
  });
}
