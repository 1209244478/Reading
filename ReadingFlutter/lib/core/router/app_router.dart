import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/cast/cast_control_page.dart';
import '../../features/cast/cast_device_page.dart';
import '../../features/cast/cast_receiver_page.dart';
import '../../features/cast/receive_player_page.dart';
import '../../features/collection/collection_detail_page.dart';
import '../../features/download/download_list_page.dart';
import '../../features/migration/migration_page.dart';
import '../../features/random/random_page.dart';
import '../../features/reader/reader_dispatch_page.dart';
import '../../features/settings/settings_page.dart';
import '../../features/shelf/shelf_page.dart';
import '../../features/transfer/remote_import_page.dart';
import '../../features/wheel/wheel_editor_page.dart';
import '../../features/wheel/wheel_page.dart';
import '../../features/wheel/wheel_spin_page.dart';
import '../../features/wheel/wheel_templates_page.dart';
import '../shell/app_shell.dart';

/// 路由表。命名清晰，新增页面必须先登记到这里（迭代方法论：导航自洽）。
final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/shelf',
    routes: [
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(path: '/shelf', builder: (_, __) => const ShelfPage()),
          GoRoute(path: '/wheel', builder: (_, __) => const WheelPage()),
          GoRoute(path: '/random', builder: (_, __) => const RandomPage()),
          GoRoute(path: '/settings', builder: (_, __) => const SettingsPage()),
        ],
      ),
      GoRoute(
        path: '/collection/:id',
        builder: (context, state) => CollectionDetailPage(
          collectionId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
          collectionName: state.extra as String? ?? '',
        ),
      ),
      // V2：统一阅读器入口，内部按 fileType 分发到 PDF/EPUB/视频/图片
      GoRoute(
        path: '/reader/:id',
        builder: (context, state) => ReaderDispatchPage(
          comicId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
        ),
      ),
      GoRoute(
        path: '/wheel/edit/:id',
        builder: (context, state) => WheelEditorPage(
          wheelId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
        ),
      ),
      GoRoute(
          path: '/wheel/edit/new', builder: (_, __) => const WheelEditorPage()),
      GoRoute(
        path: '/wheel/edit/template/:id',
        builder: (context, state) => WheelEditorPage(
          templateId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
        ),
      ),
      GoRoute(
        path: '/wheel/view/:id',
        builder: (context, state) => WheelSpinPage(
          wheelId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
        ),
      ),
      GoRoute(
          path: '/wheel/templates',
          builder: (_, __) => const WheelTemplatesPage()),
      // V2 新增
      GoRoute(path: '/downloads', builder: (_, __) => const DownloadListPage()),
      GoRoute(
        path: '/cast/devices',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          return CastDevicePage(
            mediaPath: extra['path'] as String? ?? '',
            title: extra['title'] as String? ?? '',
            positionMs: (extra['positionMs'] as num?)?.toInt() ?? 0,
          );
        },
      ),
      GoRoute(
        path: '/cast/receiver',
        builder: (_, __) => const CastReceiverPage(),
      ),
      GoRoute(
        path: '/cast/control',
        builder: (_, __) => const CastControlPage(),
      ),
      GoRoute(
        path: '/cast/receive-player',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          return ReceivePlayerPage(
            uri: extra['uri'] as String? ?? '',
            title: extra['title'] as String? ?? '接收到的媒体',
            initialPositionMs: (extra['positionMs'] as num?)?.toInt() ?? 0,
          );
        },
      ),
      GoRoute(path: '/migrate', builder: (_, __) => const MigrationPage()),
      GoRoute(
        path: '/remote-import/:collectionId',
        builder: (context, state) => RemoteImportPage(
          collectionId:
              int.tryParse(state.pathParameters['collectionId'] ?? '') ?? 0,
          collectionName: state.extra as String? ?? '当前合集',
        ),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      appBar: AppBar(title: const Text('页面未找到')),
      body: Center(child: Text(state.error.toString())),
    ),
  );
});
