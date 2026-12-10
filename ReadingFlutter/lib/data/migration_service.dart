import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import 'database.dart';

/// V3 旧版数据迁移：从旧 App 的 Room 数据库文件读取并写入新版库。
///
/// 旧库：
/// - comic_database v5 → collections / comics
/// - wheel_database v2 → wheels
///
/// 注意：Room 的 @Entity 列名与 Java 字段同名（camelCase），新版用 snake_case，需逐字段映射。
/// 旧 App 私有目录不可直接访问，需用户导出 .db 文件后选择。
class MigrationService {
  MigrationService._();
  static final MigrationService instance = MigrationService._();

  Future<Database> get _dst => AppDatabase.instance.database;

  /// 从旧 comic_database 文件迁移合集与漫画。
  Future<Map<String, dynamic>> migrateComicDb(String sourcePath) async {
    if (!File(sourcePath).existsSync()) {
      throw const FormatException('旧数据库文件不存在');
    }
    final src = await openReadOnlyDatabase(sourcePath);
    final dst = await _dst;
    try {
      var collectionCount = 0;
      var comicCount = 0;
      var skipped = 0;
      final warnings = <String>[];

      // 1. 合集
      final oldCollections = await src.query('collections');
      for (final row in oldCollections) {
        final name = row['name'] as String?;
        if (name == null || name.isEmpty) continue;
        await dst.insert('collections', {
          'name': name,
          'created_at': row['createdAt'] as int? ?? DateTime.now().millisecondsSinceEpoch,
          'cache_size': row['cacheSize'] as int? ?? 0,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        collectionCount++;
      }

      // 2. 漫画（含文件存在性校验）
      final oldComics = await src.query('comics');
      for (final row in oldComics) {
        final path = row['path'] as String?;
        if (path == null || path.isEmpty) {
          skipped++;
          continue;
        }
        final exists = File(path).existsSync() || Directory(path).existsSync();
        if (!exists) {
          skipped++;
          continue; // 文件已丢失，跳过
        }
        await dst.insert('comics', {
          'collection_id': row['collectionId'],
          'title': row['title'] as String? ?? path.split('/').last,
          'path': path,
          'cover_path': row['coverPath'] as String? ?? '',
          'file_type': row['fileType'] as String? ?? 'image',
          'total': row['total'] as int? ?? 0,
          'read_progress': row['readProgress'] as int? ?? 0,
          'video_position': row['videoPosition'] as int? ?? 0,
          'last_read': row['lastRead'] as int? ?? DateTime.now().millisecondsSinceEpoch,
          'horizontal': row['horizontal'] as int? ?? 1,
          'auto_play': row['autoPlay'] as int? ?? 3000,
          'is_compressed': row['isCompressed'] as int? ?? 0,
          'source_url': '',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        comicCount++;
      }
      if (skipped > 0) {
        warnings.add('$skipped 个漫画因文件不存在被跳过');
      }
      return {
        'collections': collectionCount,
        'comics': comicCount,
        'skipped': skipped,
        'warnings': warnings,
      };
    } finally {
      await src.close();
    }
  }

  /// 从旧 wheel_database 文件迁移转盘。
  Future<Map<String, dynamic>> migrateWheelDb(String sourcePath) async {
    if (!File(sourcePath).existsSync()) {
      throw const FormatException('旧数据库文件不存在');
    }
    final src = await openReadOnlyDatabase(sourcePath);
    final dst = await _dst;
    try {
      final tables = await src.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='wheels'",
      );
      if (tables.isEmpty) {
        return {'wheels': 0, 'warnings': ['旧库中未找到 wheels 表']};
      }
      final oldWheels = await src.query('wheels');
      var count = 0;
      final warnings = <String>[];
      for (final row in oldWheels) {
        try {
          final options = _mapOldOptions(row['options']);
          if (options.isEmpty) continue;
          await dst.insert('wheels', {
            'title': row['title'] as String? ?? '我的转盘',
            'emoji': '',
            'options_json': jsonEncode(options),
            'spin_seconds': 4,
            'created_at': DateTime.now().millisecondsSinceEpoch,
          });
          count++;
        } catch (e) {
          warnings.add('转盘「${row['title']}」解析失败: $e');
        }
      }
      return {'wheels': count, 'warnings': warnings};
    } finally {
      await src.close();
    }
  }

  /// 旧 Option 结构 → 新版 {label, weight}。
  /// 兼容三种存储：BLOB(Gson bytes) / TEXT(JSON) / 已解析 List。
  List<Map<String, dynamic>> _mapOldOptions(dynamic raw) {
    if (raw == null) return [];
    List<dynamic> list;
    if (raw is List) {
      list = raw;
    } else if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        list = decoded is List ? decoded : [];
      } catch (_) {
        return [];
      }
    } else if (raw is List<int>) {
      try {
        final decoded = jsonDecode(utf8.decode(raw));
        list = decoded is List ? decoded : [];
      } catch (_) {
        return [];
      }
    } else {
      return [];
    }

    final result = <Map<String, dynamic>>[];
    for (final item in list) {
      if (item is! Map) continue;
      final label = item['name'] ?? item['text'] ?? item['label'] ?? item['optionName'];
      if (label == null || label.toString().isEmpty) continue;
      final weight = item['weight'] ?? item['count'] ?? 1;
      result.add({
        'label': label.toString(),
        'weight': (weight is num ? weight : 1).toInt().clamp(1, 10000),
      });
    }
    return result;
  }
}
