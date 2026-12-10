import 'dart:convert';

/// 合集：一组漫画的分类容器。
class Collection {
  Collection({
    this.id,
    required this.name,
    required this.createdAt,
    this.cacheSize = 0,
    this.comicCount = 0,
  });

  final int? id;
  final String name;
  final int createdAt;
  final int cacheSize;
  final int comicCount;

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'created_at': createdAt,
        'cache_size': cacheSize,
      };

  factory Collection.fromMap(Map<String, dynamic> map, {int comicCount = 0}) => Collection(
        id: map['id'] as int?,
        name: map['name'] as String,
        createdAt: map['created_at'] as int,
        cacheSize: map['cache_size'] as int? ?? 0,
        comicCount: comicCount,
      );

  Collection copyWith({String? name, int? cacheSize, int? comicCount}) => Collection(
        id: id,
        name: name ?? this.name,
        createdAt: createdAt,
        cacheSize: cacheSize ?? this.cacheSize,
        comicCount: comicCount ?? this.comicCount,
      );
}

/// 漫画/媒体条目。fileType: image / archive / pdf / epub / video / music。
class Comic {
  Comic({
    this.id,
    this.collectionId,
    required this.title,
    required this.path,
    this.coverPath = '',
    this.fileType = 'image',
    this.total = 0,
    this.readProgress = 0,
    this.videoPosition = 0,
    required this.lastRead,
    this.horizontal = true,
    this.autoPlay = 3000,
    this.isCompressed = false,
    this.sourceUrl = '',
    this.fileSize = 0,
    this.pageOrder = 'asc',
  });

  final int? id;
  final int? collectionId;
  final String title;
  final String path;
  final String coverPath;
  final String fileType;
  final int total;
  final int readProgress;
  final int videoPosition;
  final int lastRead;
  final bool horizontal;
  final int autoPlay;
  final bool isCompressed;
  /// V2：如果是从 URL 下载导入，记录来源地址
  final String sourceUrl;

  /// V4：源文件字节数。SAF 导入时由系统提供；旧数据为 0 表示未知。
  final int fileSize;

  /// V4：阅读页图片排序，`asc` 正序 / `desc` 倒序。
  final String pageOrder;

  double get progress {
    if (total <= 0) return 0;
    // EPUB 进度按「第 N 章」，第一章即已读完第 1/total，不应显示 0%。
    if (fileType == 'epub' || fileType == 'mobi') {
      return ((readProgress + 1) / total).clamp(0.0, 1.0);
    }
    return (readProgress / total).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'collection_id': collectionId,
        'title': title,
        'path': path,
        'cover_path': coverPath,
        'file_type': fileType,
        'total': total,
        'read_progress': readProgress,
        'video_position': videoPosition,
        'last_read': lastRead,
        'horizontal': horizontal ? 1 : 0,
        'auto_play': autoPlay,
        'is_compressed': isCompressed ? 1 : 0,
        'source_url': sourceUrl,
        'file_size': fileSize,
        'page_order': pageOrder,
      };

  factory Comic.fromMap(Map<String, dynamic> map) => Comic(
        id: map['id'] as int?,
        collectionId: map['collection_id'] as int?,
        title: map['title'] as String,
        path: map['path'] as String,
        coverPath: map['cover_path'] as String? ?? '',
        fileType: map['file_type'] as String? ?? 'image',
        total: map['total'] as int? ?? 0,
        readProgress: map['read_progress'] as int? ?? 0,
        videoPosition: map['video_position'] as int? ?? 0,
        lastRead: map['last_read'] as int? ?? 0,
        horizontal: (map['horizontal'] as int? ?? 1) == 1,
        autoPlay: map['auto_play'] as int? ?? 3000,
        isCompressed: (map['is_compressed'] as int? ?? 0) == 1,
        sourceUrl: map['source_url'] as String? ?? '',
        fileSize: map['file_size'] as int? ?? 0,
        pageOrder: map['page_order'] as String? ?? 'asc',
      );

