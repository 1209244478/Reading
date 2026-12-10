import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';
import '../../data/repositories.dart';
import '../collection/collection_detail_page.dart' show comicsProvider;
import '../shelf/shelf_page.dart' show collectionsProvider;

/// 远程扫码导入页：启动 Rust 局域网上传服务，显示二维码，
/// 电脑浏览器扫码后上传 zip/视频，App 轮询目录自动导入书库。
class RemoteImportPage extends ConsumerStatefulWidget {
  const RemoteImportPage({
    super.key,
    required this.collectionId,
    this.collectionName = '当前合集',
  });

  final int collectionId;
  final String collectionName;

  @override
  ConsumerState<RemoteImportPage> createState() => _RemoteImportPageState();
}

class _RemoteImportPageState extends ConsumerState<RemoteImportPage> {
  String? _url;
  List<String> _urls = const <String>[];
  bool _starting = true;
  String? _error;
  final List<String> _received = [];
  Timer? _pollTimer;
  Directory? _saveDir;
  final Set<String> _knownFiles = {};

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/remote_import');
      if (!await dir.exists()) await dir.create(recursive: true);
      _saveDir = dir;
      _knownFiles.addAll(
          (await dir.list().toList()).whereType<File>().map((f) => f.path));

      final info = await ref
          .read(coreProvider)
          .startUploadServer(port: 0, saveDir: dir.path);
      if (!mounted) return;
      if (info == null) {
        setState(() {
          _starting = false;
          _error = 'Rust 内核未加载，远程导入不可用。请先编译原生库。';
        });
        return;
      }
      final ip = info['ip'] as String;
      final port = info['port'] as int;
      // Rust 的 UDP 选路可能拿到蜂窝网卡地址，扫码设备就访问不到。
      // 列出所有网卡地址（Wi-Fi 优先），让用户可以切换二维码指向的地址。
      final candidates = await _candidateIps(ip);
      if (!mounted) return;
      setState(() {
        _urls =
            candidates.map((candidate) => 'http://$candidate:$port/').toList();
        _url = _urls.first;
        _starting = false;
      });
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _error = e.toString();
      });
    }
  }

  /// 列出全部 IPv4 候选地址，Wi-Fi 网卡优先；Rust 探测到的地址始终排第一。
  Future<List<String>> _candidateIps(String detected) async {
    final result = <String>[detected];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final scored = <MapEntry<String, int>>[];
      for (final nic in interfaces) {
        final name = nic.name.toLowerCase();
        final isWifi = name.contains('wlan') ||
            name.contains('wifi') ||
            name.contains('wi-fi');
        for (final address in nic.addresses) {
          if (address.isLoopback || address.address.startsWith('169.254')) {
            continue;
          }
          scored.add(MapEntry(address.address, isWifi ? 0 : 1));
        }
      }
      scored.sort((a, b) => a.value.compareTo(b.value));
      for (final entry in scored) {
        if (!result.contains(entry.key)) result.add(entry.key);
      }
    } catch (_) {
      // 某些平台不允许枚举网卡时，保留 Rust 探测到的地址即可。
    }
    return result;
  }

  /// 轮询接收目录，发现新文件就导入书库。
  Future<void> _poll() async {
    final dir = _saveDir;
    if (dir == null) return;
    final files = (await dir.list().toList()).whereType<File>();
    for (final file in files) {
      if (_knownFiles.contains(file.path)) continue;
      _knownFiles.add(file.path);
      final stat = await file.stat();
      // 文件大小在 1 秒内稳定才导入（避免导入到一半的文件）
      await Future.delayed(const Duration(seconds: 1));
      final stat2 = await file.stat();
      if (stat2.size != stat.size) {
        _knownFiles.remove(file.path);
        continue;
      }
      final type = _fileTypeOf(file.path);
      await ref.read(libraryRepositoryProvider).importDownloadedFile(
            collectionId: widget.collectionId,
            path: file.path,
            name: file.uri.pathSegments.last,
            fileType: type,
            sourceUrl: 'remote-import',
          );
      // 关键：入库后必须让合集列表与详情刷新，否则返回合集看不到新文件。
      ref.invalidate(comicsProvider(widget.collectionId));
      ref.invalidate(collectionsProvider);
      if (mounted) {
        setState(() => _received.add(file.uri.pathSegments.last));
      }
    }
  }

  String _fileTypeOf(String path) {
    final n = path.toLowerCase();
    if (n.endsWith('.pdf')) return 'pdf';
    if (n.endsWith('.epub') || n.endsWith('.mobi')) return 'epub';
    if (['.mp4', '.mkv', '.avi', '.mov', '.webm', '.flv', '.ts', '.m4v']
        .any(n.endsWith)) {
      return 'video';
    }
    if (['.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7'].any(n.endsWith)) {
      return 'archive';
    }
    return 'image';
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    ref.read(coreProvider).stopUploadServer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('远程导入')),
      body: _starting
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppTokens.spaceLg),
                    child: Text(_error!, textAlign: TextAlign.center),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(AppTokens.spaceLg),
                  child: Center(
                    child: Column(
                      children: [
                        Text('扫码上传', style: theme.textTheme.headlineMedium),
                        const SizedBox(height: AppTokens.spaceSm),
                        Text(
                          '用电脑或手机浏览器扫描下方二维码，选择 zip / 视频等文件上传。\n'
                          '收到后会自动导入到合集「${widget.collectionName}」，返回合集即可看到。\n'
                          '请确保设备连接同一个 Wi-Fi。',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppTokens.spaceLg),
                        QrImageView(
                          data: _url ?? '',
                          version: QrVersions.auto,
                          size: 220,
                          backgroundColor: Colors.white,
                        ),
                        const SizedBox(height: AppTokens.spaceMd),
                        SelectableText(
                          _url ?? '',
                          style: theme.textTheme.titleMedium,
                        ),
                        if (_urls.length > 1) ...[
                          const SizedBox(height: AppTokens.spaceSm),
                          Text('如果扫码后打不开，换一个地址再扫：',
                              style: theme.textTheme.bodySmall),
                          Wrap(
                            spacing: 8,
                            children: [
                              for (final url in _urls)
                                FilterChip(
                                  label: Text(url),
                                  selected: url == _url,
                                  onSelected: (_) => setState(() => _url = url),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: AppTokens.spaceXl),
                        if (_received.isEmpty)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                              const SizedBox(width: AppTokens.spaceSm),
                              const Text('等待上传…'),
                            ],
                          )
                        else
                          Column(
                            children: [
                              Text('已导入到「${widget.collectionName}」：'),
                              ..._received.map((name) => ListTile(
                                    leading:
                                        const Icon(Icons.check_circle_outline),
                                    title: Text(name),
                                  )),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
    );
  }
}
