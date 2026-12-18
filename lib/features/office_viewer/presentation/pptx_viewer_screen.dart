import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

/// Represents a styled text run inside a PowerPoint paragraph.
class SlideTextRun {
  final String text;
  final bool isBold;
  final bool isItalic;
  final bool isUnderline;
  final Color? color;
  final double? fontSize;

  const SlideTextRun({
    required this.text,
    this.isBold = false,
    this.isItalic = false,
    this.isUnderline = false,
    this.color,
    this.fontSize,
  });
}

/// Represents a single paragraph in a slide.
class SlideParagraphItem {
  final List<SlideTextRun> runs;
  final int level;
  final TextAlign alignment;
  final bool isTitle;

  const SlideParagraphItem({
    required this.runs,
    this.level = 0,
    this.alignment = TextAlign.start,
    this.isTitle = false,
  });

  String get fullText => runs.map((r) => r.text).join();
  bool get isEmpty => fullText.trim().isEmpty;
}

/// Represents an embedded image inside a slide.
class SlideImageItem {
  final Uint8List bytes;
  final String name;

  const SlideImageItem({
    required this.bytes,
    this.name = 'image',
  });
}

/// Represents a formatted table in a slide.
class SlideTableItem {
  final List<List<String>> rows;

  const SlideTableItem({required this.rows});

  bool get isEmpty => rows.isEmpty;
}

/// Holds all parsed content for an individual PowerPoint slide.
class SlideData {
  final int slideIndex;
  final String? title;
  final List<dynamic> items; // SlideParagraphItem, SlideImageItem, or SlideTableItem

  const SlideData({
    required this.slideIndex,
    this.title,
    required this.items,
  });

  bool get isEmpty =>
      (title == null || title!.trim().isEmpty) && items.isEmpty;

  List<SlideImageItem> get images =>
      items.whereType<SlideImageItem>().toList();

  List<SlideParagraphItem> get paragraphs =>
      items.whereType<SlideParagraphItem>().toList();

  List<SlideTableItem> get tables =>
      items.whereType<SlideTableItem>().toList();
}

class PptxViewerScreen extends StatefulWidget {
  final String filePath;

  const PptxViewerScreen({super.key, required this.filePath});

  @override
  State<PptxViewerScreen> createState() => _PptxViewerScreenState();
}

class _PptxViewerScreenState extends State<PptxViewerScreen> {
  final PageController _pageController = PageController();
  bool _isLoading = true;
  String? _errorMessage;
  List<SlideData> _slides = [];
  int _currentSlideIndex = 0;

  // Search in presentation
  bool _isSearchMode = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _searchQuery = '';
  List<_PptxSearchMatch> _matches = [];
  int _currentMatchIndex = 0;