  Comic copyWith({
    int? readProgress,
    int? videoPosition,
    int? lastRead,
    bool? horizontal,
    int? autoPlay,
    int? collectionId,
    int? fileSize,
    String? pageOrder,
    String? coverPath,
  }) =>
      Comic(
        id: id,
        collectionId: collectionId ?? this.collectionId,
        title: title,
        path: path,
        coverPath: coverPath ?? this.coverPath,
        fileType: fileType,
        total: total,
        readProgress: readProgress ?? this.readProgress,
        videoPosition: videoPosition ?? this.videoPosition,
        lastRead: lastRead ?? this.lastRead,
        horizontal: horizontal ?? this.horizontal,
        autoPlay: autoPlay ?? this.autoPlay,
        isCompressed: isCompressed,
        sourceUrl: sourceUrl,
        fileSize: fileSize ?? this.fileSize,
        pageOrder: pageOrder ?? this.pageOrder,
      );
}

/// 展示层设置与文案格式化（纯逻辑，便于单元测试）。
class DisplaySettings {
  const DisplaySettings._();

  static const String titleLinesKey = 'comic_title_lines';

  /// 数据库存的元值 -> 标题最大行数。0 表示不限制（全部显示）。
  static int titleLinesFromMeta(String? raw) => switch (raw) {
        '3' => 3,
        '4' => 4,
        'all' => 0,
        _ => 2,
      };

  static String titleLinesLabel(int lines) => switch (lines) {
        0 => '全部',
        3 => '三行',
        4 => '四行',
        _ => '两行',
      };

  static double titleLinesToCardAspect(int lines) => switch (lines) {
        0 => 0.58,
        3 => 0.68,
        4 => 0.63,
        _ => 0.72,
      };

  /// 视频总时长/进度以毫秒存库，展示成 01:23 / 1:02:03。
  static String formatDurationMs(int ms) {
    if (ms <= 0) return '0:00';
    final seconds = ms ~/ 1000;
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final sec = seconds % 60;
    final two = (int v) => v.toString().padLeft(2, '0');
    return hours > 0
        ? '$hours:${two(minutes)}:${two(sec)}'
        : '$minutes:${two(sec)}';
  }

  /// 合集卡片进度文案：视频按时间、EPUB 按章节、其它按页码。
  static String progressText(Comic comic) {
    if (comic.fileType == 'video') {
      return '${formatDurationMs(comic.readProgress)}/${formatDurationMs(comic.total)}';
    }
    if (comic.fileType == 'epub' || comic.fileType == 'mobi') {
      return comic.total > 0
          ? '章节 ${comic.readProgress + 1}/${comic.total}'
          : '章节 ?/?';
    }
    return '${comic.readProgress}/${comic.total > 0 ? comic.total : '?'}';
  }
}

/// 转盘选项。
///
/// V3：`emoji` 显示在选项文字前；`disabled` 是编辑态的初始禁用状态，
/// 旋转页里「点一次临时禁用」的运行时状态不写库。
class WheelOption {
  WheelOption({
    required this.label,
    this.weight = 1,
    this.color,
    this.emoji = '',
    this.disabled = false,
  });

  final String label;
  final int weight;
  final int? color;
  final String emoji;
  final bool disabled;

  String get displayLabel => emoji.isEmpty ? label : '$emoji $label';

  Map<String, dynamic> toJson() => {
        'label': label,
        'weight': weight,
        if (color != null) 'color': color,
        'emoji': emoji,
        'disabled': disabled,
      };

  factory WheelOption.fromJson(Map<String, dynamic> json) => WheelOption(
        label: (json['label'] as String?) ?? '',
        weight: (json['weight'] as num?)?.toInt() ?? 1,
        color: json['color'] as int?,
        emoji: (json['emoji'] as String?) ?? '',
        disabled: (json['disabled'] as bool?) ?? false,
      );

  WheelOption copyWith({
    String? label,
    int? weight,
    int? color,
    String? emoji,
    bool? disabled,
  }) =>
      WheelOption(
        label: label ?? this.label,
        weight: weight ?? this.weight,
        color: color ?? this.color,
        emoji: emoji ?? this.emoji,
        disabled: disabled ?? this.disabled,
      );
}

