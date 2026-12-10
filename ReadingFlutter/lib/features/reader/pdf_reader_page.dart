import 'package:flutter/material.dart';
import 'package:flutter_pdfview/flutter_pdfview.dart';

import '../../core/theme/app_tokens.dart';

/// PDF 阅读器 V2：基于 flutter_pdfview（Android/iOS 原生渲染）。
/// TV 端同样可用，遥控器可点击缩放按钮。
class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({super.key, required this.path, required this.title});

  final String path;
  final String title;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  int _pages = 0;
  int _current = 0;
  bool _ready = false;
  String? _error;
  PDFViewController? _controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (_ready) ...[
            IconButton(
              tooltip: '上一页',
              icon: const Icon(Icons.chevron_left),
              onPressed: _current > 0 ? () => _controller?.setPage(_current - 1) : null,
            ),
            Center(child: Text('${_current + 1}/$_pages')),
            IconButton(
              tooltip: '下一页',
              icon: const Icon(Icons.chevron_right),
              onPressed: _current < _pages - 1 ? () => _controller?.setPage(_current + 1) : null,
            ),
          ],
        ],
      ),
      body: Stack(
        children: [
          PDFView(
            filePath: widget.path,
            enableSwipe: true,
            swipeHorizontal: true,
            autoSpacing: false,
            pageFling: true,
            onRender: (pages) => setState(() {
              _pages = pages ?? 0;
              _ready = true;
            }),
            onError: (error) => setState(() => _error = error.toString()),
            onPageError: (page, error) => setState(() => _error = '$page: $error'),
            onViewCreated: (controller) => setState(() => _controller = controller),
            onPageChanged: (page, _) => setState(() => _current = page ?? 0),
          ),
          if (!_ready && _error == null)
            const Center(child: CircularProgressIndicator()),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(AppTokens.spaceLg),
                child: Text('PDF 打开失败：$_error', textAlign: TextAlign.center),
              ),
            ),
        ],
      ),
    );
  }
}
