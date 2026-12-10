import '../../data/models.dart';

/// 转盘的纯抽取策略：供旋转页与单测共用。
///
/// - 临时禁用的选项权重为 0，不参与抽取，但仍留在扇区里（灰色显示）
/// - useWeight 关闭时所有可用选项等权
/// - useWeight 开启时权重至少为 1，避免出现负权重
class WheelPickPolicy {
  WheelPickPolicy(this.wheel, this.layer, this.disabled,
      [this.picked = const {}]);

  final Wheel wheel;
  final WheelLayer layer;
  final Set<int> disabled;

  /// 已抽中的下标：关闭允许重复时不再参与抽取，但仍留在盘面显示为灰色。
  final Set<int> picked;

  List<int> get weights => [
        for (var i = 0; i < layer.options.length; i++)
          (disabled.contains(i) ||
                  picked.contains(i) ||
                  layer.options[i].disabled)
              ? 0
              : (wheel.useWeight
                  ? (layer.options[i].weight > 0 ? layer.options[i].weight : 1)
                  : 1),
      ];

  /// 绘制 / 命中用的扇区权重：参考原应用 calculateSectorAngles，
  /// 只有「使用权重」且「显示权重」同时开启时才按权重划分扇区大小，
  /// 否则扇区等分。注意抽取概率 weights 仍只由 useWeight 决定——
  /// 可以「按权重抽取」但「扇区等分不体现大小差异」。
  /// 禁用 / 已抽中的选项保留其扇区占位（灰色显示），不从盘面消失。
  List<int> get displayWeights => [
        for (var i = 0; i < layer.options.length; i++)
          wheel.useWeight && wheel.showWeight
              ? (layer.options[i].weight > 0 ? layer.options[i].weight : 1)
              : 1,
      ];

  List<Map<String, dynamic>> get pickOptions => [
        for (var i = 0; i < layer.options.length; i++)
          {'label': layer.options[i].displayLabel, 'weight': weights[i]},
      ];

  /// 剩余可用选项数量；为 0 时应提示重置。
  int get remainingCount => weights.where((w) => w > 0).length;

  /// 命中扇形中心相对起点（-π/2）的角度偏移。
  double angleOffsetForIndex(int index) {
    final w = displayWeights;
    final total = w.fold<int>(0, (sum, value) => sum + (value > 0 ? value : 0));
    if (total <= 0 || index < 0 || index >= w.length) return 0;
    var offset = 0.0;
    for (var i = 0; i < index; i++) {
      final weight = w[i] > 0 ? w[i] : 0;
      offset += 2 * 3.141592653589793 * weight / total;
    }
    return offset + sectorSweepForIndex(index) / 2;
  }

  /// 指定扇区的角度跨度（弧度）。用于计算指针随机偏移范围。
  double sectorSweepForIndex(int index) {
    const circumference = 2 * 3.141592653589793;
    final w = displayWeights;
    final total = w.fold<int>(0, (sum, value) => sum + (value > 0 ? value : 0));
    if (total <= 0 || index < 0 || index >= w.length) return 0;
    return circumference * (w[index] > 0 ? w[index] : 0) / total;
  }
}