/// 一个转盘下的子转盘（旧版 Wheel.list 中的每个 List&lt;Option&gt;）。
class WheelLayer {
  WheelLayer({
    required this.title,
    this.emoji = '',
    required this.options,
  });

  final String title;
  final String emoji;
  final List<WheelOption> options;

  String get displayTitle => emoji.isEmpty ? title : '$emoji $title';

  Map<String, dynamic> toJson() => {
        'title': title,
        'emoji': emoji,
        'options': options.map((o) => o.toJson()).toList(),
      };

  factory WheelLayer.fromJson(Map<String, dynamic> json) => WheelLayer(
        title: (json['title'] as String?) ?? '子转盘',
        emoji: (json['emoji'] as String?) ?? '',
        options: ((json['options'] as List?) ?? const [])
            .whereType<Map>()
            .map((o) => WheelOption.fromJson(Map<String, dynamic>.from(o)))
            .toList(),
      );

  WheelLayer copyWith({String? title, String? emoji, List<WheelOption>? options}) =>
      WheelLayer(
        title: title ?? this.title,
        emoji: emoji ?? this.emoji,
        options: options ?? this.options,
      );
}

/// 转盘配置（V3：多子转盘 + 标签 + 三个开关 + 表情）。
class Wheel {
  Wheel({
    this.id,
    required this.title,
    this.subtitle = '',
    this.emoji = '😀',
    List<WheelOption>? options,
    List<WheelLayer>? layers,
    this.spinSeconds = 4,
    this.allowDuplicates = true,
    this.useWeight = true,
    this.showWeight = false,
    required this.createdAt,
    List<String>? tags,
  })  : layers = layers ??
            [WheelLayer(title: title, emoji: emoji, options: options ?? const [])],
        tags = tags ?? const <String>[];

  final int? id;
  final String title;
  final String subtitle;
  final String emoji;
  final List<WheelLayer> layers;
  final int spinSeconds;
  /// 允许重复：关闭后抽中的选项会被临时禁用，直到重置。
  final bool allowDuplicates;
  /// 使用权重：关闭后所有选项等概率。
  final bool useWeight;
  /// 显示权重：转盘扇区上显示权重数字。
  final bool showWeight;
  final int createdAt;
  final List<String> tags;

  /// 兼容旧代码：取第一个子转盘的选项。
  List<WheelOption> get options => layers.isEmpty ? const [] : layers.first.options;

