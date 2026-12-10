import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';
import 'multicast_lock.dart';

/// 投屏设备选择页：扫描 DLNA + WrzCast 设备，选择后跳回播放器投屏。
class CastDevicePage extends ConsumerStatefulWidget {
  const CastDevicePage({
    super.key,
    required this.mediaPath,
    required this.title,
    this.positionMs = 0,
  });

  final String mediaPath;
  final String title;
  final int positionMs;

  @override
  ConsumerState<CastDevicePage> createState() => _CastDevicePageState();
}

class _CastDevicePageState extends ConsumerState<CastDevicePage> {
  List<Map<String, dynamic>> _devices = [];
  Timer? _pollTimer;
  bool _scanning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  void _startScan() {
    final core = ref.read(coreProvider);
    if (!core.castAvailable) {
      setState(() => _error = 'Rust 内核未加载，投屏不可用。请先编译原生库。');
      return;
    }
    // SSDP M-SEARCH 发往 239.255.255.250:1900，Android 上必须持有组播锁，
    // 否则内核发包直接失败——这是「原应用能搜到、Flutter 版搜不到」的主因之一。
    unawaited(MulticastLock.acquire());
    if (!core.castStartDiscovery()) {
      setState(() => _error = '设备扫描启动失败');
      return;
    }
    setState(() => _scanning = true);
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final devices = ref.read(coreProvider).castDevices();
      if (mounted) setState(() => _devices = devices);
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    ref.read(coreProvider).castStopDiscovery();
    unawaited(MulticastLock.release());
    super.dispose();
  }

  Future<void> _selectDevice(Map<String, dynamic> device) async {
    final core = ref.read(coreProvider);
    final deviceId = device['id'] as String;
    if (!core.castSelect(deviceId)) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('选择设备失败')));
      }
      return;
    }

    final filePath = widget.mediaPath;
    final port = core.castStartStream(port: 0, filePath: filePath);
    if (port == null) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法启动本地视频服务')));
      }
      return;
    }
    final ip = await core.localIp();
    if (ip == null) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法获取局域网 IP')));
      }
      core.castStopStream();
      return;
    }
    final uri = 'http://$ip:$port/';
    final ok = core.castLaunch({
      'uri': uri,
      'title': widget.title,
      'position_ms': widget.positionMs,
    });
    if (!mounted) return;
    if (ok) {
      context.pop(true); // 返回播放器，通知已投屏
    } else {
      core.castStopStream();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('投屏失败，请检查设备')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择投屏设备'),
        actions: [
          if (_scanning)
            Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: theme.colorScheme.primary),
              ),
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(AppTokens.spaceLg),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : _devices.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cast_outlined, size: 72),
                      const SizedBox(height: AppTokens.spaceMd),
                      const Text('正在搜索设备…'),
                      const SizedBox(height: AppTokens.spaceSm),
                      Text(
                        '请确保电视/接收端与本机在同一 Wi-Fi\nDLNA 设备需开启「投屏接收」',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(AppTokens.spaceMd),
                  itemCount: _devices.length,
                  itemBuilder: (context, index) {
                    final device = _devices[index];
                    final protocol = device['protocol'] as String? ?? '';
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          protocol == 'dlna' ? Icons.tv : Icons.cast_connected,
                          color: protocol == 'dlna'
                              ? theme.colorScheme.primary
                              : theme.colorScheme.tertiary,
                        ),
                        title: Text(device['name'] as String? ?? '未知设备'),
                        subtitle: Text(
                          '${protocol == 'dlna' ? 'DLNA' : 'WrzCast'} · ${device['host'] ?? ''}',
                        ),
                        trailing: TextButton(
                          onPressed: () => _selectDevice(device),
                          child: const Text('投屏'),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
