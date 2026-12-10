import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'models.dart';

/// 单任务下载进度事件。
class DownloadEvent {
  DownloadEvent({
    required this.taskId,
    required this.downloaded,
    required this.total,
    required this.status,
    this.error = '',
  });

  final int taskId;
  final int downloaded;
  final int total;
  final DownloadStatus status;
  final String error;

  double get progress => total <= 0 ? 0 : (downloaded / total).clamp(0.0, 1.0);
}

/// 基于 dio 的断点续传下载引擎。
///
/// 设计要点：
/// - 每个任务一个 DownloadTaskRunner，内部持有 CancelToken 支持暂停；
/// - 续传时若本地已有部分文件，通过 Range: bytes=N- 请求剩余部分；
/// - 进度通过 Stream 广播，UI 用 StreamBuilder 订阅；
/// - 暂停 = 取消请求但保留已下载字节；继续 = 从已下载字节处重新发起 Range 请求。
class DownloadEngine {
  DownloadEngine._();
  static final DownloadEngine instance = DownloadEngine._();

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 30),
    followRedirects: true,
  ));
  final Map<int, _Runner> _runners = {};
  final StreamController<DownloadEvent> _events =
      StreamController<DownloadEvent>.broadcast();

  Stream<DownloadEvent> get events => _events.stream;

  /// 启动或继续一个下载任务。
  void start(DownloadTask task) {
    if (_runners.containsKey(task.id)) return;
    final runner = _Runner(task, _dio, _events);
    _runners[task.id!] = runner;
    runner.run().whenComplete(() => _runners.remove(task.id));
  }

  /// 暂停（取消当前请求，保留已下载字节）。
  void pause(int taskId) => _runners[taskId]?.cancel();

  /// 查询任务是否正在运行。
  bool isRunning(int taskId) => _runners.containsKey(taskId);

  /// 关闭所有任务与事件流。
  void dispose() {
    for (final runner in _runners.values) {
      runner.cancel();
    }
    _runners.clear();
    _events.close();
  }
}

class _Runner {
  _Runner(this.task, this.dio, this.events);

  final DownloadTask task;
  final Dio dio;
  final StreamController<DownloadEvent> events;
  CancelToken? _cancelToken;

  void cancel() => _cancelToken?.cancel('用户暂停');

  Future<void> run() async {
    final partFile = File('${task.savePath}.part');
    var startByte = 0;
    if (await partFile.exists()) {
      startByte = await partFile.length();
    }

    _cancelToken = CancelToken();
    IOSink? sink;
    var downloaded = startByte;
    var total = task.totalBytes;

    try {
      // 流式响应：每个 chunk 立即落盘，取消时已写入部分保留，实现真断点续传
      final response = await dio.get<ResponseBody>(
        task.url,
        options: Options(
          responseType: ResponseType.stream,
          headers: startByte > 0 ? {'Range': 'bytes=$startByte-'} : null,
        ),
        cancelToken: _cancelToken,
      );
      final body = response.data!;
      // dio 5.x 的 ResponseBody.headers 是 Map<String, List<String>>
      final lenHeader = body.headers['content-length']?.firstOrNull;
      final contentLength = int.tryParse(lenHeader ?? '') ?? 0;
      if (contentLength > 0) {
        total = startByte + contentLength;
      }

      sink = partFile.openWrite(mode: startByte > 0 ? FileMode.append : FileMode.write);
      await for (final chunk in body.stream) {
        sink.add(chunk);
        await sink.flush();
        downloaded += chunk.length;
        if (!events.isClosed) {
          events.add(DownloadEvent(
            taskId: task.id!,
            downloaded: downloaded,
            total: total,
            status: DownloadStatus.downloading,
          ));
        }
      }
      await sink.close();
      sink = null;

      // 完整：.part → 目标文件
      await partFile.rename(task.savePath);
      if (!events.isClosed) {
        events.add(DownloadEvent(
          taskId: task.id!,
          downloaded: downloaded,
          total: total,
          status: DownloadStatus.completed,
        ));
      }
    } on DioException catch (e) {
      // 无论取消还是失败，都把已接收的字节落盘，供下次续传
      await sink?.flush();
      await sink?.close();
      if (!events.isClosed) {
        final paused = CancelToken.isCancel(e);
        events.add(DownloadEvent(
          taskId: task.id!,
          downloaded: downloaded,
          total: total,
          status: paused ? DownloadStatus.paused : DownloadStatus.failed,
          error: paused ? '' : (e.message ?? e.toString()),
        ));
      }
    } catch (e) {
      await sink?.flush();
      await sink?.close();
      if (!events.isClosed) {
        events.add(DownloadEvent(
          taskId: task.id!,
          downloaded: downloaded,
          total: total,
          status: DownloadStatus.failed,
          error: e.toString(),
        ));
      }
    }
  }
}