  String get displayTitle => emoji.isEmpty ? title : '$emoji $title';

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'emoji': emoji,
        'options_json': jsonEncode(options.map((o) => o.toJson()).toList()),
        'layers_json': jsonEncode(layers.map((l) => l.toJson()).toList()),
        'spin_seconds': spinSeconds,
        'allow_duplicates': allowDuplicates ? 1 : 0,
        'use_weight': useWeight ? 1 : 0,
        'show_weight': showWeight ? 1 : 0,
        'tags_json': jsonEncode(tags),
        'created_at': createdAt,
      };

  factory Wheel.fromMap(Map<String, dynamic> map) {
    final title = (map['title'] as String?) ?? '我的转盘';
    final emoji = (map['emoji'] as String?) ?? '';
    List<WheelOption> legacyOptions() {
      final raw = map['options_json'];
      if (raw is! String || raw.isEmpty) return const [];
      try {
        return (jsonDecode(raw) as List)
            .whereType<Map>()
            .map((o) => WheelOption.fromJson(Map<String, dynamic>.from(o)))
            .toList();
      } catch (_) {
        return const [];
      }
    }

    List<WheelLayer> layers;
    final rawLayers = map['layers_json'];
    if (rawLayers is String && rawLayers.isNotEmpty) {
      try {
        layers = (jsonDecode(rawLayers) as List)
            .whereType<Map>()
            .map((l) => WheelLayer.fromJson(Map<String, dynamic>.from(l)))
            .toList();
      } catch (_) {
        layers = [];
      }
    } else {
      layers = [];
    }
    if (layers.isEmpty) {
      layers = [WheelLayer(title: title, emoji: emoji, options: legacyOptions())];
    }

    List<String> tags;
    final rawTags = map['tags_json'];
    if (rawTags is String && rawTags.isNotEmpty) {
      try {
        tags = (jsonDecode(rawTags) as List).map((t) => t.toString()).toList();
      } catch (_) {
        tags = [];
      }
    } else {
      tags = [];
    }

    return Wheel(
      id: map['id'] as int?,
      title: title,
      subtitle: (map['subtitle'] as String?) ?? '',
      emoji: emoji,
      layers: layers,
      spinSeconds: (map['spin_seconds'] as num?)?.toInt() ?? 4,
      allowDuplicates: ((map['allow_duplicates'] as num?)?.toInt() ?? 1) == 1,
      useWeight: ((map['use_weight'] as num?)?.toInt() ?? 1) == 1,
      showWeight: ((map['show_weight'] as num?)?.toInt() ?? 0) == 1,
      createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
      tags: tags,
    );
  }

  Wheel copyWith({
    String? title,
    String? subtitle,
    String? emoji,
    List<WheelLayer>? layers,
    int? spinSeconds,
    bool? allowDuplicates,
    bool? useWeight,
    bool? showWeight,
    List<String>? tags,
  }) =>
      Wheel(
        id: id,
        title: title ?? this.title,
        subtitle: subtitle ?? this.subtitle,
        emoji: emoji ?? this.emoji,
        layers: layers ?? this.layers,
        spinSeconds: spinSeconds ?? this.spinSeconds,
        allowDuplicates: allowDuplicates ?? this.allowDuplicates,
        useWeight: useWeight ?? this.useWeight,
        showWeight: showWeight ?? this.showWeight,
        createdAt: createdAt,
        tags: tags ?? this.tags,
      );

  /// 保存编辑时保留原创建时间与 id，避免列表顺序跳动。
  Wheel withId(int id, int createdAt) => Wheel(
        id: id,
        title: title,
        subtitle: subtitle,
        emoji: emoji,
        layers: layers,
        spinSeconds: spinSeconds,
        allowDuplicates: allowDuplicates,
        useWeight: useWeight,
        showWeight: showWeight,
        createdAt: createdAt,
        tags: tags,
      );
}

/// 转盘模板：分类展示，点击后复制一份成为用户转盘。
class WheelTemplate {
  WheelTemplate({
    this.id,
    required this.name,
    required this.category,
    this.emoji = '🎲',
    this.subtitle = '',
    required this.layers,
    this.tags = const [],
    this.spinSeconds = 3,
  });

  final int? id;
  final String name;
  final String category;
  final String emoji;
  final String subtitle;
  final List<WheelLayer> layers;
  final List<String> tags;
  final int spinSeconds;

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'category': category,
        'emoji': emoji,
        'subtitle': subtitle,
        // 旧版 v2 表该列是 NOT NULL 且无默认值，升级后仍需显式写入。
        'options_json': '[]',
        'payload_json': jsonEncode({
          'layers': layers.map((l) => l.toJson()).toList(),
          'tags': tags,
          'spin_seconds': spinSeconds,
        }),
      };

  Wheel toWheel() => Wheel(
        title: name,
        subtitle: subtitle,
        emoji: emoji,
        layers: layers
            .map((l) => WheelLayer(
                  title: l.title,
                  emoji: l.emoji,
                  options: l.options.map((o) => WheelOption.fromJson(o.toJson())).toList(),
                ))
            .toList(),
        tags: List<String>.from(tags),
        spinSeconds: spinSeconds,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

  factory WheelTemplate.fromMap(Map<String, dynamic> map) {
    var layers = <WheelLayer>[];
    var tags = <String>[];
    var spinSeconds = 3;
    final raw = map['payload_json'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final payload = jsonDecode(raw) as Map<String, dynamic>;
        layers = ((payload['layers'] as List?) ?? const [])
            .whereType<Map>()
            .map((l) => WheelLayer.fromJson(Map<String, dynamic>.from(l)))
            .toList();
        tags = ((payload['tags'] as List?) ?? const [])
            .map((t) => t.toString())
            .toList();
        spinSeconds = (payload['spin_seconds'] as num?)?.toInt() ?? 3;
      } catch (_) {}
    }
    if (layers.isEmpty && map['options_json'] is String) {
      try {
        final options = (jsonDecode(map['options_json'] as String) as List)
            .whereType<Map>()
            .map((o) => WheelOption.fromJson(Map<String, dynamic>.from(o)))
            .toList();
        layers = [WheelLayer(title: map['name'] as String? ?? '模板', options: options)];
      } catch (_) {}
    }
    return WheelTemplate(
      id: map['id'] as int?,
      name: (map['name'] as String?) ?? '未命名模板',
      category: (map['category'] as String?) ?? '其他',
      emoji: (map['emoji'] as String?) ?? '🎲',
      subtitle: (map['subtitle'] as String?) ?? '',
      layers: layers,
      tags: tags,
      spinSeconds: spinSeconds,
    );
  }
}

