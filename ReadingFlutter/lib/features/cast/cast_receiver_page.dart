import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_tokens.dart';
import 'cast_receiver_service.dart';

/// 接收投屏设置页：接收端已由全局服务托管，本页只展示状态并允许开关/改名。
class CastReceiverPage extends ConsumerStatefulWidget {
  const CastReceiverPage({super.key});

  @override
  ConsumerState<CastReceiverPage> createState() => _CastReceiverPageState();
}

class _CastReceiverPageState extends ConsumerState<CastReceiverPage> {
  late final TextEditingController _nameController;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: '妙妙小工具');
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 每 2 秒由全局服务轮询刷新 UI，这里只读取快照。
    final service = ref.watch(castReceiverServiceProvider);
    final info = service.info;
    final running = service.running;
    final state = info?['state'] as String? ?? 'STOPPED';
    final uri = info?['uri'] as String? ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('接收投屏')),
      body: ListView(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('投屏接收端（WrzCast + DLNA）',
                      style: theme.textTheme.titleLarge),
                  const SizedBox(height: AppTokens.spaceSm),
                  Text(
                    '接收端在 App 启动时自动开启，切到其它页面或后台仍可接收。'
                    '同一局域网内的其他设备可直接搜索到本机并投屏。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppTokens.spaceMd),
                  TextField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: '设备名称',
                      border: OutlineInputBorder(),
                    ),
                    enabled: !running,
                  ),
                  const SizedBox(height: AppTokens.spaceMd),
                  FilledButton.icon(
                    onPressed: () async {
                      await service.setEnabled(!running,
                          name: _nameController.text);
                      if (mounted) setState(() {});
                    },
                    icon: Icon(running ? Icons.stop : Icons.play_arrow),
                    label: Text(running ? '关闭接收（全局）' : '开启接收（全局）'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('运行状态', style: theme.textTheme.titleMedium),
                  const SizedBox(height: AppTokens.spaceSm),
                  _InfoRow(label: '接收端', value: running ? '运行中' : '已关闭'),
                  _InfoRow(
                      label: 'WrzCast 端口',
                      value: service.port?.toString() ?? '—'),
                  _InfoRow(
                    label: 'DLNA 端口',
                    value: ((info?['dlna_port'] as num?)?.toInt() ?? 0) > 0
                        ? (info!['dlna_port'] as num).toString()
                        : '—',
                  ),
                  _InfoRow(
                    label: '描述地址',
                    value: (info?['dlna_location'] as String?) ?? '—',
                  ),
                  _InfoRow(label: '传输状态', value: state),
                  _InfoRow(label: '当前媒体', value: uri.isEmpty ? '无' : uri),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Text(
            '说明：接收端同时提供 WrzCast 与 DLNA MediaRenderer 服务，'
            '由全局服务在 App 生命周期内持续运行。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 80,
              child: Text(label, style: Theme.of(context).textTheme.bodySmall)),
          Expanded(
              child:
                  Text(value, style: Theme.of(context).textTheme.bodyMedium)),
        ],
      ),
    );
  }
}
