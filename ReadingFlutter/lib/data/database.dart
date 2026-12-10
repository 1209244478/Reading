import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'wheel_catalog.dart';

/// 本地数据库：V1 全新开始（不迁移旧版 Room 数据）。
/// 表结构对齐旧项目 Collection / Comic / Wheel 的核心字段，去掉冗余。
class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  Database? _db;
  // V2：下载任务；V3：转盘多子转盘 / 标签 / 开关 / 模板
  // V4：漫画文件大小与阅读页排序
  // V5：高频查询字段索引（path 去重、排序字段）
  static const int _version = 5;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dir = await getDatabasesPath();
    final path = p.join(dir, 'reading_flutter.db');
    final db = await openDatabase(
      path,
      version: _version,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    await _seedTemplates(db);
    _db = db;
    return _db!;
  }

  /// V1 -> V2 升级：新增下载任务表、漫画来源字段。
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS download_tasks (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          url TEXT NOT NULL,
          file_name TEXT NOT NULL,
          save_path TEXT NOT NULL,
          total_bytes INTEGER NOT NULL DEFAULT 0,
          downloaded_bytes INTEGER NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'pending',
          error TEXT NOT NULL DEFAULT '',
          created_at INTEGER NOT NULL
        )
      ''');
      await db.execute(
        'ALTER TABLE comics ADD COLUMN source_url TEXT NOT NULL DEFAULT ""',
      );
    }
    if (oldVersion < 3) {
      await _upgradeWheelsToV3(db);
    }
    if (oldVersion < 4) {
      await db.execute(
        'ALTER TABLE comics ADD COLUMN file_size INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        "ALTER TABLE comics ADD COLUMN page_order TEXT NOT NULL DEFAULT 'asc'",
      );
    }
    if (oldVersion < 5) {
      await _createIndexes(db);
    }
  }

  /// 高频查询索引。新建库与旧库升级都会执行，用 IF NOT EXISTS 保证幂等。
  static Future<void> _createIndexes(Database db) async {
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_comics_path ON comics(path)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_comics_last_read ON comics(last_read DESC)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_download_created ON download_tasks(created_at DESC)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_wheels_created ON wheels(created_at DESC)');
  }

  /// V2 -> V3：保留原有 options_json，新增字段全部给默认值，
  /// 读取时若 layers_json 为空会自动用 options_json 构造单子转盘。
  Future<void> _upgradeWheelsToV3(Database db) async {
    const wheelColumns = <String, String>{
      'subtitle': "TEXT NOT NULL DEFAULT ''",
      'layers_json': "TEXT NOT NULL DEFAULT '[]'",
      'tags_json': "TEXT NOT NULL DEFAULT '[]'",
      'allow_duplicates': 'INTEGER NOT NULL DEFAULT 1',
      'use_weight': 'INTEGER NOT NULL DEFAULT 1',
      'show_weight': 'INTEGER NOT NULL DEFAULT 0',
    };
    for (final entry in wheelColumns.entries) {
      await db.execute(
        'ALTER TABLE wheels ADD COLUMN ${entry.key} ${entry.value}',
      );
    }
    const templateColumns = <String, String>{
      'category': "TEXT NOT NULL DEFAULT '其他'",
      'emoji': "TEXT NOT NULL DEFAULT '🎲'",
      'subtitle': "TEXT NOT NULL DEFAULT ''",
      'payload_json': "TEXT NOT NULL DEFAULT '{}'",
    };
    for (final entry in templateColumns.entries) {
      await db.execute(
        'ALTER TABLE wheel_templates ADD COLUMN ${entry.key} ${entry.value}',
      );
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  /// 首次运行（含从旧版本升级）写入内置模板，只写一次，用户可自由删除。
  Future<void> _seedTemplates(Database db) async {
    try {
      final seeded = await db.query('app_meta',
          where: 'key = ?', whereArgs: ['wheel_templates_v3']);
      if (seeded.isNotEmpty) return;
      for (final template in defaultWheelTemplates()) {
        await db.insert('wheel_templates', template.toMap()..remove('id'));
      }
      await db.insert('app_meta', {'key': 'wheel_templates_v3', 'value': '1'});
    } catch (_) {
      // 模板播种失败不能阻断整个数据库（例如旧库结构异常），下次启动会重试。
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE collections (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        cache_size INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE comics (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        collection_id INTEGER,
        title TEXT NOT NULL,
        path TEXT NOT NULL,
        cover_path TEXT NOT NULL DEFAULT '',
        file_type TEXT NOT NULL DEFAULT 'image',
        total INTEGER NOT NULL DEFAULT 0,
        read_progress INTEGER NOT NULL DEFAULT 0,
        video_position INTEGER NOT NULL DEFAULT 0,
        last_read INTEGER NOT NULL,
        horizontal INTEGER NOT NULL DEFAULT 1,
        auto_play INTEGER NOT NULL DEFAULT 3000,
        is_compressed INTEGER NOT NULL DEFAULT 0,
        source_url TEXT NOT NULL DEFAULT "",
        file_size INTEGER NOT NULL DEFAULT 0,
        page_order TEXT NOT NULL DEFAULT 'asc'
      )
    ''');
    await db.execute('CREATE INDEX idx_comics_collection ON comics(collection_id)');
    await db.execute('''
      CREATE TABLE wheels (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        subtitle TEXT NOT NULL DEFAULT '',
        emoji TEXT NOT NULL DEFAULT '',
        options_json TEXT NOT NULL,
        layers_json TEXT NOT NULL DEFAULT '[]',
        tags_json TEXT NOT NULL DEFAULT '[]',
        allow_duplicates INTEGER NOT NULL DEFAULT 1,
        use_weight INTEGER NOT NULL DEFAULT 1,
        show_weight INTEGER NOT NULL DEFAULT 0,
        spin_seconds INTEGER NOT NULL DEFAULT 4,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE wheel_templates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        category TEXT NOT NULL DEFAULT '其他',
        emoji TEXT NOT NULL DEFAULT '🎲',
        subtitle TEXT NOT NULL DEFAULT '',
        options_json TEXT NOT NULL DEFAULT '[]',
        payload_json TEXT NOT NULL DEFAULT '{}'
      )
    ''');
    await db.execute('''
      CREATE TABLE app_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE download_tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        url TEXT NOT NULL,
        file_name TEXT NOT NULL,
        save_path TEXT NOT NULL,
        total_bytes INTEGER NOT NULL DEFAULT 0,
        downloaded_bytes INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending',
        error TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      )
    ''');
    await _createIndexes(db);
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
