import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:share_plus/share_plus.dart';

/// PDF Viewer screen designed for fluid OneDrive-style reading and quick page management.
///
/// In Read Mode:
/// - Smooth, low-friction continuous vertical scrolling and adaptive pan-axis lock
/// - Optimized page bitmap caching and high-DPI zoomed partial rendering
/// - Double-tap to zoom in/out at focal point and pinch-to-zoom
/// - Tap anywhere to toggle distraction-free fullscreen reading chrome
/// - Draggable fast-scroll thumb with live page pill
/// - Text search with match highlighting and prev/next navigation
/// - Bookmarks / Table of Contents navigation, Go-to-page, and optional text selection
///
/// In Edit Mode:
/// - Horizontal scrollable page thumbnail strip
/// - Multi-page selection and page overview
class PdfViewerScreen extends StatefulWidget {
  final String path;

  const PdfViewerScreen({super.key, required this.path});

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  final PdfViewerController _pdfViewerController = PdfViewerController();
  late final PdfTextSearcher _textSearcher;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  final ValueNotifier<int> _currentPageNotifier = ValueNotifier<int>(1);
  final ValueNotifier<double> _zoomNotifier = ValueNotifier<double>(1.0);
  final ValueNotifier<bool> _showScrollPillNotifier = ValueNotifier<bool>(false);

  PdfDocument? _document;
  int _pageCount = 0;
  double _fitScale = 1.0;
  bool _isZoomedIn = false;
  bool _showChrome = true;
  bool _isEditMode = false;
  bool _isSearchMode = false;
  bool _isTextSelectionEnabled = false;

  final Set<int> _selectedPages = <int>{};
  List<PdfOutlineNode>? _outline;
  bool _outlineLoaded = false;

  Timer? _scrollPillTimer;
  Offset? _doubleTapGlobalPos;

  @override
  void initState() {
    super.initState();
    _textSearcher = PdfTextSearcher(_pdfViewerController)
      ..addListener(_onSearchUpdated);
    _pdfViewerController.addListener(_onControllerTransformChanged);
  }

  void _onSearchUpdated() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onControllerTransformChanged() {
    if (!_pdfViewerController.isReady) return;
    final zoom = _pdfViewerController.currentZoom;
    if ((zoom - _zoomNotifier.value).abs() > 0.005) {
      _zoomNotifier.value = zoom;
    }

    final zoomed = zoom > _fitScale * 1.06;
    if (zoomed != _isZoomedIn && mounted) {
      setState(() {
        _isZoomedIn = zoomed;
      });
    }

    _pulseScrollPill();
  }

