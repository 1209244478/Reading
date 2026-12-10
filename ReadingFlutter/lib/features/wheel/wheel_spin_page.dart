import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/responsive.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import 'wheel_pick_policy.dart';

/// 转盘扇区命中测试（纯逻辑，便于单测）。
///
/// 画布从 -π/2（正上方）顺时针绘制扇区；Transform.rotate 让画面整体转了
/// `rotation` 弧度，因此点击点要先减去旋转量再换算回画布角度。
/// 返回命中的选项下标；圆外或全禁用时返回 null。
class WheelHitTest {
  static int? indexAt({
    required double dx,
    required double dy,
    required double radius,
    required double rotation,
    required List<int> weights,
  }) {
    if (radius <= 0) return null;
    if (math.sqrt(dx * dx + dy * dy) > radius) return null;
    final total = weights.fold<int>(0, (sum, w) => sum + (w > 0 ? w : 0));
    if (total <= 0) return null;

    var angle = math.atan2(dy, dx) - rotation;
    while (angle < -math.pi / 2) {
      angle += 2 * math.pi;
    }
    while (angle >= 3 * math.pi / 2) {
      angle -= 2 * math.pi;
    }
    var start = -math.pi / 2;
    for (var i = 0; i < weights.length; i++) {
      final w = weights[i] > 0 ? weights[i] : 0;
      if (w == 0) continue;
      final sweep = 2 * math.pi * w / total;
      if (angle >= start && angle < start + sweep) return i;
      start += sweep;
    }
    return null;
  }
}

/// 旋转角度计算：必须从上一次停留的角度继续，不能把 AnimationController
/// reset 到 0 造成转盘瞬间跳回起点。
class WheelSpinGeometry {
  static const double turns = 6 * 2 * math.pi;

  /// 指向角 = 画布角 + rotation。指针固定在 -π/2（正上方）。
  /// 扇区中心画布角为 -π/2 + sectorOffset，要让它停在指针处，
  /// 需要 rotation ≡ -sectorOffset (mod 2π)。
  static double nextRotation({
    required double current,
    required double offset,
  }) {
    final circumference = 2 * math.pi;
    final target = ((-offset) % circumference + circumference) % circumference;
    final currentMod =
        (current % circumference + circumference) % circumference;
    final diff = (target - currentMod + circumference) % circumference;
    return current + turns + diff;
  }

  /// 参考原应用：指针不落在扇区正中心，而是在 ±(扇区跨度/4) 内随机偏移，
  /// 这样每次停的位置略有不同但仍稳稳落在该扇区内。
  /// [centerOffset] 为扇区中心相对 -π/2 的偏移，[sectorSweep] 为扇区跨度，
  /// [random] 取 [-1, 1]，返回实际要对齐到指针的扇区偏移。
  static double pointerOffset({
    required double centerOffset,
    required double sectorSweep,
    required double random,
  }) {
    final jitter = sectorSweep / 4 * random.clamp(-1.0, 1.0);
    return centerOffset + jitter;
  }

  /// 点击后指针实际指向的扇区下标（纯逻辑，供测试验证「选 A 就指 A」）。
  /// 与 [WheelHitTest] 共用同一套角度约定。
  static int? pointerIndexAt({
    required double rotation,
    required List<int> weights,
  }) {
    // 指针画布角 -π/2，减去 rotation 还原到转盘局部坐标。
    const pointerCanvasAngle = -math.pi / 2;
    final local = pointerCanvasAngle - rotation;
    return WheelHitTest.indexAt(
      dx: math.cos(local),
      dy: math.sin(local),
      radius: 1,
      rotation: 0,
      weights: weights,
    );
  }
}

/// 转盘在滚动列表中的尺寸约束。
///
/// CustomPaint 在 ListView 的无限高度约束下会被压到 child（中心白圆 60dp）
/// 的尺寸，扇区半径比白圆还小，看起来像「转盘消失了」。这里显式给一个
/// 正方形区域：宽度跟随父级（平板上限宽避免过大），高度由 AspectRatio 推导。
class WheelSpinLayout {
  const WheelSpinLayout._();

  static Widget squareWheel(Widget wheel) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: AspectRatio(aspectRatio: 1, child: wheel),
      ),
    );
  }
}

