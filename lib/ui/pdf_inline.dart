import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfx/pdfx.dart';

import '../data/app_log.dart';
import '../data/attachment_store.dart';
import 'pdf_collapse.dart';
import 'theme.dart';

class PdfInline extends StatefulWidget {
  const PdfInline({
    super.key,
    required this.store,
    required this.id,
    required this.ordinal,
  });

  final AttachmentStore store;
  final String id;
  final int ordinal;

  @override
  State<PdfInline> createState() => _PdfInlineState();
}

class _PdfInlineState extends State<PdfInline> {
  List<Uint8List?> _pages = const [];
  List<Size> _sizes = const [];
  bool _failed = false;
  bool _loading = false;
  double _passWidth = 0;
  int _loadSeq = 0;
  Timer? _reloadTimer;

  @override
  void dispose() {
    _loadSeq++;
    _reloadTimer?.cancel();
    super.dispose();
  }

  Future<void> _load(double width) async {
    if (width <= 0 || _loading) {
      return;
    }
    final seq = ++_loadSeq;
    _loading = true;
    _passWidth = width;
    final sw = Stopwatch()..start();
    try {
      final bytes = await widget.store.read(widget.id);
      AppLog.write(
          'pdfinline read, ms: ${sw.elapsedMilliseconds}, bytes: ${bytes?.length}');
      if (!mounted || seq != _loadSeq) {
        return;
      }
      if (bytes == null) {
        setState(() => _failed = true);
        return;
      }
      final doc = await PdfDocument.openData(bytes);
      if (!mounted || seq != _loadSeq) {
        await doc.close();
        return;
      }
      final count = doc.pagesCount;
      if (count == 0) {
        await doc.close();
        if (mounted && seq == _loadSeq) {
          setState(() => _failed = true);
        }
        return;
      }
      final sizes = <Size>[];
      for (var i = 1; i <= count; i++) {
        final page = await doc.getPage(i);
        sizes.add(Size(page.width, page.height));
        await page.close();
        if (!mounted || seq != _loadSeq) {
          await doc.close();
          return;
        }
      }
      setState(() {
        _sizes = sizes;
        _pages =
            _pages.length == count ? _pages : List<Uint8List?>.filled(count, null);
      });
      final dpr = MediaQuery.devicePixelRatioOf(context);
      for (var i = 0; i < count; i++) {
        final page = await doc.getPage(i + 1);
        final targetWidth = width * dpr;
        final targetHeight = targetWidth * page.height / page.width;
        final rendered = await page.render(
          width: targetWidth,
          height: targetHeight,
          backgroundColor: '#FFFFFF',
          format: PdfPageImageFormat.png,
        );
        await page.close();
        if (!mounted || seq != _loadSeq) {
          await doc.close();
          return;
        }
        if (rendered != null) {
          setState(() {
            _pages = [..._pages]..[i] = rendered.bytes;
          });
        }
      }
      await doc.close();
      AppLog.write(
          'pdfinline done, ms: ${sw.elapsedMilliseconds}, pages: $count, width: ${width.round()}');
    } catch (_) {
      AppLog.write('pdfinline fail, ms: ${sw.elapsedMilliseconds}');
      if (mounted && seq == _loadSeq) {
        setState(() {
          if (_pages.every((p) => p == null)) {
            _failed = true;
          }
        });
      }
    } finally {
      if (seq == _loadSeq) {
        _loading = false;
        if (mounted) {
          setState(() {});
        }
      }
    }
  }

  Widget _pageBox(double width, int index, InkTokens t) {
    final bytes = index < _pages.length ? _pages[index] : null;
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radiusSm),
        child: Image.memory(bytes, fit: BoxFit.fitWidth, gaplessPlayback: true),
      );
    }
    final size = _sizes[index];
    return Container(
      height: width * size.height / size.width,
      decoration: BoxDecoration(
        color: t.surfaceAlt,
        borderRadius: BorderRadius.circular(radiusMd),
        border: Border.all(color: t.hairline),
      ),
      child: index == 0
          ? const Center(child: CircularProgressIndicator())
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (pdfCollapsedOf(context, widget.id)) {
      return const SizedBox.shrink();
    }
    final t = inkOf(context);
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      if (!_failed && _sizes.isEmpty && !_loading) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _load(width));
      } else if (!_failed && _sizes.isNotEmpty && _passWidth != width) {
        _reloadTimer?.cancel();
        _reloadTimer = Timer(const Duration(milliseconds: 250), () {
          if (mounted) {
            _load(width);
          }
        });
      }
      if (_failed) {
        return const SizedBox.shrink();
      }
      if (_sizes.isEmpty) {
        return Container(
          height: 160,
          decoration: BoxDecoration(
            color: t.surfaceAlt,
            borderRadius: BorderRadius.circular(radiusMd),
            border: Border.all(color: t.hairline),
          ),
          child: const Center(child: CircularProgressIndicator()),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _sizes.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: spaceSm),
              child: _pageBox(width, i, t),
            ),
        ],
      );
    });
  }
}