  void _pulseScrollPill() {
    if (!_showScrollPillNotifier.value) {
      _showScrollPillNotifier.value = true;
    }
    _scrollPillTimer?.cancel();
    _scrollPillTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        _showScrollPillNotifier.value = false;
      }
    });
  }

  @override
  void dispose() {
    _scrollPillTimer?.cancel();
    _pdfViewerController.removeListener(_onControllerTransformChanged);
    _textSearcher.removeListener(_onSearchUpdated);
    _textSearcher.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _currentPageNotifier.dispose();
    _zoomNotifier.dispose();
    _showScrollPillNotifier.dispose();
    super.dispose();
  }

  // ==========================================
  // Chrome, Zoom & Gestures
  // ==========================================

  void _toggleChrome() {
    if (_isSearchMode || _isEditMode) return;
    setState(() {
      _showChrome = !_showChrome;
    });
  }

  void _handleDoubleTapZoom() {
    if (!_pdfViewerController.isReady) return;
    final currentZoom = _pdfViewerController.currentZoom;
    final isCurrentlyZoomed = currentZoom > _fitScale * 1.15;

    if (isCurrentlyZoomed) {
      _resetToFitWidth();
      return;
    }

    final docPos = _doubleTapGlobalPos != null
        ? _pdfViewerController.globalToDocument(_doubleTapGlobalPos!)
        : null;
    final targetPos = docPos ?? _pdfViewerController.centerPosition;
    final targetZoom = (_fitScale * 2.0).clamp(_fitScale * 1.5, 5.0);
    _pdfViewerController.setZoom(
      targetPos,
      targetZoom,
      duration: const Duration(milliseconds: 220),
    );
  }

  void _resetToFitWidth() {
    if (!_pdfViewerController.isReady) return;
    final center = _pdfViewerController.centerPosition;
    final docCenterX = _pdfViewerController.documentSize.width / 2;
    _pdfViewerController.setZoom(
      Offset(docCenterX, center.dy),
      _fitScale,
      duration: const Duration(milliseconds: 220),
    );
  }

  void _zoomIn() {
    if (!_pdfViewerController.isReady) return;
    _pdfViewerController.zoomUp(
      duration: const Duration(milliseconds: 180),
    );
  }

  void _zoomOut() {
    if (!_pdfViewerController.isReady) return;
    final next = _pdfViewerController.currentZoom / 1.35;
    if (next <= _fitScale * 1.05) {
      _resetToFitWidth();
    } else {
      _pdfViewerController.setZoom(
        _pdfViewerController.centerPosition,
        next.clamp(_pdfViewerController.minScale, 8.0),
        duration: const Duration(milliseconds: 180),
      );
    }
  }

  void _handlePdfLinkTap(PdfLink link) {
    if (link.dest != null) {
      _pdfViewerController.goToDest(link.dest);
      return;
    }
    if (link.url != null && mounted) {
      final urlText = link.url.toString();
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Link: $urlText'),
          action: SnackBarAction(
            label: 'Copy',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: urlText));
            },
          ),
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _toggleTextSelection() {
    setState(() {
      _isTextSelectionEnabled = !_isTextSelectionEnabled;
    });
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _isTextSelectionEnabled
              ? 'Text selection enabled. Long-press text to select & copy.'
              : 'Text selection turned off for fastest scrolling.',
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ==========================================
  // Mode & Selection Handlers
  // ==========================================

  void _toggleEditMode() {
    setState(() {
      _isEditMode = !_isEditMode;
      if (_isEditMode) {
        _showChrome = true;
      } else {
        _selectedPages.clear();
      }
    });

    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _isEditMode
              ? 'Entered Edit Mode. Tap thumbnails to select pages.'
              : 'Switched to Read Mode.',
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _togglePageSelection(int pageNumber) {
    setState(() {
      if (_selectedPages.contains(pageNumber)) {
        _selectedPages.remove(pageNumber);
      } else {
        _selectedPages.add(pageNumber);
      }
    });
  }

  void _selectAllPages() {
    if (_pageCount <= 0) return;
    setState(() {
      _selectedPages.addAll(List.generate(_pageCount, (index) => index + 1));
    });
  }

  void _clearSelection() {
    setState(() {
      _selectedPages.clear();
    });
  }

  // ==========================================
  // Edit Operations
  // ==========================================

  void _showEditOperationUnavailable(String operation) {
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'PDF page manipulation requires additional setup. Coming in future update.',
        ),
        duration: Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showPagesOverviewDialog() {
    final currentPage = _currentPageNotifier.value;
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.pages_outlined),
              SizedBox(width: 8),
              Text('Page Overview'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Total Pages: $_pageCount'),
              const SizedBox(height: 8),
              Text('Current Page: $currentPage'),
              const SizedBox(height: 8),
              Text(
                'Selected Pages: ${_selectedPages.isEmpty ? "None" : (_selectedPages.toList()..sort()).join(", ")}',
              ),
              const SizedBox(height: 12),
              const Text(
                'Note: Advanced PDF restructuring (merging, splitting, reordering) requires native engine integration.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  // ==========================================
  // Navigation & Dialogs
  // ==========================================

  void _goToPage(int pageNumber) {
    if (pageNumber >= 1 && pageNumber <= _pageCount) {
      _pdfViewerController.goToPage(
        pageNumber: pageNumber,
        duration: const Duration(milliseconds: 220),
      );
      _currentPageNotifier.value = pageNumber;
    }
  }

  void _showGoToPageDialog() {
    final currentPage = _currentPageNotifier.value;
    final textController = TextEditingController(text: '$currentPage');
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Go to Page'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Enter page number (1 to $_pageCount):'),
              const SizedBox(height: 12),
              TextField(
                controller: textController,
                keyboardType: TextInputType.number,
                autofocus: true,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Page',
                  prefixIcon: Icon(Icons.pin_outlined),
                ),
                onSubmitted: (value) {
                  final target = int.tryParse(value);
                  if (target != null && target >= 1 && target <= _pageCount) {
                    Navigator.of(context).pop();
                    _goToPage(target);
                  }
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final target = int.tryParse(textController.text);
                if (target != null && target >= 1 && target <= _pageCount) {
                  Navigator.of(context).pop();
                  _goToPage(target);
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Please enter a valid page number between 1 and $_pageCount.',
                      ),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                }
              },
              child: const Text('Go'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _loadOutlineIfNeeded() async {
    if (!_outlineLoaded && _document != null) {
      try {
        final outline = await _document!.loadOutline();
        if (mounted) {
          setState(() {
            _outline = outline;
            _outlineLoaded = true;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _outline = null;
            _outlineLoaded = true;
          });
        }
      }
    }
  }

  Future<void> _showBookmarksSheet() async {
    await _loadOutlineIfNeeded();
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        final outline = _outline;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          minChildSize: 0.3,
          maxChildSize: 0.9,
          builder: (context, scrollController) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.bookmark_outline),
                      const SizedBox(width: 8),
                      Text(
                        'Document Bookmarks',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                Expanded(
                  child: outline == null || outline.isEmpty
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.bookmark_border, size: 48, color: Colors.grey),
                              SizedBox(height: 12),
                              Text(
                                'No bookmarks or outline found in this PDF.',
                                style: TextStyle(color: Colors.grey),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          controller: scrollController,
                          itemCount: outline.length,
                          itemBuilder: (context, index) {
                            return _buildOutlineTile(outline[index]);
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

  Widget _buildOutlineTile(PdfOutlineNode node) {
    if (node.children.isNotEmpty) {
      return ExpansionTile(
        leading: const Icon(Icons.bookmark, size: 20),
        title: Text(node.title.isEmpty ? 'Untitled' : node.title),
        children: node.children.map(_buildOutlineTile).toList(),
        onExpansionChanged: (expanded) {
          if (node.dest != null) {
            _pdfViewerController.goToDest(node.dest);
          }
        },
      );
    } else {
      return ListTile(
        leading: const Icon(Icons.bookmark_border, size: 20),
        title: Text(node.title.isEmpty ? 'Untitled' : node.title),
        onTap: () {
          Navigator.of(context).pop();
          if (node.dest != null) {
            _pdfViewerController.goToDest(node.dest);
          }
        },
      );
    }
  }

  // ==========================================
  // External Sharing & Actions
  // ==========================================

  Future<void> _sharePdf() async {
    try {
      await Share.shareXFiles(
        [XFile(widget.path)],
        text: p.basename(widget.path),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share PDF: $e')),
        );
      }
    }
  }

  Future<void> _openExternally() async {
    try {
      final result = await OpenFilex.open(widget.path);
      if (result.type != ResultType.done && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.message.isNotEmpty
                  ? result.message
                  : 'No app available to open this PDF externally.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to open PDF externally: $e')),
        );
      }
    }
  }

  // ==========================================
  // Search Controls
  // ==========================================

  void _openSearch() {
    setState(() {
      _isSearchMode = true;
      _showChrome = true;
    });
    _searchFocusNode.requestFocus();
  }

  void _closeSearch() {
    _searchController.clear();
    _textSearcher.resetTextSearch();
    setState(() {
      _isSearchMode = false;
    });
  }

  void _performSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      _textSearcher.startTextSearch(trimmed, caseInsensitive: true);
    } else {
      _textSearcher.resetTextSearch();
    }
  }

  // ==========================================
  // Top Floating / Standard AppBar Builders
  // ==========================================

  Widget _buildTopOverlayBar(BuildContext context, double topPadding) {
    final theme = Theme.of(context);
    final isVisible = _showChrome || _isSearchMode || _isEditMode;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      top: isVisible ? 0 : -(topPadding + kToolbarHeight + 16),
      left: 0,
      right: 0,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: isVisible ? 1.0 : 0.0,
        child: Material(
          color: theme.colorScheme.surface.withValues(alpha: 0.94),
          elevation: 2,
          shadowColor: Colors.black26,
          child: SafeArea(
            bottom: false,
            child: _isSearchMode
                ? _buildSearchBarRow(context)
                : _buildStandardBarRow(context),
          ),
        ),
      ),
    );
  }

  Widget _buildStandardBarRow(BuildContext context) {
    final theme = Theme.of(context);

    return SizedBox(
      height: kToolbarHeight,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        p.basename(widget.path),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_isEditMode) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'EDIT',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (_pageCount > 0)
                  ValueListenableBuilder<int>(
                    valueListenable: _currentPageNotifier,
                    builder: (context, currentPage, _) {
                      return Text(
                        'Page $currentPage of $_pageCount',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: 'Search text',
            onPressed: _openSearch,
          ),
          IconButton(
            icon: Icon(
              _isEditMode ? Icons.check_circle : Icons.edit_outlined,
              color: _isEditMode ? theme.colorScheme.primary : null,
            ),
            tooltip: _isEditMode ? 'Exit Edit Mode' : 'Enter Edit Mode',
            onPressed: _toggleEditMode,
          ),
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Share PDF',
            onPressed: _sharePdf,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            tooltip: 'More actions',
            onSelected: (value) {
              switch (value) {
                case 'goto':
                  _showGoToPageDialog();
                  break;
                case 'bookmarks':
                  _showBookmarksSheet();
                  break;
                case 'fit_width':
                  _resetToFitWidth();
                  break;
                case 'text_select':
                  _toggleTextSelection();
                  break;
                case 'open_external':
                  _openExternally();
                  break;
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'goto',
                child: Row(
                  children: [
                    Icon(Icons.pin_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('Go to Page'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'bookmarks',
                child: Row(
                  children: [
                    Icon(Icons.bookmark_outline, size: 20),
                    SizedBox(width: 12),
                    Text('Bookmarks / Outline'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'fit_width',
                child: Row(
                  children: [
                    Icon(Icons.fit_screen_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('Fit to Width'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'text_select',
                child: Row(
                  children: [
                    Icon(
                      _isTextSelectionEnabled
                          ? Icons.check_box_outlined
                          : Icons.text_fields_outlined,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      _isTextSelectionEnabled
                          ? 'Disable Text Selection'
                          : 'Enable Text Selection',
                    ),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'open_external',
                child: Row(
                  children: [
                    Icon(Icons.open_in_new, size: 20),
                    SizedBox(width: 12),
                    Text('Open in external app'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBarRow(BuildContext context) {
    final matchesCount = _textSearcher.matches.length;
    final isSearching = _textSearcher.isSearching;

    return SizedBox(
      height: kToolbarHeight,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: 'Close search',
            onPressed: _closeSearch,
          ),
          Expanded(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search within PDF...',
                border: InputBorder.none,
              ),
              textInputAction: TextInputAction.search,
              onChanged: _performSearch,
              onSubmitted: _performSearch,
            ),
          ),
          if (isSearching)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (_searchController.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '$matchesCount found',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_up),
            tooltip: 'Previous match',
            onPressed: matchesCount > 0 ? () => _textSearcher.goToPrevMatch() : null,
          ),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down),
            tooltip: 'Next match',
            onPressed: matchesCount > 0 ? () => _textSearcher.goToNextMatch() : null,
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Clear',
            onPressed: () {
              _searchController.clear();
              _textSearcher.resetTextSearch();
            },
          ),
        ],
      ),
    );
  }

  // ==========================================
  // OneDrive-style Floating Bottom Dock & Page Pill
  // ==========================================

  Widget _buildFloatingBottomDock(BuildContext context, double bottomPadding) {
    final theme = Theme.of(context);
    final isVisible = _showChrome && !_isEditMode && _pageCount > 0;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      bottom: isVisible ? (bottomPadding + 14) : -96,
      left: 16,
      right: 16,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: isVisible ? 1.0 : 0.0,
        child: Center(
          child: Material(
            elevation: 6,
            shadowColor: Colors.black26,
            borderRadius: BorderRadius.circular(28),
            color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.96),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Tappable page indicator pill
                    ValueListenableBuilder<int>(
                      valueListenable: _currentPageNotifier,
                      builder: (context, currentPage, _) {
                        return InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: _showGoToPageDialog,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer
                                  .withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '$currentPage / $_pageCount',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.zoom_out, size: 20),
                      tooltip: 'Zoom out',
                      visualDensity: VisualDensity.compact,
                      onPressed: _zoomOut,
                    ),
                    ValueListenableBuilder<double>(
                      valueListenable: _zoomNotifier,
                      builder: (context, zoom, _) {
                        final percent = _fitScale > 0
                            ? ((zoom / _fitScale) * 100).round()
                            : 100;
                        return InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: _resetToFitWidth,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 6,
                            ),
                            child: Text(
                              '$percent%',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.zoom_in, size: 20),
                      tooltip: 'Zoom in',
                      visualDensity: VisualDensity.compact,
                      onPressed: _zoomIn,
                    ),
                    SizedBox(
                      height: 22,
                      child: VerticalDivider(
                        width: 10,
                        color: theme.dividerColor.withValues(alpha: 0.4),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.bookmark_outline, size: 20),
                      tooltip: 'Bookmarks / Outline',
                      visualDensity: VisualDensity.compact,
                      onPressed: _showBookmarksSheet,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.text_fields_outlined,
                        size: 20,
                        color: _isTextSelectionEnabled
                            ? theme.colorScheme.primary
                            : null,
                      ),
                      tooltip: 'Toggle text selection',
                      visualDensity: VisualDensity.compact,
                      onPressed: _toggleTextSelection,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImmersiveScrollBadge(BuildContext context, double bottomPadding) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: _showScrollPillNotifier,
      builder: (context, isScrolling, _) {
        final show = isScrolling && !_showChrome && !_isEditMode && _pageCount > 0;
        return IgnorePointer(
          ignoring: !show,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            opacity: show ? 1.0 : 0.0,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomPadding + 20),
                child: Material(
                  elevation: 3,
                  borderRadius: BorderRadius.circular(20),
                  color: theme.colorScheme.inverseSurface.withValues(alpha: 0.88),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    child: ValueListenableBuilder<int>(
                      valueListenable: _currentPageNotifier,
                      builder: (context, page, _) {
                        return Text(
                          'Page $page of $_pageCount',
                          style: TextStyle(
                            color: theme.colorScheme.onInverseSurface,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ==========================================
  // Edit Mode Bottom Panel
  // ==========================================

  Widget _buildEditModeBottomPanel(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.3)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 1. Selection header strip
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _selectedPages.isEmpty
                        ? 'Select pages from the strip below'
                        : '${_selectedPages.length} of $_pageCount page(s) selected',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: _selectAllPages,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Select All'),
                  ),
                  if (_selectedPages.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: _clearSelection,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('Clear'),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),

            // 2. Horizontal scrollable thumbnails strip
            SizedBox(
              height: 130,
              child: _document == null
                  ? const Center(child: CircularProgressIndicator())
                  : ValueListenableBuilder<int>(
                      valueListenable: _currentPageNotifier,
                      builder: (context, currentPage, _) {
                        return ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          itemCount: _pageCount,
                          itemBuilder: (context, index) {
                            final pageNumber = index + 1;
                            final isSelected = _selectedPages.contains(pageNumber);
                            final isCurrent = currentPage == pageNumber;

                            return Container(
                              width: 84,
                              margin: const EdgeInsets.symmetric(horizontal: 6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: isSelected
                                      ? theme.colorScheme.primary
                                      : isCurrent
                                          ? theme.colorScheme.tertiary
                                          : theme.dividerColor.withValues(alpha: 0.5),
                                  width: isSelected || isCurrent ? 2.5 : 1,
                                ),
                                color: theme.colorScheme.surfaceContainerHighest,
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  _togglePageSelection(pageNumber);
                                  _pdfViewerController.goToPage(
                                    pageNumber: pageNumber,
                                  );
                                },
                                child: Stack(
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: Center(
                                        child: PdfPageView(
                                          document: _document,
                                          pageNumber: pageNumber,
                                          maximumDpi: 80,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: 4,
                                      right: 4,
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? theme.colorScheme.primary
                                              : Colors.black.withValues(alpha: 0.35),
                                          shape: BoxShape.circle,
                                        ),
                                        padding: const EdgeInsets.all(2),
                                        child: Icon(
                                          isSelected
                                              ? Icons.check
                                              : Icons.circle_outlined,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      bottom: 4,
                                      left: 4,
                                      right: 4,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.65),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'Page $pageNumber',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
            const Divider(height: 1),

            // 3. Edit mode action buttons toolbar
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  _buildToolbarButton(
                    icon: Icons.pages_outlined,
                    label: 'Pages',
                    onPressed: _showPagesOverviewDialog,
                  ),
                  _buildToolbarButton(
                    icon: Icons.note_add_outlined,
                    label: 'Add',
                    onPressed: () => _showEditOperationUnavailable('Add Page'),
                  ),
                  _buildToolbarButton(
                    icon: Icons.delete_outline,
                    label: 'Delete',
                    color: theme.colorScheme.error,
                    onPressed: () => _showEditOperationUnavailable('Delete Page'),
                  ),
                  _buildToolbarButton(
                    icon: Icons.rotate_right_outlined,
                    label: 'Rotate',
                    onPressed: () => _showEditOperationUnavailable('Rotate Page'),
                  ),
                  const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                  _buildToolbarButton(
                    icon: Icons.pin_outlined,
                    label: 'Go to Page',
                    onPressed: _showGoToPageDialog,
                  ),
                  _buildToolbarButton(
                    icon: Icons.search,
                    label: 'Search',
                    onPressed: _openSearch,
                  ),
                  _buildToolbarButton(
                    icon: Icons.bookmark_outline,
                    label: 'Bookmark',
                    onPressed: _showBookmarksSheet,
                  ),
                  _buildToolbarButton(
                    icon: Icons.share_outlined,
                    label: 'Share',
                    onPressed: _sharePdf,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbarButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    Color? color,
  }) {
    final theme = Theme.of(context);
    final buttonColor = color ?? theme.colorScheme.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: buttonColor),
        label: Text(label, style: TextStyle(color: buttonColor, fontSize: 12)),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  // ==========================================
  // Main Build Method
  // ==========================================

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final mediaPadding = MediaQuery.paddingOf(context);
    final topInset = mediaPadding.top + kToolbarHeight + 10;
    final bottomInset = mediaPadding.bottom + 84;
    final viewerBg = isDark ? const Color(0xFF14161A) : const Color(0xFFF1F3F6);

    return Scaffold(
      backgroundColor: viewerBg,
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                PdfViewer.file(
                  widget.path,
                  controller: _pdfViewerController,
                  params: PdfViewerParams(
                    margin: 10.0,
                    backgroundColor: viewerBg,
                    pageDropShadow: BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                    // Free, low-friction inertial scrolling like OneDrive
                    interactionEndFrictionCoefficient: 0.05,
                    panAxis: _isZoomedIn ? PanAxis.free : PanAxis.vertical,
                    enableTextSelection: _isTextSelectionEnabled,
                    // Crisp, lightweight full-page rendering; zoomed areas still render sharp partial tiles
                    onePassRenderingScaleThreshold: 140 / 72,
                    getPageRenderingScale: (context, page, controller, estimatedScale) {
                      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
                      var scale = (dpr * 1.05).clamp(1.3, 2.0);
                      final maxDim = math.max(page.width, page.height);
                      if (maxDim > 0 && maxDim * scale > 2000) {
                        scale = 2000 / maxDim;
                      }
                      return scale;
                    },
                    maxImageBytesCachedOnMemory: 192 * 1024 * 1024,
                    verticalCacheExtent: 1.8,
                    horizontalCacheExtent: 0.4,
                    layoutPages: (pages, params) {
                      final maxWidth =
                          pages.fold(0.0, (w, page) => math.max(w, page.width)) +
                              params.margin * 2;
                      final pageLayouts = <Rect>[];
                      double y = topInset;
                      for (final page in pages) {
                        pageLayouts.add(
                          Rect.fromLTWH(
                            (maxWidth - page.width) / 2,
                            y,
                            page.width,
                            page.height,
                          ),
                        );
                        y += page.height + params.margin;
                      }
                      y += bottomInset;
                      return PdfPageLayout(
                        pageLayouts: pageLayouts,
                        documentSize: Size(maxWidth, y),
                      );
                    },
                    linkHandlerParams: PdfLinkHandlerParams(
                      onLinkTap: _handlePdfLinkTap,
                    ),
                    pagePaintCallbacks: [
                      _textSearcher.pageTextMatchPaintCallback,
                    ],
                    viewerOverlayBuilder: (context, size, handleLinkTap) => [
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTapUp: (details) {
                          if (!handleLinkTap(details.localPosition)) {
                            _toggleChrome();
                          }
                        },
                        onDoubleTapDown: (details) {
                          _doubleTapGlobalPos = details.globalPosition;
                        },
                        onDoubleTap: _handleDoubleTapZoom,
                        child: IgnorePointer(
                          child: SizedBox(
                            width: size.width,
                            height: size.height,
                          ),
                        ),
                      ),
                      if (_pageCount > 1)
                        _OneDriveScrollThumb(
                          controller: _pdfViewerController,
                          topClearance: topInset + 4,
                          bottomClearance:
                              _isEditMode ? 12 : (mediaPadding.bottom + 80),
                          onDragActivity: _pulseScrollPill,
                        ),
                    ],
                    onViewerReady: (document, controller) {
                      _fitScale = controller.coverScale;
                      _zoomNotifier.value = controller.currentZoom;
                      _currentPageNotifier.value = controller.pageNumber ?? 1;
                      setState(() {
                        _document = document;
                        _pageCount = document.pages.length;
                        _isZoomedIn = controller.currentZoom > _fitScale * 1.06;
                      });
                      _loadOutlineIfNeeded();
                    },
                    onPageChanged: (pageNumber) {
                      final nextPage = pageNumber ?? 1;
                      if (_currentPageNotifier.value != nextPage) {
                        _currentPageNotifier.value = nextPage;
                      }
                      _pulseScrollPill();
                    },
                    loadingBannerBuilder: (context, bytesDownloaded, totalBytes) =>
                        const Center(child: CircularProgressIndicator()),
                    errorBannerBuilder: (context, error, stackTrace, documentRef) =>
                        Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline, size: 48, color: Colors.red),
                            const SizedBox(height: 12),
                            Text(
                              'Error loading PDF: $error',
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Top collapsing AppBar / Search Bar overlay
                _buildTopOverlayBar(context, mediaPadding.top),

                // Search status chip overlay when search is active
                if (_isSearchMode &&
                    !_textSearcher.isSearching &&
                    _textSearcher.matches.isNotEmpty)
                  Positioned(
                    top: mediaPadding.top + kToolbarHeight + 10,
                    right: 14,
                    child: Material(
                      elevation: 4,
                      borderRadius: BorderRadius.circular(16),
                      color: theme.colorScheme.inverseSurface,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          '${_textSearcher.matches.length} matches found',
                          style: TextStyle(
                            color: theme.colorScheme.onInverseSurface,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),

                // Compact page badge shown briefly while scrolling in fullscreen
                _buildImmersiveScrollBadge(context, mediaPadding.bottom),

                // Floating OneDrive-style bottom dock
                _buildFloatingBottomDock(context, mediaPadding.bottom),
              ],
            ),
          ),

          // Edit Mode Bottom Panel
          if (_isEditMode) _buildEditModeBottomPanel(context),
        ],
      ),
    );
  }
}

/// Draggable right-edge scroll thumb with a live floating page bubble while scrubbing.
class _OneDriveScrollThumb extends StatefulWidget {
  final PdfViewerController controller;
  final double topClearance;
  final double bottomClearance;
  final VoidCallback onDragActivity;

  const _OneDriveScrollThumb({
    required this.controller,
    required this.topClearance,
    required this.bottomClearance,
    required this.onDragActivity,
  });

  @override
  State<_OneDriveScrollThumb> createState() => _OneDriveScrollThumbState();
}

class _OneDriveScrollThumbState extends State<_OneDriveScrollThumb> {
  bool _isDragging = false;
  double _dragStartThumbTop = 0;

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.isReady) return const SizedBox.shrink();

    final view = widget.controller.visibleRect;
    final all = widget.controller.documentSize;
    final maxScroll = all.height - view.height;
    if (maxScroll <= 1.0) return const SizedBox.shrink();

    final viewHeight = widget.controller.viewSize.height;
    const double thumbWidth = 34;
    const double thumbHeight = 46;
    final minTop = widget.topClearance;
    final maxTop = math.max(minTop, viewHeight - widget.bottomClearance - thumbHeight);
    final trackSpan = math.max(1.0, maxTop - minTop);

    final fraction = (view.top / maxScroll).clamp(0.0, 1.0);
    final thumbTop = minTop + fraction * trackSpan;
    final theme = Theme.of(context);
    final pageNum = widget.controller.pageNumber ?? 1;
    final pageCount = widget.controller.pageCount;

    return Positioned(
      right: 6,
      top: thumbTop,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isDragging) ...[
            Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(16),
              color: theme.colorScheme.inverseSurface,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Text(
                  'Page $pageNum of $pageCount',
                  style: TextStyle(
                    color: theme.colorScheme.onInverseSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          GestureDetector(
            onVerticalDragStart: (details) {
              setState(() => _isDragging = true);
              _dragStartThumbTop = thumbTop - details.globalPosition.dy;
              widget.onDragActivity();
            },
            onVerticalDragUpdate: (details) {
              final nextTop = (_dragStartThumbTop + details.globalPosition.dy)
                  .clamp(minTop, maxTop);
              final nextFraction = ((nextTop - minTop) / trackSpan).clamp(0.0, 1.0);
              final targetDocTop = nextFraction * maxScroll;
              final m = widget.controller.value.clone();
              m.y = -targetDocTop;
              widget.controller.value = m;
              widget.onDragActivity();
            },
            onVerticalDragEnd: (_) {
              setState(() => _isDragging = false);
              widget.onDragActivity();
            },
            onVerticalDragCancel: () {
              setState(() => _isDragging = false);
            },
            child: Material(
              elevation: _isDragging ? 6 : 3,
              shadowColor: Colors.black26,
              color: _isDragging
                  ? theme.colorScheme.primary
                  : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(18),
              child: SizedBox(
                width: thumbWidth,
                height: thumbHeight,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.unfold_more,
                      size: 16,
                      color: _isDragging
                          ? theme.colorScheme.onPrimary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    Text(
                      '$pageNum',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: _isDragging
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
