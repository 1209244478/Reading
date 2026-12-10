import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';

import 'database.dart';
import 'models.dart';

/// 书库数据仓库：封装所有数据库读写，UI 层不直接碰 SQL。
class LibraryRepository {
  LibraryRepository(this._db);
  final AppDatabase _db;

  Future<Database> get _database => _db.database;

  // ── 合集 ──────────────────────────────────────────
  Future<List<Collection>> watchCollections() async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT c.*, COUNT(cm.id) AS comic_count
      FROM collections c
      LEFT JOIN comics cm ON cm.collection_id = c.id
      GROUP BY c.id
      ORDER BY c.created_at DESC
    ''');
    return rows
        .map((r) =>
            Collection.fromMap(r, comicCount: r['comic_count'] as int? ?? 0))
        .toList();
  }

  Future<int> createCollection(String name) async {
    final db = await _database;
    return db.insert('collections', {
      'name': name,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'cache_size': 0,
    });
  }

  Future<void> renameCollection(int id, String name) async {
    final db = await _database;
    await db.update('collections', {'name': name},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteCollection(int id, {bool deleteComics = false}) async {
    final db = await _database;
    await db.transaction((txn) async {
      if (deleteComics) {
        await txn.delete('comics', where: 'collection_id = ?', whereArgs: [id]);
      } else {
        await txn.update('comics', {'collection_id': null},
            where: 'collection_id = ?', whereArgs: [id]);
      }
      await txn.delete('collections', where: 'id = ?', whereArgs: [id]);
    });
  }

  // ── 漫画 ──────────────────────────────────────────
  Future<List<Comic>> allComics() async {
    final db = await _database;
    final rows = await db.query('comics', orderBy: 'last_read DESC');
    return rows.map(Comic.fromMap).toList();
  }

  /// 只要总数：用 COUNT(*)，避免把整张表读进内存再 length。
  Future<int> countComics() async {
    final db = await _database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM comics');
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<List<Comic>> comicsInCollection(int? collectionId) async {
    final db = await _database;
    final rows = await db.query(
      'comics',
      where:
          collectionId == null ? 'collection_id IS NULL' : 'collection_id = ?',
      whereArgs: collectionId == null ? null : [collectionId],
      orderBy: 'last_read DESC',
    );
    return rows.map(Comic.fromMap).toList();
  }

  /// 把一条扫描结果转成 comics 表记录。抽成纯函数便于单测去重与封面逻辑。
  static Map<String, dynamic> buildImportRow(
    Map<String, dynamic> e, {
    required int? collectionId,
    required String fallbackCover,
    required int now,
  }) {
    final path = e['path'] as String;
    final kind = e['kind'] as String? ?? 'image';
    final presetCover = e['cover_path'] as String? ?? '';
    return {
      'collection_id': collectionId,
      'title': e['name'] as String,
      'path': path,
      'cover_path': presetCover.isNotEmpty
          ? presetCover
          : (kind == 'image' ? path : fallbackCover),
      'file_type': kind,
      // 视频导入时会写入总时长（毫秒），其它类型沿用旧规则。
      'total': (e['total'] as num?)?.toInt() ?? (kind == 'image' ? 1 : 0),
      'read_progress': 0,
      'last_read': now,
      'horizontal': 1,
      'auto_play': 3000,
      'is_compressed': kind == 'archive' ? 1 : 0,
      'file_size': (e['size'] as num?)?.toInt() ?? 0,
    };
  }

  /// 从内核扫描结果批量导入。重复路径会被去重。
  ///
  /// 性能优化（相比逐条 query + 逐条 insert 的 O(n²)）：
  /// 1. 一次性把已有 path 读进 HashSet，去重从「每条一次全表 SQL」降为 O(1)；
  /// 2. 兜底封面只提取一次，不再在循环内对 entries 反复 where/map/toList；
  /// 3. 用 Batch 批量写入，同事务内摊薄 sqflite 的 Isolate 通道往返。
  Future<int> importEntries(
    int? collectionId,
    List<Map<String, dynamic>> entries,
  ) async {
    if (entries.isEmpty) return 0;
    final db = await _database;

    // 一次查询拿到全部存量路径（只读 path 列，避免装载整行）。
    final existingRows = await db.query('comics', columns: ['path']);
    final seen = existingRows.map((r) => r['path'] as String).toSet();

    // 兜底封面：非图片类型取本批第一张图片的路径，整批只算一次。
    String fallbackCover = '';
    for (final e in entries) {
      if (e['kind'] == 'image') {
        fallbackCover = e['path'] as String;
        break;
      }
    }

    var imported = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final e in entries) {
        final path = e['path'] as String;
        // Set.add 同时完成「存量去重」与「本批内去重」，O(1)。
        if (!seen.add(path)) continue;
        batch.insert('comics', buildImportRow(e,
            collectionId: collectionId,
            fallbackCover: fallbackCover,
            now: now));
        imported++;
      }
      await batch.commit(noResult: true);
    });
    return imported;
  }

  Future<void> updateProgress(int comicId, int readProgress,
      {int? videoPosition, int? total}) async {
    final db = await _database;
    await db.update(
      'comics',
      {
        'read_progress': readProgress,
        'last_read': DateTime.now().millisecondsSinceEpoch,
        if (videoPosition != null) 'video_position': videoPosition,
        if (total != null) 'total': total,
      },
      where: 'id = ?',
      whereArgs: [comicId],
    );
  }

  /// 保存封面路径（持久化的封面文件，不随缓存清理删除）。
  Future<void> updateCover(int comicId, String coverPath) async {
    final db = await _database;
    await db.update(
      'comics',
      {'cover_path': coverPath},
      where: 'id = ?',
      whereArgs: [comicId],
    );
  }

  /// 保存阅读页图片排序方式（正序 / 倒序）。
  Future<void> updatePageOrder(int comicId, String order) async {
    final db = await _database;
    await db.update(
      'comics',
      {'page_order': order == 'desc' ? 'desc' : 'asc'},
      where: 'id = ?',
      whereArgs: [comicId],
    );
  }

  // ── 应用元信息（设置项） ──────────────────────────
  Future<String?> getMeta(String key) async {
    final db = await _database;
    final rows =
        await db.query('app_meta', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setMeta(String key, String value) async {
    final db = await _database;
    await db.insert('app_meta', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 批量移动：一次 IN 查询替代逐条 update，单条 SQL 完成。
  Future<void> moveComics(List<int> comicIds, int? targetCollectionId) async {
    if (comicIds.isEmpty) return;
    final db = await _database;
    final placeholders = List.filled(comicIds.length, '?').join(',');
    await db.update(
      'comics',
      {'collection_id': targetCollectionId},
      where: 'id IN ($placeholders)',
      whereArgs: comicIds,
    );
  }

  /// 批量删除：一次 IN 查询替代逐条 delete；SQLite 参数上限 999，超量分片。
  Future<void> deleteComics(List<int> comicIds) async {
    if (comicIds.isEmpty) return;
    final db = await _database;
    const chunkSize = 900;
    for (var start = 0; start < comicIds.length; start += chunkSize) {
      final chunk = comicIds.sublist(
          start, (start + chunkSize).clamp(0, comicIds.length));
      final placeholders = List.filled(chunk.length, '?').join(',');
      await db.delete(
        'comics',
        where: 'id IN ($placeholders)',
        whereArgs: chunk,
      );
    }
  }

  // ── 转盘 ──────────────────────────────────────────
  Future<List<Wheel>> wheels() async {
    final db = await _database;
    final rows = await db.query('wheels', orderBy: 'created_at DESC');
    return rows.map(Wheel.fromMap).toList();
  }

  Future<Wheel?> wheel(int id) async {
    final db = await _database;
    final rows =
        await db.query('wheels', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : Wheel.fromMap(rows.first);
  }

  Future<int> saveWheel(Wheel wheel) async {
    final db = await _database;
    final map = wheel.toMap();
    if (wheel.id == null) {
      return db.insert('wheels', map..remove('id'));
    }
    // 只更新可变字段：created_at 保持原值，避免编辑后列表顺序变化。
    await db.update(
      'wheels',
      map
        ..remove('id')
        ..remove('created_at'),
      where: 'id = ?',
      whereArgs: [wheel.id],
    );
    return wheel.id!;
  }

  Future<void> deleteWheel(int id) async {
    final db = await _database;
    await db.delete('wheels', where: 'id = ?', whereArgs: [id]);
  }

  /// 所有转盘上出现过的标签（去重、保留首次出现顺序），用于列表筛选。
  /// 只读 tags_json 列，避免反序列化 options_json / layers_json 等大字段。
  Future<List<String>> allWheelTags() async {
    final db = await _database;
    final rows =
        await db.query('wheels', columns: ['tags_json'], orderBy: 'created_at DESC');
    final tags = <String>{};
    for (final row in rows) {
      final raw = row['tags_json'] as String?;
      if (raw == null || raw.isEmpty || raw == '[]') continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final t in decoded) {
            tags.add(t.toString());
          }
        }
      } on FormatException {
        // 脏数据跳过，不影响其它标签。
      }
    }
    return tags.toList();
  }

  // ── 转盘模板 ──────────────────────────────────────
  Future<List<WheelTemplate>> wheelTemplates() async {
    final db = await _database;
    final rows = await db.query('wheel_templates', orderBy: 'id ASC');
    return rows.map(WheelTemplate.fromMap).toList();
  }

  /// 从模板创建新转盘（id 为空，保存时生成新记录）。
  /// 仅把模板转成可编辑的转盘对象，不写库；保存时才真正创建。
  Future<Wheel?> wheelFromTemplate(int templateId) async {
    final db = await _database;
    final rows = await db
        .query('wheel_templates', where: 'id = ?', whereArgs: [templateId]);
    if (rows.isEmpty) return null;
    return WheelTemplate.fromMap(rows.first).toWheel();
  }

  Future<int> createWheelFromTemplate(int templateId) async {
    final db = await _database;
    final rows = await db
        .query('wheel_templates', where: 'id = ?', whereArgs: [templateId]);
    if (rows.isEmpty) throw const FormatException('模板不存在');
    final wheel = WheelTemplate.fromMap(rows.first).toWheel();
    return saveWheel(wheel);
  }

  Future<int> saveTemplate(WheelTemplate template) async {
    final db = await _database;
    final map = template.toMap();
    if (template.id == null) {
      return db.insert('wheel_templates', map..remove('id'));
    }
    await db.update('wheel_templates', map..remove('id'),
        where: 'id = ?', whereArgs: [template.id]);
    return template.id!;
  }

  Future<void> deleteTemplate(int id) async {
    final db = await _database;
    await db.delete('wheel_templates', where: 'id = ?', whereArgs: [id]);
  }

  // ── V2 下载任务 ──────────────────────────────────
  Future<List<DownloadTask>> downloadTasks() async {
    final db = await _database;
    final rows = await db.query('download_tasks', orderBy: 'created_at DESC');
    return rows.map(DownloadTask.fromMap).toList();
  }

  Future<int> addDownloadTask(DownloadTask task) async {
    final db = await _database;
    return db.insert('download_tasks', task.toMap()..remove('id'));
  }

  Future<void> updateDownloadTask(DownloadTask task) async {
    final db = await _database;
    await db.update(
      'download_tasks',
      task.toMap()..remove('id'),
      where: 'id = ?',
      whereArgs: [task.id],
    );
  }

  Future<void> deleteDownloadTask(int id) async {
    final db = await _database;
    await db.delete('download_tasks', where: 'id = ?', whereArgs: [id]);
  }

  /// 下载完成后登记到书库（去重）。
  Future<int> importDownloadedFile({
    required int? collectionId,
    required String path,
    required String name,
    required String fileType,
    required String sourceUrl,
  }) async {
    final db = await _database;
    final exists =
        await db.query('comics', where: 'path = ?', whereArgs: [path]);
    if (exists.isNotEmpty) return 0;
    return db.insert('comics', {
      'collection_id': collectionId,
      'title': name,
      'path': path,
      'cover_path': '',
      'file_type': fileType,
      'total': 0,
      'read_progress': 0,
      'last_read': DateTime.now().millisecondsSinceEpoch,
      'horizontal': 1,
      'auto_play': 3000,
      'is_compressed': fileType == 'archive' ? 1 : 0,
      'source_url': sourceUrl,
    });
  }
}

final libraryRepositoryProvider = Provider<LibraryRepository>((ref) {
  return LibraryRepository(AppDatabase.instance);
});

/// 转盘列表的共享 provider：编辑页保存后 invalidate 这里，返回列表即见新数据。
final wheelsProvider = FutureProvider<List<Wheel>>((ref) async {
  return ref.watch(libraryRepositoryProvider).wheels();
});

final wheelProvider = FutureProvider.family<Wheel?, int>((ref, id) async {
  return ref.watch(libraryRepositoryProvider).wheel(id);
});

final wheelTagsProvider = FutureProvider<List<String>>((ref) async {
  return ref.watch(libraryRepositoryProvider).allWheelTags();
});

final wheelTemplatesProvider = FutureProvider<List<WheelTemplate>>((ref) async {
  return ref.watch(libraryRepositoryProvider).wheelTemplates();
});

/// 合集卡片标题最大行数，默认两行；设置页写入 app_meta 后 invalidate 即生效。
final titleLinesProvider = FutureProvider<int>((ref) async {
  final raw = await ref
      .watch(libraryRepositoryProvider)
      .getMeta(DisplaySettings.titleLinesKey);
  return DisplaySettings.titleLinesFromMeta(raw);
});