/// 转盘播放页：支持多子转盘、点击临时禁用、允许重复、权重显示、表情。
class WheelSpinPage extends ConsumerStatefulWidget {
  const WheelSpinPage({super.key, required this.wheelId});
  final int wheelId;

  @override
  ConsumerState<WheelSpinPage> createState() => _WheelSpinPageState();
}

class _WheelSpinPageState extends ConsumerState<WheelSpinPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// 指向转盘 GestureDetector 自身的 key：hitTest 必须用它拿尺寸，
  /// 不能用 State 的 context（那是整页 RenderBox，导致只有扇区底部能点中）。
  final GlobalKey _wheelKey = GlobalKey();
  Wheel? _wheel;
  int _layerIndex = 0;

  /// 每个子转盘各自维护的「临时禁用」选项下标。
  final Map<int, Set<int>> _disabledByLayer = {};

  /// 当前静止角度与本次旋转增量。动画从 [_baseRotation] 开始，
  /// 不再每次 reset 到 0。
  double _baseRotation = 0;
  double _delta = 0;
  final math.Random _random = math.Random();
  final Set<int> _picked = {};
  String _result = '点击开始旋转';
  int? _selected;

  /// 旋转中指针当前指向的扇区下标（原应用 tempIndex）。
  int? _tempSelected;
  bool _spinning = false;

  double get _rotation => _baseRotation + _controller.value * _delta;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    );
    _load();
    // 编辑页保存后会 invalidate wheelProvider(id)。返回本页时 Navigator 可能
    // 复用同一个页面实例（initState 不会重跑），必须监听 provider 主动刷新，
    // 否则转盘还是编辑前的旧数据。
    ref.listen<AsyncValue<Wheel?>>(wheelProvider(widget.wheelId), (_, next) {
      final wheel = next.value;
      if (wheel == null || !mounted) return;
      setState(() {
        _wheel = wheel;
        _layerIndex = _layerIndex.clamp(0, wheel.layers.length - 1);
        _disabledByLayer.clear();
        _picked.clear();
        _selected = null;
        _result = '点击开始旋转';
      });
    });
  }

  /// 编辑页保存后会 pop(true)，这里显式重新读库刷新旋转页。
  Future<void> _openEditor(int id) async {
    final saved = await context.push<bool>('/wheel/edit/$id');
    if (saved == true && mounted) await _load();
  }

  Future<void> _load() async {
    final wheel =
        await ref.read(libraryRepositoryProvider).wheel(widget.wheelId);
    if (!mounted) return;
    if (wheel == null) {
      setState(() => _result = '转盘不存在或已删除');
      return;
    }
    _controller.duration = Duration(seconds: wheel.spinSeconds.clamp(1, 20));
    setState(() => _wheel = wheel);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  WheelLayer? get _layer {
    final wheel = _wheel;
    if (wheel == null || wheel.layers.isEmpty) return null;
    return wheel.layers[_layerIndex.clamp(0, wheel.layers.length - 1)];
  }

  Set<int> get _disabled =>
      _disabledByLayer.putIfAbsent(_layerIndex, () => <int>{});

  WheelPickPolicy _policyFor(Wheel wheel, WheelLayer layer) =>
      WheelPickPolicy(wheel, layer, _disabled, _picked);

  Future<void> _spin() async {
    final wheel = _wheel;
    final layer = _layer;
    if (_spinning || wheel == null || layer == null || layer.options.isEmpty)
      return;

    final policy = _policyFor(wheel, layer);
    final picked = ref.read(coreProvider).weightedPick(policy.pickOptions);
    final index = picked['index'] as int?;

    // 旋转中每帧根据当前角度反算指针指向的扇区，实时显示「选中：XX」。
    // 用显示权重与命中测试共用同一套几何，保证指向判定与点击一致。
    final displayWeights = policy.displayWeights;
    void updateTempSelected() {
      if (!mounted) return;
      final idx = WheelSpinGeometry.pointerIndexAt(
        rotation: _rotation,
        weights: displayWeights,
      );
      if (idx != _tempSelected) {
        final label = idx != null && idx < layer.options.length
            ? layer.options[idx].displayLabel
            : '—';
        setState(() {
          _tempSelected = idx;
          _result = '选中：$label';
        });
      }
    }

    setState(() {
      _spinning = true;
      _result = '正在旋转…';
      _selected = null;
      _tempSelected = null;
    });
    _controller.addListener(updateTempSelected);

    final offset = index == null
        ? 0.0
        : WheelSpinGeometry.pointerOffset(
            centerOffset: policy.angleOffsetForIndex(index),
            sectorSweep: policy.sectorSweepForIndex(index),
            random: _random.nextDouble() * 2 - 1,
          );
    // 从上一次停留角度继续转，至少 6 圈后精确停在命中扇区内（含随机偏移）。
    final end = WheelSpinGeometry.nextRotation(
      current: _baseRotation,
      offset: offset,
    );
    _delta = end - _baseRotation;
    _controller.reset();
    await _controller.forward();
    _controller.removeListener(updateTempSelected);
    if (!mounted) return;
    _baseRotation = end;
    // 关键：动画停在 value==1，若不清零 _delta，_rotation 会变成
    // _baseRotation + 1*_delta（又多转一圈多），指针指向错误扇区。
    _delta = 0;

    setState(() {
      _spinning = false;
      if (index == null) {
        _result = '没有可抽的选项，点选项可重新启用';
      } else {
        _selected = index;
        _result = '选择了：${picked['label']}';
        if (!wheel.allowDuplicates) {
          // 抽中的选项留在盘面变灰，不再从扇区里删除。
          _picked.add(index);
          final remaining =
              WheelPickPolicy(wheel, layer, _disabled, _picked).remainingCount;
          if (remaining <= 1) {
            _result = '$_result · 全部选完，点重置再来一轮';
          }
        }
      }
    });
  }

  void _toggleDisable(int index) {
    if (_spinning) return;
    setState(() {
      if (_disabled.contains(index)) {
        _disabled.remove(index);
      } else {
        _disabled.add(index);
      }
      _selected = null;
      _result = '点击开始旋转';
    });
  }

  void _reset() {
    setState(() {
      _disabled.clear();
      _picked.clear();
      _selected = null;
      _result = '点击开始旋转';
    });
  }

  void _switchLayer(int index) {
    final wheel = _wheel;
    if (_spinning || wheel == null || index < 0 || index >= wheel.layers.length)
      return;
    setState(() {
      _layerIndex = index;
      _picked.clear();
      _selected = null;
      _result = '点击开始旋转';
    });
  }

  /// 点击扇区切换该选项的临时禁用状态。
  void _onWheelTap(
      TapDownDetails details, WheelLayer layer, List<int> weights) {
    final ctx = _wheelKey.currentContext;
    final obj = ctx?.findRenderObject();
    if (obj is! RenderBox || !obj.hasSize) return;
    final center = Offset(obj.size.width / 2, obj.size.height / 2);
    final radius = math.min(obj.size.width, obj.size.height) / 2 - 8;
    // localPosition 是相对 GestureDetector 自身的坐标，正好与 center 同坐标系。
    final dx = details.localPosition.dx - center.dx;
    final dy = details.localPosition.dy - center.dy;

    final index = WheelHitTest.indexAt(
      dx: dx,
      dy: dy,
      radius: radius,
      rotation: _rotation,
      weights: weights,
    );
    if (index != null) _toggleDisable(index);
  }

  @override
  Widget build(BuildContext context) {
    final wheel = _wheel;
    if (wheel == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('转盘')),
        body: Center(
          child: _result == '转盘不存在或已删除'
              ? Text(_result)
              : const CircularProgressIndicator(),
        ),
      );
    }
    final layer = _layer;
    if (layer == null || layer.options.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(wheel.displayTitle)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('这个转盘还没有选项'),
              const SizedBox(height: AppTokens.spaceMd),
              FilledButton(
                onPressed: () => _openEditor(wheel.id!),
                child: const Text('去添加'),
              ),
            ],
          ),
        ),
      );
    }

    final policy = _policyFor(wheel, layer);
    final weights = policy.displayWeights;
    final theme = Theme.of(context);
    final landscape = Responsive.isLandscape(context);

    final body = landscape
        ? _buildLandscapeBody(wheel, layer, weights, theme)
        : ListView(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            children: [
              _buildHeader(wheel, layer),
              const SizedBox(height: AppTokens.spaceMd),
              WheelSpinLayout.squareWheel(
                _buildWheelArea(wheel, layer, weights, theme),
              ),
              ..._buildControls(wheel, layer, weights, theme),
            ],
          );

    return Scaffold(
      appBar: AppBar(
        title: Text(wheel.displayTitle),
        actions: [
          IconButton(
            tooltip: '编辑转盘',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _spinning || wheel.id == null
                ? null
                : () => _openEditor(wheel.id!),
          ),
        ],
      ),
      body: body,
    );
  }

  /// 横屏布局：左侧转盘、右侧控制区（参考原应用 LandscapeWheelScreen）。
  Widget _buildLandscapeBody(Wheel wheel, WheelLayer layer,
      List<int> weights, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.all(AppTokens.spaceSm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 左侧转盘：宽度随高度自适应，保证是正圆且不超出屏幕。
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: _buildWheelArea(wheel, layer, weights, theme),
              ),
            ),
          ),
          const SizedBox(width: AppTokens.spaceMd),
          // 右侧控制区：可滚动，容纳结果/按钮/标签/状态。
          SizedBox(
            width: 340,
            child: ListView(
              children: [
                _buildHeader(wheel, layer),
                ..._buildControls(wheel, layer, weights, theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 标题区：副标题 + 多子转盘切换。
  Widget _buildHeader(Wheel wheel, WheelLayer layer) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (wheel.subtitle.isNotEmpty)
          Center(
              child: Text(wheel.subtitle, style: theme.textTheme.bodyMedium)),
        if (wheel.layers.length > 1) ...[
          const SizedBox(height: AppTokens.spaceSm),
          Center(
            child: Text(
              '${_layerIndex + 1}/${wheel.layers.length} ${layer.displayTitle}',
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: AppTokens.spaceSm),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: wheel.layers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) => ChoiceChip(
                label: Text(wheel.layers[index].displayTitle),
                selected: index == _layerIndex,
                onSelected: _spinning ? null : (_) => _switchLayer(index),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 转盘绘制区（正圆）。
  Widget _buildWheelArea(Wheel wheel, WheelLayer layer,
      List<int> weights, ThemeData theme) {
    return GestureDetector(
      key: _wheelKey,
      onTapDown: (details) => _onWheelTap(details, layer, weights),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // RepaintBoundary 把转盘旋转的重绘隔离在这层，避免每帧带动
          // 页面其余部分（按钮、文字等）参与重绘，动画更稳。
          RepaintBoundary(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) => Transform.rotate(
                angle: _rotation,
                child: CustomPaint(
                  painter: _WheelPainter(
                    options: layer.options,
                    weights: weights,
                    showWeight: wheel.showWeight,
                    selectedIndex: _selected,
                    disabled: _disabled,
                    picked: _picked,
                  ),
                  // 中心白圆（表情所在）保持在旋转层内，随转盘一起转；
                  // 指针独立放在旋转层外，固定在正上方不跟随转动。
                  child: Center(
                    child: CircleAvatar(
                      radius: 30,
                      backgroundColor: theme.colorScheme.surface,
                      child: Text(
                        wheel.emoji.isEmpty ? '🎲' : wheel.emoji,
                        style: const TextStyle(fontSize: 26),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 指针吸附在中心白圆上边缘，尖端朝上指向正上方扇区。
          // 放在 Transform.rotate 之外，转盘旋转时指针始终固定不动。
          IgnorePointer(
            child: Center(
              child: Transform.translate(
                // 白圆半径 30 + 半个箭头高度，使箭头底边贴在白圆上沿。
                offset: const Offset(0, -40),
                child: Icon(Icons.arrow_drop_up,
                    size: 40, color: theme.colorScheme.primary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 控制区：结果、按钮、禁用标签、状态说明。
  List<Widget> _buildControls(Wheel wheel, WheelLayer layer,
      List<int> weights, ThemeData theme) {
    return [
      const SizedBox(height: AppTokens.spaceSm),
      Center(
        child: Text(
          _result,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
      ),
      const SizedBox(height: AppTokens.spaceSm),
      Wrap(
        spacing: 24,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: _spinning ? null : _spin,
            icon: const Icon(Icons.play_arrow),
            label: const Text('开始旋转'),
          ),
          OutlinedButton.icon(
            onPressed: _spinning ? null : _reset,
            icon: const Icon(Icons.restart_alt),
            label: const Text('重置'),
          ),
        ],
      ),
      const SizedBox(height: AppTokens.spaceMd),
      Text('点一下扇区或下面的标签可临时禁用 / 恢复：',
          style: theme.textTheme.bodySmall),
      const SizedBox(height: AppTokens.spaceSm),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var i = 0; i < layer.options.length; i++)
            FilterChip(
              avatar: Text(layer.options[i].emoji.isEmpty
                  ? '•'
                  : layer.options[i].emoji),
              label: Text(
                wheel.showWeight
                    ? '${layer.options[i].label} ×${weights[i]}'
                    : layer.options[i].label,
              ),
              selected: !_disabled.contains(i) && !layer.options[i].disabled,
              onSelected: _spinning ? null : (_) => _toggleDisable(i),
            ),
        ],
      ),
      const SizedBox(height: AppTokens.spaceSm),
      Center(
        child: Text(
          [
            wheel.allowDuplicates ? '允许重复' : '抽中后暂时禁用',
            wheel.useWeight ? '使用权重' : '等概率',
            wheel.showWeight ? '显示权重' : '隐藏权重',
          ].join(' · '),
          style: theme.textTheme.bodySmall,
        ),
      ),
    ];
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter({
    required this.options,
    required this.weights,
    required this.showWeight,
    required this.selectedIndex,
    required this.disabled,
    required this.picked,
  });

  final List<WheelOption> options;
  final List<int> weights;
  final bool showWeight;
  final int? selectedIndex;
  final Set<int> disabled;
  final Set<int> picked;

  static const palette = [
    Color(0xFFE45D5D),
    Color(0xFF5B7CFA),
    Color(0xFF34A853),
    Color(0xFFFBBC04),
    Color(0xFF9C27B0),
    Color(0xFFFF7043),
    Color(0xFF00ACC1),
    Color(0xFF8D6E63),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;
    final total = weights.fold<int>(0, (sum, w) => sum + (w > 0 ? w : 0));
    if (total <= 0) return;

    var startAngle = -math.pi / 2;
    for (var i = 0; i < options.length; i++) {
      final w = weights[i] > 0 ? weights[i] : 0;
      final sweep = 2 * math.pi * w / total;
      final isDisabled = options[i].disabled || disabled.contains(i);
      final base = palette[i % palette.length];
      // 手动禁用 -> 黑色；关闭允许重复时抽中过 -> 灰色；其余保持原色。
      final paintColor = isDisabled
          ? const Color(0xFF141414)
          : picked.contains(i)
              ? Colors.grey.shade600
              : base;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweep,
        true,
        Paint()
          ..color = paintColor
          ..style = PaintingStyle.fill,
      );
      if (selectedIndex == i) {
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          startAngle,
          sweep,
          true,
          Paint()..color = Colors.white.withValues(alpha: 0.28),
        );
      }

      if (sweep > 0.08) {
        final textAngle = startAngle + sweep / 2;
        final label = options[i].displayLabel;
        final textPainter = TextPainter(
          text: TextSpan(
            text: label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
          maxLines: 2,
        )..layout(maxWidth: radius * 0.9);
        canvas.save();
        canvas.translate(
          center.dx + math.cos(textAngle) * radius * 0.64,
          center.dy + math.sin(textAngle) * radius * 0.64,
        );
        canvas.rotate(textAngle + math.pi / 2);
        textPainter.paint(
            canvas, Offset(-textPainter.width / 2, -textPainter.height / 2));
        if (showWeight) {
          final weightPainter = TextPainter(
            text: TextSpan(
              text: '×$w',
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          weightPainter.paint(
            canvas,
            Offset(-weightPainter.width / 2, textPainter.height / 2 + 2),
          );
        }
        canvas.restore();
        startAngle += sweep;
      } else {
        startAngle += sweep;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WheelPainter old) =>
      old.options != options ||
      old.weights != weights ||
      old.showWeight != showWeight ||
      old.selectedIndex != selectedIndex ||
      old.disabled != disabled ||
      old.picked != picked;
}