  @override
  void initState() {
    super.initState();
    _loadPresentation();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  // ==========================================
  // PPTX Loading & OpenXML Parsing
  // ==========================================

  Future<void> _loadPresentation() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _slides = [];
      _currentSlideIndex = 0;
    });

    try {
      final file = File(widget.filePath);
      if (!await file.exists()) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'File does not exist: ${widget.filePath}';
        });
        return;
      }

      final ext = p.extension(widget.filePath).toLowerCase();
      final bytes = await file.readAsBytes();

      // Check ZIP magic header (PK\x03\x04) vs OLE2 binary (.ppt) header
      final isZip = bytes.length >= 4 &&
          bytes[0] == 0x50 &&
          bytes[1] == 0x4B &&
          bytes[2] == 0x03 &&
          bytes[3] == 0x04;
      final isOle2 = bytes.length >= 8 &&
          bytes[0] == 0xD0 &&
          bytes[1] == 0xCF &&
          bytes[2] == 0x11 &&
          bytes[3] == 0xE0;

      if (!isZip && (ext == '.ppt' || isOle2)) {
        final legacySlides = _parseLegacyBinaryPpt(bytes);
        if (legacySlides.isNotEmpty) {
          setState(() {
            _slides = legacySlides;
            _isLoading = false;
          });
          return;
        }
        setState(() {
          _isLoading = false;
          _errorMessage =
              'Legacy binary PowerPoint (.ppt) format could not be decoded in the built-in viewer. You can open it in an external office app.';
        });
        return;
      }

      Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(bytes);
      } catch (e) {
        setState(() {
          _isLoading = false;
          _errorMessage =
              'Could not unpack presentation archive. The file might be corrupted or in an unsupported format ($e).';
        });
        return;
      }

      // 1. Extract slide paths in correct natural order
      final slidePaths = _extractSlidePaths(archive);

      if (slidePaths.isEmpty) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'No slides found in this presentation.';
        });
        return;
      }

      // 2. Parse each slide XML along with its embedded media & diagrams
      final List<SlideData> parsedSlides = [];
      int currentNumber = 1;

      for (final slidePath in slidePaths) {
        final slideXml = _findArchiveFileContent(archive, slidePath);
        if (slideXml != null) {
          final imageRels = _extractSlideImageRels(archive, slidePath);
          final diagramPaths = _extractSlideDiagramPaths(archive, slidePath);
          final slide = _parseSlideXml(
            archive,
            slideXml,
            currentNumber,
            imageRels,
            diagramPaths: diagramPaths,
          );
          parsedSlides.add(slide);
        } else {
          parsedSlides.add(
            SlideData(slideIndex: currentNumber, title: null, items: []),
          );
        }
        currentNumber++;
      }

      setState(() {
        _slides = parsedSlides;
        _isLoading = false;
      });
    } catch (e, stack) {
      debugPrint('Error loading PPTX: $e\n$stack');
      setState(() {
        _isLoading = false;
        _errorMessage = 'Failed to read presentation: $e';
      });
    }
  }

  // ==========================================
  // Legacy Binary PPT (.ppt / OLE2) Extractor
  // ==========================================

  static int _u16LE(Uint8List b, int offset) =>
      b[offset] | (b[offset + 1] << 8);

  static int _u32LE(Uint8List b, int offset) =>
      b[offset] |
      (b[offset + 1] << 8) |
      (b[offset + 2] << 16) |
      (b[offset + 3] << 24);

  /// Extracts the "PowerPoint Document" stream from an OLE2 Compound Binary file.
  Uint8List? _readOle2PptDocument(Uint8List bytes) {
    if (bytes.length < 512) return null;
    if (bytes[0] != 0xD0 ||
        bytes[1] != 0xCF ||
        bytes[2] != 0x11 ||
        bytes[3] != 0xE0) {
      return null;
    }

    final sectorShift = _u16LE(bytes, 30);
    if (sectorShift < 7 || sectorShift > 16) return null;
    final sectorSize = 1 << sectorShift;
    final firstDirSector = _u32LE(bytes, 48);
    final firstDifatSector = _u32LE(bytes, 68);
    final numDifatSectors = _u32LE(bytes, 72);

    final fatSectorIds = <int>[];
    for (int i = 0; i < 109; i++) {
      final secId = _u32LE(bytes, 76 + i * 4);
      if (secId >= 0 && secId < 0xFFFFFFFA) {
        fatSectorIds.add(secId);
      }
    }

    int difatSec = firstDifatSector;
    final maxSectors = bytes.length ~/ sectorSize;
    int difatSteps = 0;
    while (numDifatSectors > 0 &&
        difatSec >= 0 &&
        difatSec < 0xFFFFFFFA &&
        difatSteps < maxSectors) {
      difatSteps++;
      final difatOff = (difatSec + 1) * sectorSize;
      if (difatOff < 512 || difatOff + sectorSize > bytes.length) break;
      final perSector = (sectorSize - 4) ~/ 4;
      for (int i = 0; i < perSector; i++) {
        final secId = _u32LE(bytes, difatOff + i * 4);
        if (secId >= 0 && secId < 0xFFFFFFFA) {
          fatSectorIds.add(secId);
        }
      }
      difatSec = _u32LE(bytes, difatOff + sectorSize - 4);
    }

    final fat = <int>[];
    for (final fatSec in fatSectorIds) {
      final secOff = (fatSec + 1) * sectorSize;
      if (secOff < 512 || secOff + sectorSize > bytes.length) continue;
      final entries = sectorSize ~/ 4;
      for (int i = 0; i < entries; i++) {
        fat.add(_u32LE(bytes, secOff + i * 4));
      }
    }

    Uint8List readChain(int startSec, [int? expectedSize]) {
      final builder = BytesBuilder(copy: false);
      final visited = <int>{};
      int sec = startSec;
      while (sec >= 0 &&
          sec < fat.length &&
          visited.add(sec) &&
          visited.length <= fat.length) {
        final off = (sec + 1) * sectorSize;
        if (off < 512 || off + sectorSize > bytes.length) break;
        builder.add(bytes.sublist(off, off + sectorSize));
        if (expectedSize != null && builder.length >= expectedSize) break;
        sec = fat[sec];
      }
      final raw = builder.takeBytes();
      if (expectedSize != null && raw.length > expectedSize) {
        return Uint8List.sublistView(raw, 0, expectedSize);
      }
      return raw;
    }

    final dirBytes = readChain(firstDirSector);
    for (int off = 0; off + 128 <= dirBytes.length; off += 128) {
      final objType = dirBytes[off + 66];
      final nameLen = _u16LE(dirBytes, off + 64);
      if (objType == 2 && nameLen >= 2 && nameLen <= 64) {
        final units = <int>[];
        for (int j = 0; j + 1 < nameLen - 2; j += 2) {
          units.add(_u16LE(dirBytes, off + j));
        }
        final entryName = String.fromCharCodes(units).trim();
        if (entryName == 'PowerPoint Document') {
          final startSec = _u32LE(dirBytes, off + 116);
          final streamSize = _u32LE(dirBytes, off + 120);
          if (streamSize > 0) {
            return readChain(startSec, streamSize);
          }
        }
      }
    }
    return null;
  }

  String _cleanLegacyPptString(String raw) {
    return raw.replaceAll(RegExp(r'[\x00-\x08\x0C\x0E-\x1F]'), '').trim();
  }

  String _decodeUtf16LE(Uint8List b, int start, int length) {
    final end = (start + length).clamp(0, b.length);
    final codeUnits = <int>[];
    for (int i = start; i + 1 < end; i += 2) {
      codeUnits.add(b[i] | (b[i + 1] << 8));
    }
    return String.fromCharCodes(codeUnits);
  }

  /// Parses slide text records from a legacy binary .ppt file.
  List<SlideData> _parseLegacyBinaryPpt(Uint8List bytes) {
    final pptStream = _readOle2PptDocument(bytes);
    if (pptStream == null || pptStream.length < 8) return [];

    List<_LegacySlideBucket> docSlides = [];
    final List<_LegacySlideBucket> containerSlides = [];

    void addTextToBucket(
      _LegacySlideBucket bucket,
      String text,
      int textType,
    ) {
      final normalized = text.replaceAll('\r', '\n').replaceAll('\u000B', '\n');
      final lines = normalized
          .split('\n')
          .map(_cleanLegacyPptString)
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isEmpty) return;

      final isTitleType = textType == 0 || textType == 6;
      if (isTitleType && bucket.title == null) {
        bucket.title = lines.first;
        for (final extra in lines.skip(1)) {
          bucket.addParagraph(extra);
        }
      } else {
        for (final line in lines) {
          bucket.addParagraph(line);
        }
      }
    }

    void walkSlideListWithText(int start, int end, List<_LegacySlideBucket> out) {
      int pos = start;
      int currentTextType = 1;
      while (pos + 8 <= end) {
        final recType = _u16LE(pptStream, pos + 2);
        final recLen = _u32LE(pptStream, pos + 4);
        final bodyStart = pos + 8;
        final bodyEnd = (bodyStart + recLen).clamp(bodyStart, end);

        if (recType == 1011) {
          // SlidePersistAtom: starts a new slide entry
          out.add(_LegacySlideBucket());
          currentTextType = 1;
        } else if (recType == 3999 && bodyStart + 4 <= bodyEnd) {
          // TextHeaderAtom
          currentTextType = _u32LE(pptStream, bodyStart);
        } else if (recType == 4000 && out.isNotEmpty) {
          // TextCharsAtom (UTF-16LE)
          addTextToBucket(
            out.last,
            _decodeUtf16LE(pptStream, bodyStart, bodyEnd - bodyStart),
            currentTextType,
          );
        } else if (recType == 4008 && out.isNotEmpty) {
          // TextBytesAtom (Latin-1)
          addTextToBucket(
            out.last,
            latin1.decode(
              Uint8List.sublistView(pptStream, bodyStart, bodyEnd),
              allowInvalid: true,
            ),
            currentTextType,
          );
        }

        if (bodyEnd <= pos) break;
        pos = bodyEnd;
      }
    }

    void walkRecords(
      int start,
      int end,
      _LegacySlideBucket? currentSlide, {
      bool inDocument = false,
    }) {
      int pos = start;
      int currentTextType = 1;
      while (pos + 8 <= end) {
        final verInst = _u16LE(pptStream, pos);
        final recVer = verInst & 0x0F;
        final recInst = (verInst >> 4) & 0x0FFF;
        final recType = _u16LE(pptStream, pos + 2);
        final recLen = _u32LE(pptStream, pos + 4);
        final bodyStart = pos + 8;
        final bodyEnd = (bodyStart + recLen).clamp(bodyStart, end);

        if (recVer == 0x0F) {
          if (recType == 1000) {
            // DocumentContainer: keep the latest DocumentContainer's SlideListWithText
            docSlides = [];
            walkRecords(bodyStart, bodyEnd, null, inDocument: true);
          } else if (recType == 4080 && inDocument && recInst == 0) {
            // SlideListWithText (instance 0 = actual slides, not masters/notes)
            walkSlideListWithText(bodyStart, bodyEnd, docSlides);
          } else if (recType == 1006) {
            // SlideContainer
            final bucket = _LegacySlideBucket();
            walkRecords(bodyStart, bodyEnd, bucket);
            if (!bucket.isEmpty) containerSlides.add(bucket);
          } else if (recType == 1016 || recType == 1008 || recType == 1010) {
            // Skip MainMaster, Notes, and Handout containers
          } else {
            walkRecords(bodyStart, bodyEnd, currentSlide, inDocument: inDocument);
          }
        } else if (currentSlide != null) {
          if (recType == 3999 && bodyStart + 4 <= bodyEnd) {
            currentTextType = _u32LE(pptStream, bodyStart);
          } else if (recType == 4000) {
            addTextToBucket(
              currentSlide,
              _decodeUtf16LE(pptStream, bodyStart, bodyEnd - bodyStart),
              currentTextType,
            );
          } else if (recType == 4008) {
            addTextToBucket(
              currentSlide,
              latin1.decode(
                Uint8List.sublistView(pptStream, bodyStart, bodyEnd),
                allowInvalid: true,
              ),
              currentTextType,
            );
          }
        }

        if (bodyEnd <= pos) break;
        pos = bodyEnd;
      }
    }

    walkRecords(0, pptStream.length, null);

    // Prefer whichever extraction captures more non-empty slides
    final docNonEmpty = docSlides.where((s) => !s.isEmpty).length;
    final containerNonEmpty = containerSlides.where((s) => !s.isEmpty).length;
    final chosen = containerNonEmpty > docNonEmpty
        ? containerSlides
        : (docNonEmpty > 0 ? docSlides : containerSlides);

    final List<SlideData> result = [];
    for (int i = 0; i < chosen.length; i++) {
      final bucket = chosen[i];
      if (bucket.isEmpty && chosen.length > 1) continue;
      result.add(SlideData(
        slideIndex: result.length + 1,
        title: bucket.title,
        items: bucket.paragraphs,
      ));
    }
    return result;
  }

  /// Extracts the sequence of slide XML paths inside the archive.
  List<String> _extractSlidePaths(Archive archive) {
    final List<String> paths = [];

    // Parse ppt/_rels/presentation.xml.rels
    final Map<String, String> rels = {};
    final relsXml =
        _findArchiveFileContent(archive, 'ppt/_rels/presentation.xml.rels') ??
        _findArchiveFileContent(archive, 'ppt/_rels/Presentation.xml.rels') ??
        _findArchiveFileContent(archive, '_rels/presentation.xml.rels');

    if (relsXml != null) {
      final relMatches =
          RegExp(r'<Relationship\b([^>]*)/?>', caseSensitive: false)
              .allMatches(relsXml);
      for (final rm in relMatches) {
        final attrs = rm.group(1) ?? '';
        final idMatch = RegExp(r"""\bId=["']([^"']*)["']""", caseSensitive: false)
            .firstMatch(attrs);
        final targetMatch =
            RegExp(r"""\bTarget=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);
        if (idMatch != null && targetMatch != null) {
          String target = targetMatch.group(1)!.replaceAll('\\', '/');
          if (target.startsWith('/')) {
            target = p.posix.normalize(target.substring(1));
          } else {
            target = target.toLowerCase().startsWith('ppt/')
                ? p.posix.normalize(target)
                : p.posix.normalize('ppt/$target');
          }
          rels[idMatch.group(1)!] = target;
        }
      }
    }

    // Parse ppt/presentation.xml
    final presentationXml =
        _findArchiveFileContent(archive, 'ppt/presentation.xml') ??
        _findArchiveFileContent(archive, 'ppt/Presentation.xml');

    if (presentationXml != null) {
      final sldIdMatches =
          RegExp(r'<(?:[a-z0-9_]+:)?sldId\b([^>]*)/?>', caseSensitive: false)
              .allMatches(presentationXml);
      for (final sm in sldIdMatches) {
        final attrs = sm.group(1) ?? '';
        // Prefer r:id explicitly because OOXML puts numeric id="256" before r:id="rId2"
        final rIdMatch = RegExp(
              r"""\b[a-z0-9_]+:id=["']([^"']*)["']""",
              caseSensitive: false,
            ).firstMatch(attrs) ??
            RegExp(
              r"""\bid=["']([^"']*)["']""",
              caseSensitive: false,
            ).firstMatch(attrs);
        if (rIdMatch != null) {
          final rId = rIdMatch.group(1)!;
          if (rels.containsKey(rId)) {
            paths.add(rels[rId]!);
          }
        }
      }
    }

    // Fallback: search all files matching slide*.xml and sort naturally
    if (paths.isEmpty) {
      final List<MapEntry<int, String>> fallbackList = [];
      for (final entry in archive) {
        final norm = entry.name.replaceAll('\\', '/');
        final match = RegExp(r'(?:^|/)slide(\d+)\.xml$', caseSensitive: false)
            .firstMatch(norm);
        if (match != null) {
          final num = int.tryParse(match.group(1)!) ?? 0;
          fallbackList.add(MapEntry(num, norm));
        }
      }
      fallbackList.sort((a, b) => a.key.compareTo(b.key));
      paths.addAll(fallbackList.map((e) => e.value));
    }

    return paths;
  }

  /// Maps relationship ID to actual archive file path for images in a slide.
  Map<String, String> _extractSlideImageRels(Archive archive, String slidePath) {
    final imageRels = <String, String>{};
    final normSlide = slidePath.replaceAll('\\', '/');
    final dir = p.posix.dirname(normSlide);
    final filename = p.posix.basename(normSlide);
    final relsPath = '$dir/_rels/$filename.rels';

    final relsXml = _findArchiveFileContent(archive, relsPath);
    if (relsXml != null) {
      final relMatches =
          RegExp(r'<Relationship\b([^>]*)/?>', caseSensitive: false)
              .allMatches(relsXml);
      for (final rm in relMatches) {
        final attrs = rm.group(1) ?? '';
        final idMatch = RegExp(r"""Id=["']([^"']*)["']""", caseSensitive: false)
            .firstMatch(attrs);
        final targetMatch =
            RegExp(r"""Target=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);
        final typeMatch =
            RegExp(r"""Type=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);

        final type = typeMatch?.group(1) ?? '';
        if (idMatch != null && targetMatch != null) {
          final target = targetMatch.group(1)!.replaceAll('\\', '/');
          final isImage = type.toLowerCase().contains('image') ||
              RegExp(r'\.(png|jpe?g|gif|webp|bmp|svg)$', caseSensitive: false)
                  .hasMatch(target);

          if (isImage) {
            final resolved = target.startsWith('/')
                ? p.posix.normalize(target.substring(1))
                : p.posix.normalize('$dir/$target');
            imageRels[idMatch.group(1)!] = resolved;
          }
        }
      }
    }
    return imageRels;
  }

  /// Finds SmartArt / diagram data XML paths linked from a slide.
  List<String> _extractSlideDiagramPaths(Archive archive, String slidePath) {
    final paths = <String>[];
    final normSlide = slidePath.replaceAll('\\', '/');
    final dir = p.posix.dirname(normSlide);
    final filename = p.posix.basename(normSlide);
    final relsPath = '$dir/_rels/$filename.rels';

    final relsXml = _findArchiveFileContent(archive, relsPath);
    if (relsXml != null) {
      final relMatches =
          RegExp(r'<Relationship\b([^>]*)/?>', caseSensitive: false)
              .allMatches(relsXml);
      for (final rm in relMatches) {
        final attrs = rm.group(1) ?? '';
        final targetMatch =
            RegExp(r"""Target=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);
        final typeMatch =
            RegExp(r"""Type=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);
        if (targetMatch != null && typeMatch != null) {
          final type = typeMatch.group(1)!.toLowerCase();
          if (type.contains('diagramdata')) {
            final target = targetMatch.group(1)!.replaceAll('\\', '/');
            final resolved = target.startsWith('/')
                ? p.posix.normalize(target.substring(1))
                : p.posix.normalize('$dir/$target');
            paths.add(resolved);
          }
        }
      }
    }
    return paths;
  }

  /// Finds an archive file by path with case-insensitive and slash-agnostic lookup.
  ArchiveFile? _findArchiveFile(Archive archive, String path) {
    var normPath = path.replaceAll('\\', '/').toLowerCase();
    if (normPath.startsWith('./')) normPath = normPath.substring(2);
    if (normPath.startsWith('/')) normPath = normPath.substring(1);

    for (final file in archive) {
      if (!file.isFile) continue;
      var name = file.name.replaceAll('\\', '/').toLowerCase();
      if (name.startsWith('./')) name = name.substring(2);
      if (name.startsWith('/')) name = name.substring(1);

      if (name == normPath ||
          name.endsWith('/$normPath') ||
          normPath.endsWith('/$name')) {
        return file;
      }
    }
    return null;
  }

  Uint8List? _getArchiveFileBytes(ArchiveFile? file) {
    if (file == null) return null;
    final content = file.content;
    if (content is Uint8List) return content;
    if (content is List<int>) return Uint8List.fromList(content);
    return null;
  }

  String? _findArchiveFileContent(Archive archive, String path) {
    final file = _findArchiveFile(archive, path);
    final bytes = _getArchiveFileBytes(file);
    if (bytes != null) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    return null;
  }

  /// Parses slide XML into structured paragraphs, images, and tables.
  SlideData _parseSlideXml(
    Archive archive,
    String slideXml,
    int slideNumber,
    Map<String, String> imageRels, {
    List<String> diagramPaths = const [],
  }) {
    String? title;
    final List<dynamic> items = [];

    // 1. Extract Images from <a:blip r:embed="..."/>
    final blipMatches = RegExp(
      r"""<a:blip\b[^>]*r:(?:embed|link)=["']([^"']*)["']""",
      caseSensitive: false,
    ).allMatches(slideXml);
    final loadedImages = <String>{};

    for (final bm in blipMatches) {
      final rId = bm.group(1) ?? '';
      if (rId.isNotEmpty && imageRels.containsKey(rId)) {
        final imgPath = imageRels[rId]!;
        if (!loadedImages.contains(imgPath)) {
          loadedImages.add(imgPath);
          final imgFile = _findArchiveFile(archive, imgPath);
          final imgBytes = _getArchiveFileBytes(imgFile);
          if (imgBytes != null && imgBytes.isNotEmpty) {
            items.add(SlideImageItem(
              bytes: imgBytes,
              name: p.posix.basename(imgPath),
            ));
          }
        }
      }
    }

    // 2. Extract Title from shapes specifically designated as title
    String? titleBodyXml;
    final spMatches = RegExp(
      r'<p:sp\b[^>]*>(.*?)</p:sp>',
      dotAll: true,
      caseSensitive: false,
    ).allMatches(slideXml);

    for (final spm in spMatches) {
      final spContent = spm.group(1) ?? '';
      final hasTitlePh = RegExp(
        r"""<p:ph\b[^>]*type=["'](?:title|ctrTitle)["']""",
        caseSensitive: false,
      ).hasMatch(spContent);
      if (hasTitlePh) {
        final txMatch = RegExp(
          r'<p:txBody\b[^>]*>(.*?)</p:txBody>',
          dotAll: true,
          caseSensitive: false,
        ).firstMatch(spContent);
        if (txMatch != null) {
          titleBodyXml = txMatch.group(1) ?? '';
          final titleParagraphs =
              _parseParagraphs(titleBodyXml, isTitleShape: true);
          if (titleParagraphs.isNotEmpty) {
            title = titleParagraphs.map((para) => para.fullText).join(' ').trim();
            break;
          }
        }
      }
    }

    // 3. Extract non-table text bodies: <p:txBody> and <a:txBody>
    final slideWithoutTables = slideXml.replaceAll(
      RegExp(r'<a:tbl\b[^>]*>.*?</a:tbl>', dotAll: true, caseSensitive: false),
      '',
    );
    final txBodyMatches = RegExp(
      r'<(?:p|a):txBody\b[^>]*>(.*?)</(?:p|a):txBody>',
      dotAll: true,
      caseSensitive: false,
    ).allMatches(slideWithoutTables);

    for (final tbm in txBodyMatches) {
      final bodyXml = tbm.group(1) ?? '';
      // If this was the title body and we already extracted it, skip duplicating
      if (titleBodyXml != null && bodyXml == titleBodyXml) {
        continue;
      }

      final paragraphs = _parseParagraphs(bodyXml);
      for (final para in paragraphs) {
        if (!para.isEmpty) {
          items.add(para);
        }
      }
    }

    // 4. Extract Tables: <a:tbl>
    final tblMatches = RegExp(
      r'<a:tbl\b[^>]*>(.*?)</a:tbl>',
      dotAll: true,
      caseSensitive: false,
    ).allMatches(slideXml);

    for (final tm in tblMatches) {
      final tblContent = tm.group(1) ?? '';
      final List<List<String>> tableRows = [];

      final trMatches = RegExp(
        r'<a:tr\b[^>]*>(.*?)</a:tr>',
        dotAll: true,
        caseSensitive: false,
      ).allMatches(tblContent);

      for (final tr in trMatches) {
        final trContent = tr.group(1) ?? '';
        final List<String> cellValues = [];

        final tcMatches = RegExp(
          r'<a:tc\b[^>]*>(.*?)</a:tc>',
          dotAll: true,
          caseSensitive: false,
        ).allMatches(trContent);

        for (final tc in tcMatches) {
          final tcContent = tc.group(1) ?? '';
          final tMatches = RegExp(
            r'<a:t(?:\s+[^>]*)?>(.*?)</a:t>',
            dotAll: true,
            caseSensitive: false,
          ).allMatches(tcContent);

          final cellText = tMatches
              .map((m) => _cleanXmlText(m.group(1) ?? ''))
              .join(' ');
          cellValues.add(cellText.trim());
        }

        if (cellValues.any((c) => c.isNotEmpty)) {
          tableRows.add(cellValues);
        }
      }

      if (tableRows.isNotEmpty) {
        items.add(SlideTableItem(rows: tableRows));
      }
    }

    // 5. Extract SmartArt / Diagram text from linked diagram data XMLs
    for (final diagPath in diagramPaths) {
      final diagXml = _findArchiveFileContent(archive, diagPath);
      if (diagXml != null) {
        final dgmTextMatches = RegExp(
          r'<dgm:t\b[^>]*>(.*?)</dgm:t>',
          dotAll: true,
          caseSensitive: false,
        ).allMatches(diagXml);
        for (final dm in dgmTextMatches) {
          final paragraphs = _parseParagraphs(dm.group(1) ?? '');
          for (final para in paragraphs) {
            if (!para.isEmpty) {
              items.add(para);
            }
          }
        }
      }
    }

    // Fallback title detection: if no explicit title shape was marked,
    // take the first short paragraph if there are multiple items
    if (title == null && items.isNotEmpty && items.first is SlideParagraphItem) {
      final firstP = items.first as SlideParagraphItem;
      if (firstP.fullText.length <= 90 && items.length > 1) {
        title = firstP.fullText;
        items.removeAt(0);
      }
    }

    return SlideData(
      slideIndex: slideNumber,
      title: title,
      items: items,
    );
  }

  /// Parses `<a:p>` paragraphs inside a text body.
  List<SlideParagraphItem> _parseParagraphs(String txBody, {bool isTitleShape = false}) {
    final List<SlideParagraphItem> list = [];
    final pMatches = RegExp(
      r'<a:p\b[^>]*>(.*?)</a:p>',
      dotAll: true,
      caseSensitive: false,
    ).allMatches(txBody);

    for (final pm in pMatches) {
      final pContent = pm.group(1) ?? '';

      // Paragraph Properties (alignment, bullet level)
      int level = 0;
      TextAlign alignment = TextAlign.start;

      final pPrMatch = RegExp(
        r'<a:pPr\b([^>]*)(?:>(.*?)</a:pPr>|/?>)',
        dotAll: true,
        caseSensitive: false,
      ).firstMatch(pContent);

      if (pPrMatch != null) {
        final attrs = pPrMatch.group(1) ?? '';
        final lvlMatch = RegExp(r"""lvl=["'](\d+)["']""", caseSensitive: false)
            .firstMatch(attrs);
        if (lvlMatch != null) {
          level = int.tryParse(lvlMatch.group(1)!) ?? 0;
        }

        final algnMatch =
            RegExp(r"""algn=["']([^"']*)["']""", caseSensitive: false)
                .firstMatch(attrs);
        if (algnMatch != null) {
          final algn = algnMatch.group(1);
          if (algn == 'ctr') alignment = TextAlign.center;
          if (algn == 'r') alignment = TextAlign.end;
          if (algn == 'just') alignment = TextAlign.justify;
        }
      }

      // Extract runs (<a:r>) and line breaks (<a:br/>)
      final runs = <SlideTextRun>[];
      final elementMatches = RegExp(
        r'(?:<a:r\b[^>]*>(.*?)</a:r>|<a:br\b[^>]*/>|<a:fld\b[^>]*>(.*?)</a:fld>)',
        dotAll: true,
        caseSensitive: false,
      ).allMatches(pContent);

      for (final em in elementMatches) {
        final matchedTag = em.group(0) ?? '';
        if (matchedTag.toLowerCase().startsWith('<a:br')) {
          runs.add(const SlideTextRun(text: '\n'));
          continue;
        }

        final inner = em.group(1) ?? em.group(2) ?? '';
        bool isBold = false;
        bool isItalic = false;
        bool isUnderline = false;
        double? fontSize;
        Color? runColor;

        // Run properties (<a:rPr>)
        final rPrMatch = RegExp(
          r'<a:rPr\b([^>]*)(?:>(.*?)</a:rPr>|/?>)',
          dotAll: true,
          caseSensitive: false,
        ).firstMatch(inner);

        if (rPrMatch != null) {
          final attrs = rPrMatch.group(1) ?? '';
          final rPrBody = rPrMatch.group(2) ?? '';

          if (attrs.contains('b="1"') || attrs.contains("b='1'")) isBold = true;
          if (attrs.contains('i="1"') || attrs.contains("i='1'")) isItalic = true;
          if ((attrs.contains('u="') || attrs.contains("u='")) &&
              !attrs.contains('u="none"') &&
              !attrs.contains("u='none'")) {
            isUnderline = true;
          }

          final szMatch = RegExp(r"""sz=["'](\d+)["']""", caseSensitive: false)
              .firstMatch(attrs);
          if (szMatch != null) {
            final sz = int.tryParse(szMatch.group(1)!);
            if (sz != null) fontSize = sz / 100.0;
          }

          // Check color
          final colorMatch = RegExp(
            r"""<a:srgbClr\b[^>]*val=["']([0-9a-fA-F]{6})["']""",
            caseSensitive: false,
          ).firstMatch(rPrBody.isNotEmpty ? rPrBody : attrs);

          if (colorMatch != null) {
            final hex = colorMatch.group(1)!;
            final val = int.tryParse('FF$hex', radix: 16);
            if (val != null) runColor = Color(val);
          }
        }

        // Extract text in <a:t>
        final tMatches = RegExp(
          r'<a:t(?:\s+[^>]*)?>(.*?)</a:t>',
          dotAll: true,
          caseSensitive: false,
        ).allMatches(inner);

        final runText = tMatches
            .map((m) => _cleanXmlText(m.group(1) ?? ''))
            .join();

        if (runText.isNotEmpty) {
          runs.add(SlideTextRun(
            text: runText,
            isBold: isBold,
            isItalic: isItalic,
            isUnderline: isUnderline,
            fontSize: fontSize,
            color: runColor,
          ));
        }
      }

      // Fallback: If no <a:r> matched but paragraph has direct <a:t>
      if (runs.isEmpty) {
        final tMatches = RegExp(
          r'<a:t(?:\s+[^>]*)?>(.*?)</a:t>',
          dotAll: true,
          caseSensitive: false,
        ).allMatches(pContent);

        final fallbackText = tMatches
            .map((m) => _cleanXmlText(m.group(1) ?? ''))
            .join(' ')
            .trim();

        if (fallbackText.isNotEmpty) {
          runs.add(SlideTextRun(text: fallbackText));
        }
      }

      if (runs.isNotEmpty) {
        list.add(SlideParagraphItem(
          runs: runs,
          level: level,
          alignment: alignment,
          isTitle: isTitleShape,
        ));
      }
    }

    return list;
  }

  /// Completely unescapes XML entities and strips leaked tags.
  static String _cleanXmlText(String raw) {
    if (raw.isEmpty) return '';

    var text = raw.replaceAll(RegExp(r'<[^>]*>'), '');
    text = text.replaceAll(RegExp(r'xml:space="preserve">?'), '');

    text = text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#xA;', '\n')
        .replaceAll('&#xD;', '')
        .replaceAll('&nbsp;', ' ')
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          final code = int.tryParse(m.group(1)!);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        });

    return text;
  }

  // ==========================================
  // In-Presentation Search
  // ==========================================

  void _onSearchChanged(String query) {
    setState(() {
      _searchQuery = query.trim();
      _matches = [];
      _currentMatchIndex = 0;
    });

    if (_searchQuery.isEmpty) return;

    final queryLower = _searchQuery.toLowerCase();
    final newMatches = <_PptxSearchMatch>[];

    for (int i = 0; i < _slides.length; i++) {
      final slide = _slides[i];
      if (slide.title != null &&
          slide.title!.toLowerCase().contains(queryLower)) {
        newMatches.add(_PptxSearchMatch(slideIndex: i, text: slide.title!));
      }
      for (final item in slide.items) {
        if (item is SlideParagraphItem &&
            item.fullText.toLowerCase().contains(queryLower)) {
          newMatches.add(_PptxSearchMatch(slideIndex: i, text: item.fullText));
        } else if (item is SlideTableItem) {
          for (final row in item.rows) {
            for (final cell in row) {
              if (cell.toLowerCase().contains(queryLower)) {
                newMatches.add(_PptxSearchMatch(slideIndex: i, text: cell));
              }
            }
          }
        }
      }
    }

    setState(() {
      _matches = newMatches;
      if (_matches.isNotEmpty) {
        _currentMatchIndex = 0;
        _jumpToMatch(0);
      }
    });
  }

  void _goToNextMatch() {
    if (_matches.isEmpty) return;
    setState(() {
      _currentMatchIndex = (_currentMatchIndex + 1) % _matches.length;
    });
    _jumpToMatch(_currentMatchIndex);
  }

  void _goToPrevMatch() {
    if (_matches.isEmpty) return;
    setState(() {
      _currentMatchIndex =
          (_currentMatchIndex - 1 + _matches.length) % _matches.length;
    });
    _jumpToMatch(_currentMatchIndex);
  }

  void _jumpToMatch(int matchIndex) {
    if (matchIndex < 0 || matchIndex >= _matches.length) return;
    final match = _matches[matchIndex];
    _goToSlide(match.slideIndex);
  }

  void _goToSlide(int index) {
    if (index >= 0 && index < _slides.length) {
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _showSlidePicker() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.85,
          minChildSize: 0.4,
          builder: (context, scrollController) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Text(
                    'All Slides (${_slides.length})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
                const Divider(),
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: _slides.length,
                    itemBuilder: (context, idx) {
                      final slide = _slides[idx];
                      final isCurrent = idx == _currentSlideIndex;
                      final titleText = slide.title ??
                          (slide.paragraphs.isNotEmpty
                              ? slide.paragraphs.first.fullText
                              : (slide.images.isNotEmpty
                                  ? 'Image Slide'
                                  : 'Slide ${idx + 1}'));

                      return ListTile(
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: isCurrent
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                          foregroundColor: isCurrent
                              ? Theme.of(context).colorScheme.onPrimary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          child: Text('${idx + 1}',
                              style: const TextStyle(fontSize: 12)),
                        ),
                        title: Text(
                          titleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: isCurrent
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                        trailing: isCurrent
                            ? Icon(Icons.check_circle,
                                color: Theme.of(context).colorScheme.primary,
                                size: 20)
                            : null,
                        onTap: () {
                          Navigator.pop(context);
                          _goToSlide(idx);
                        },
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showGoToSlideDialog() {
    final controller =
        TextEditingController(text: '${_currentSlideIndex + 1}');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Go to Slide'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: 'Slide Number (1 to ${_slides.length})',
            prefixIcon: const Icon(Icons.pin_outlined),
          ),
          onSubmitted: (val) {
            final num = int.tryParse(val);
            if (num != null && num >= 1 && num <= _slides.length) {
              Navigator.pop(ctx);
              _goToSlide(num - 1);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final num = int.tryParse(controller.text);
              if (num != null && num >= 1 && num <= _slides.length) {
                Navigator.pop(ctx);
                _goToSlide(num - 1);
              }
            },
            child: const Text('Go'),
          ),
        ],
      ),
    );
  }

  Future<void> _shareFile() async {
    try {
      await Share.shareXFiles([XFile(widget.filePath)]);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share file: $e')),
        );
      }
    }
  }

  Future<void> _openExternal() async {
    try {
      final result = await OpenFilex.open(widget.filePath);
      if (result.type != ResultType.done && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open file: ${result.message}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error opening file: $e')),
        );
      }
    }
  }

  // ==========================================
  // UI Builders
  // ==========================================

  @override
  Widget build(BuildContext context) {
    final fileName = p.basename(widget.filePath);

    return Scaffold(
      backgroundColor: const Color(0xFF1E1E1E), // Cinematic presentation stage
      appBar: _isSearchMode
          ? _buildSearchAppBar()
          : AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fileName,
                    style: const TextStyle(fontSize: 16),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (_slides.isNotEmpty)
                    Text(
                      'Slide ${_currentSlideIndex + 1} of ${_slides.length}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                    ),
                ],
              ),
              actions: [
                if (_slides.isNotEmpty) ...[
                  IconButton(
                    icon: const Icon(Icons.search),
                    tooltip: 'Search slides',
                    onPressed: () {
                      setState(() => _isSearchMode = true);
                      _searchFocusNode.requestFocus();
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.grid_view_rounded),
                    tooltip: 'Slide grid',
                    onPressed: _showSlidePicker,
                  ),
                ],
                IconButton(
                  icon: const Icon(Icons.share_outlined),
                  tooltip: 'Share',
                  onPressed: _shareFile,
                ),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  onSelected: (val) {
                    if (val == 'goto') _showGoToSlideDialog();
                    if (val == 'open_external') _openExternal();
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'goto',
                      child: Row(
                        children: [
                          Icon(Icons.pin_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('Go to Slide'),
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'open_external',
                      child: Row(
                        children: [
                          Icon(Icons.open_in_new_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('Open in Office App'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
      body: _buildBody(),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  PreferredSizeWidget _buildSearchAppBar() {
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.arrow_back),
        onPressed: () {
          setState(() {
            _isSearchMode = false;
            _searchQuery = '';
            _matches = [];
            _searchController.clear();
          });
        },
      ),
      title: TextField(
        controller: _searchController,
        focusNode: _searchFocusNode,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: 'Search within slides...',
          border: InputBorder.none,
        ),
        textInputAction: TextInputAction.search,
        onChanged: _onSearchChanged,
      ),
      actions: [
        if (_searchQuery.isNotEmpty)
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: Text(
                _matches.isEmpty
                    ? '0 found'
                    : '${_currentMatchIndex + 1}/${_matches.length}',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_up),
          tooltip: 'Previous match',
          onPressed: _matches.isNotEmpty ? _goToPrevMatch : null,
        ),
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_down),
          tooltip: 'Next match',
          onPressed: _matches.isNotEmpty ? _goToNextMatch : null,
        ),
        IconButton(
          icon: const Icon(Icons.close),
          onPressed: () {
            _searchController.clear();
            _onSearchChanged('');
          },
        ),
      ],
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Colors.orange),
            SizedBox(height: 16),
            Text('Rendering PowerPoint slides...',
                style: TextStyle(color: Colors.white70)),
          ],
        ),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 56,
                color: Colors.redAccent,
              ),
              const SizedBox(height: 16),
              const Text(
                'Unable to display presentation',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _errorMessage!,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _loadPresentation,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                  FilledButton.icon(
                    onPressed: _openExternal,
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Open Externally'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_slides.isEmpty) {
      return const Center(
        child: Text('No slides in presentation.',
            style: TextStyle(color: Colors.white70)),
      );
    }

    return PageView.builder(
      controller: _pageController,
      itemCount: _slides.length,
      onPageChanged: (index) {
        setState(() {
          _currentSlideIndex = index;
        });
      },
      itemBuilder: (context, index) {
        return _buildSlideCanvas(_slides[index]);
      },
    );
  }

  /// Builds an authentic 16:9 presentation slide canvas.
  Widget _buildSlideCanvas(SlideData slide) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 800),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.4),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Slide Top Accent Bar & Number
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  color: const Color(0xFFF3F3F3),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade700,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'Slide ${slide.slideIndex}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      Text(
                        '${slide.slideIndex} of ${_slides.length}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.black54,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),

                // Slide Inner Content
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Slide Title
                      if (slide.title != null && slide.title!.isNotEmpty) ...[
                        SelectableText.rich(
                          _buildHighlightedSpan(
                            slide.title!,
                            const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFFD32F2F), // PowerPoint Crimson
                              height: 1.25,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          width: 48,
                          height: 3,
                          decoration: BoxDecoration(
                            color: Colors.orange.shade700,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],

                      // Slide Elements (Paragraphs, Images, Tables)
                      if (slide.isEmpty)
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Text(
                              '(Empty slide)',
                              style: TextStyle(color: Colors.black38),
                            ),
                          ),
                        )
                      else
                        ...slide.items.map((item) {
                          if (item is SlideParagraphItem) {
                            return _buildParagraphWidget(item);
                          } else if (item is SlideImageItem) {
                            return _buildImageWidget(item);
                          } else if (item is SlideTableItem) {
                            return _buildTableWidget(item);
                          }
                          return const SizedBox.shrink();
                        }),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildParagraphWidget(SlideParagraphItem item) {
    final double leftIndent = item.level * 20.0;
    final bool showBullet = item.level > 0 || !item.isTitle;

    return Padding(
      padding: EdgeInsets.only(left: leftIndent, top: 4, bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showBullet)
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 10),
              child: Container(
                width: item.level == 0 ? 6 : 5,
                height: item.level == 0 ? 6 : 5,
                decoration: BoxDecoration(
                  shape: item.level > 1 ? BoxShape.rectangle : BoxShape.circle,
                  color: item.level == 0
                      ? Colors.orange.shade800
                      : Colors.black54,
                ),
              ),
            ),
          Expanded(
            child: SelectableText.rich(
              TextSpan(
                children: item.runs.map((r) {
                  // Prevent invisible white/very-light slide text on the white slide card
                  final effectiveColor =
                      (r.color != null && r.color!.computeLuminance() <= 0.78)
                          ? r.color!
                          : const Color(0xFF222222);
                  final textStyle = TextStyle(
                    fontSize: r.fontSize != null
                        ? r.fontSize!.clamp(12.0, 24.0)
                        : (item.level == 0 ? 15.0 : 14.0),
                    fontWeight:
                        r.isBold ? FontWeight.bold : FontWeight.normal,
                    fontStyle:
                        r.isItalic ? FontStyle.italic : FontStyle.normal,
                    decoration: r.isUnderline
                        ? TextDecoration.underline
                        : TextDecoration.none,
                    color: effectiveColor,
                    height: 1.45,
                  );
                  return _buildHighlightedSpan(r.text, textStyle);
                }).toList(),
              ),
              textAlign: item.alignment,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageWidget(SlideImageItem imageItem) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxHeight: 340),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.black12),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(
              imageItem.bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTableWidget(SlideTableItem table) {
    if (table.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: Colors.black26),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            border: TableBorder.all(color: Colors.black12),
            defaultColumnWidth: const IntrinsicColumnWidth(),
            children: table.rows.asMap().entries.map((entry) {
              final rowIdx = entry.key;
              final rowCells = entry.value;
              final isHeader = rowIdx == 0;

              return TableRow(
                decoration: BoxDecoration(
                  color: isHeader
                      ? Colors.orange.shade50
                      : (rowIdx % 2 == 0 ? Colors.white : const Color(0xFFFAFAFA)),
                ),
                children: rowCells.map((cell) {
                  return Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: SelectableText.rich(
                      _buildHighlightedSpan(
                        cell,
                        TextStyle(
                          fontSize: 13,
                          fontWeight:
                              isHeader ? FontWeight.bold : FontWeight.normal,
                          color: const Color(0xFF222222),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  TextSpan _buildHighlightedSpan(String text, TextStyle baseStyle) {
    if (_searchQuery.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }

    final queryLower = _searchQuery.toLowerCase();
    final textLower = text.toLowerCase();
    final spans = <TextSpan>[];
    int start = 0;

    while (true) {
      final index = textLower.indexOf(queryLower, start);
      if (index == -1) {
        if (start < text.length) {
          spans.add(TextSpan(text: text.substring(start), style: baseStyle));
        }
        break;
      }

      if (index > start) {
        spans.add(
            TextSpan(text: text.substring(start, index), style: baseStyle));
      }

      final matchedText = text.substring(index, index + queryLower.length);
      spans.add(TextSpan(
        text: matchedText,
        style: baseStyle.copyWith(
          backgroundColor: Colors.amber.shade300,
          color: Colors.black,
          fontWeight: FontWeight.bold,
        ),
      ));

      start = index + queryLower.length;
    }

    return TextSpan(children: spans);
  }

  Widget? _buildBottomNav() {
    if (_slides.length <= 1) return null;

    final canGoBack = _currentSlideIndex > 0;
    final canGoForward = _currentSlideIndex < _slides.length - 1;
    final maxSlide = (_slides.length - 1).toDouble();

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF252525),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          // Explicit height prevents Flutter's Slider.computeDryLayout from
          // expanding to fill Scaffold's full maxHeight constraint.
          child: SizedBox(
            height: 44,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 18,
                    color: canGoBack ? Colors.white70 : Colors.white24,
                  ),
                  tooltip: 'Previous slide',
                  onPressed: canGoBack
                      ? () => _goToSlide(_currentSlideIndex - 1)
                      : null,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: SizedBox(
                      height: 44,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          trackHeight: 3,
                          activeTrackColor: Colors.orange.shade700,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Colors.orange.shade700,
                        ),
                        child: Slider(
                          value: _currentSlideIndex
                              .toDouble()
                              .clamp(0.0, maxSlide),
                          min: 0,
                          max: maxSlide,
                          divisions: _slides.length - 1,
                          label: 'Slide ${_currentSlideIndex + 1}',
                          onChanged: (val) {
                            _goToSlide(val.round());
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 18,
                    color: canGoForward ? Colors.white70 : Colors.white24,
                  ),
                  tooltip: 'Next slide',
                  onPressed: canGoForward
                      ? () => _goToSlide(_currentSlideIndex + 1)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PptxSearchMatch {
  final int slideIndex;
  final String text;

  const _PptxSearchMatch({
    required this.slideIndex,
    required this.text,
  });
}

class _LegacySlideBucket {
  String? title;
  final List<SlideParagraphItem> paragraphs = [];
  final Set<String> _seen = {};

  bool get isEmpty =>
      (title == null || title!.trim().isEmpty) && paragraphs.isEmpty;

  void addParagraph(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed == title || !_seen.add(trimmed)) return;
    paragraphs.add(
      SlideParagraphItem(
        runs: [SlideTextRun(text: trimmed)],
      ),
    );
  }
}