/// V2 下载任务状态。
enum DownloadStatus { pending, downloading, paused, completed, failed }

extension DownloadStatusX on DownloadStatus {
  String get code => switch (this) {
        DownloadStatus.pending => 'pending',
        DownloadStatus.downloading => 'downloading',
        DownloadStatus.paused => 'paused',
        DownloadStatus.completed => 'completed',
        DownloadStatus.failed => 'failed',
      };

  static DownloadStatus fromCode(String code) => switch (code) {
        'downloading' => DownloadStatus.downloading,
        'paused' => DownloadStatus.paused,
        'completed' => DownloadStatus.completed,
        'failed' => DownloadStatus.failed,
        _ => DownloadStatus.pending,
      };

  String get label => switch (this) {
        DownloadStatus.pending => '等待下载',
        DownloadStatus.downloading => '下载中',
        DownloadStatus.paused => '已暂停',
        DownloadStatus.completed => '已完成',
        DownloadStatus.failed => '下载失败',
      };
}

/// V2 下载任务，支持断点续传（downloadedBytes 即续传起点）。
class DownloadTask {
  DownloadTask({
    this.id,
    required this.url,
    required this.fileName,
    required this.savePath,
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.status = DownloadStatus.pending,
    this.error = '',
    required this.createdAt,
  });

  final int? id;
  final String url;
  final String fileName;
  final String savePath;
  final int totalBytes;
  final int downloadedBytes;
  final DownloadStatus status;
  final String error;
  final int createdAt;

  double get progress =>
      totalBytes <= 0 ? 0 : (downloadedBytes / totalBytes).clamp(0.0, 1.0);

  Map<String, dynamic> toMap() => {
        'id': id,
        'url': url,
        'file_name': fileName,
        'save_path': savePath,
        'total_bytes': totalBytes,
        'downloaded_bytes': downloadedBytes,
        'status': status.code,
        'error': error,
        'created_at': createdAt,
      };

  factory DownloadTask.fromMap(Map<String, dynamic> map) => DownloadTask(
        id: map['id'] as int?,
        url: map['url'] as String,
        fileName: map['file_name'] as String,
        savePath: map['save_path'] as String,
        totalBytes: map['total_bytes'] as int? ?? 0,
        downloadedBytes: map['downloaded_bytes'] as int? ?? 0,
        status: DownloadStatusX.fromCode(map['status'] as String? ?? 'pending'),
        error: map['error'] as String? ?? '',
        createdAt: map['created_at'] as int? ?? 0,
      );

  DownloadTask copyWith({
    int? totalBytes,
    int? downloadedBytes,
    DownloadStatus? status,
    String? error,
    String? savePath,
  }) =>
      DownloadTask(
        id: id,
        url: url,
        fileName: fileName,
        savePath: savePath ?? this.savePath,
        totalBytes: totalBytes ?? this.totalBytes,
        downloadedBytes: downloadedBytes ?? this.downloadedBytes,
        status: status ?? this.status,
        error: error ?? this.error,
        createdAt: createdAt,
      );
}
