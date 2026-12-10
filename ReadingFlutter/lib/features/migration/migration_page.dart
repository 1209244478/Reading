import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/migration_service.dart';

/// 旧版数据迁移页：选择旧 App 导出的 comic_database / wheel_database 文件，
/// 合并进新版 SQLite。文件不存在时跳过并给出统计。
class MigrationPage extends ConsumerStatefulWidget {
  const MigrationPage({super.key});

  @override
  ConsumerState<MigrationPage> createState() => _MigrationPageState();
}

class _MigrationPageState extends ConsumerState<MigrationPage> {
  String? _comicDbPath;
  String? _wheelDbPath;
  bool _migrating = false;
  Map<String, dynamic>? _result;
  String? _error;

  Future<void> _pickComicDb() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['db', 'sqlite', ''],
      dialogTitle: '选择旧版 comic_database 文件',
    );
    if (result != null && result.files.isNotEmpty) {
      setState(() {
        _comicDbPath = result.files.single.path;
        _error = null;
      });
    }
  }

  Future<void> _pickWheelDb() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      dialogTitle: '选择旧版 wheel_database 文件',
    );
    if (result != null && result.files.isNotEmpty) {
      setState(() {
        _wheelDbPath = result.files.single.path;
        _error = null;
      });
    }
  }

  Future<void> _migrate() async {
    if (_comicDbPath == null && _wheelDbPath == null) {
      setState(() => _error = '请至少选择一个旧数据库文件');
      return;
    }
    setState(() {
      _migrating = true;
      _error = null;
      _result = null;
    });
    try {
      final summary = <String, dynamic>{};
      if (_comicDbPath != null) {
        final r = await MigrationService.instance.migrateComicDb(_comicDbPath!);
        summary.addAll(r);
      }
      if (_wheelDbPath != null) {
        final r = await MigrationService.instance.migrateWheelDb(_wheelDbPath!);
        summary['wheels'] = r['wheels'];
        final warnings = (summary['warnings'] as List?) ?? [];
        warnings.addAll((r['warnings'] as List?) ?? []);
      }
      if (mounted) setState(() => _result = summary);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _migrating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('导入旧版数据')),
      body: ListView(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('迁移说明', style: theme.textTheme.titleLarge),
                  const SizedBox(height: AppTokens.spaceSm),
                  Text(
                    '旧版 Android App 的数据存放在应用私有目录，系统不允许直接读取。'
                    '请先用 root/备份工具导出 comic_database 与 wheel_database 文件，'
                    '再在此选择。迁移会跳过源文件已丢失的漫画。',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppTokens.spaceMd),
          _FileTile(
            title: '书库数据库',
            subtitle: 'comic_database（合集 + 漫画 + 阅读进度）',
            path: _comicDbPath,
            onPick: _pickComicDb,
          ),
          const SizedBox(height: AppTokens.spaceSm),
          _FileTile(
            title: '转盘数据库',
            subtitle: 'wheel_database（转盘配置）',
            path: _wheelDbPath,
            onPick: _pickWheelDb,
          ),
          const SizedBox(height: AppTokens.spaceLg),
          FilledButton.icon(
            onPressed: _migrating ? null : _migrate,
            icon: _migrating
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.import_export),
            label: Text(_migrating ? '正在迁移…' : '开始迁移'),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppTokens.spaceMd),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          if (_result != null) ...[
            const SizedBox(height: AppTokens.spaceMd),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(AppTokens.spaceMd),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('迁移完成', style: theme.textTheme.titleMedium),
                    const SizedBox(height: AppTokens.spaceSm),
                    Text('合集：${_result!['collections'] ?? 0} 个'),
                    Text('漫画：${_result!['comics'] ?? 0} 本'),
                    Text('转盘：${_result!['wheels'] ?? 0} 个'),
                    Text('跳过：${_result!['skipped'] ?? 0} 个'),
                    const SizedBox(height: AppTokens.spaceSm),
                    ...((_result!['warnings'] as List?) ?? [])
                        .map((w) => Text('• $w', style: theme.textTheme.bodySmall)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile({
    required this.title,
    required this.subtitle,
    required this.path,
    required this.onPick,
  });

  final String title;
  final String subtitle;
  final String? path;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        path != null ? Icons.check_circle : Icons.insert_drive_file_outlined,
        color: path != null ? Colors.green : null,
      ),
      title: Text(title),
      subtitle: Text(path != null ? path! : subtitle, maxLines: 1),
      trailing: TextButton(onPressed: onPick, child: const Text('选择')),
      onTap: onPick,
    );
  }
}
