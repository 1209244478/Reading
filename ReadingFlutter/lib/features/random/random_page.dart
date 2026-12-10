import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';

/// 随机数 / 抛硬币的动画节奏：每隔 [interval] 掷一次，共 [times] 次，
/// 第 [times] 次的结果即为最终结果。
class RollRhythm {
  const RollRhythm({
    this.times = 10,
    this.interval = const Duration(milliseconds: 200),
  });

  final int times;
  final Duration interval;

  bool isFinal(int completed) => completed >= times;

  Duration get totalDuration => interval * times;
}

const rollRhythm = RollRhythm();

/// 随机数页：生成随机数 / 抛硬币，结果由内核计算。
class RandomPage extends ConsumerStatefulWidget {
  const RandomPage({super.key});

  @override
  ConsumerState<RandomPage> createState() => _RandomPageState();
}

class _RandomPageState extends ConsumerState<RandomPage> {
  final _minController = TextEditingController(text: '1');
  final _maxController = TextEditingController(text: '100');
  final _countController = TextEditingController(text: '1');
  List<int> _numbers = [];
  bool? _coin;
  Timer? _numberTimer;
  Timer? _coinTimer;
  bool _rollingNumbers = false;
  bool _rollingCoin = false;

  @override
  void dispose() {
    _numberTimer?.cancel();
    _coinTimer?.cancel();
    _minController.dispose();
    _maxController.dispose();
    _countController.dispose();
    super.dispose();
  }

  void _generate() {
    if (_rollingNumbers) return;
    final min = int.tryParse(_minController.text) ?? 1;
    final max = int.tryParse(_maxController.text) ?? 100;
    final count = int.tryParse(_countController.text) ?? 1;
    if (max < min || count < 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('范围或数量无效')));
      return;
    }
    final size = count > 10000 ? 10000 : count;
    setState(() => _rollingNumbers = true);
    var completed = 0;
    _numberTimer?.cancel();
    _numberTimer = Timer.periodic(rollRhythm.interval, (timer) {
      completed += 1;
      final finalRoll = rollRhythm.isFinal(completed);
      // 每一次都在完整范围内重新随机，最后一次的值即最终结果。
      final values = ref.read(coreProvider).randomInts(
            min: min,
            max: max,
            count: size,
          );
      if (finalRoll) {
        timer.cancel();
        _numberTimer = null;
      }
      if (!mounted) return;
      setState(() {
        _numbers = values;
        if (finalRoll) _rollingNumbers = false;
      });
    });
  }

  void _flip() {
    if (_rollingCoin) return;
    setState(() => _rollingCoin = true);
    var completed = 0;
    _coinTimer?.cancel();
    _coinTimer = Timer.periodic(rollRhythm.interval, (timer) {
      completed += 1;
      final finalRoll = rollRhythm.isFinal(completed);
      final result = ref.read(coreProvider).flipCoin();
      if (finalRoll) {
        timer.cancel();
        _coinTimer = null;
      }
      if (!mounted) return;
      setState(() {
        _coin = result;
        if (finalRoll) _rollingCoin = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('随机数')),
      body: ListView(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.spaceMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('生成随机数', style: theme.textTheme.titleLarge),
                  const SizedBox(height: AppTokens.spaceMd),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _minController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '最小值',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceSm),
                      Expanded(
                        child: TextField(
                          controller: _maxController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '最大值',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceSm),
                      Expanded(
                        child: TextField(
                          controller: _countController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '数量',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTokens.spaceMd),
                  FilledButton.icon(
                    onPressed: _rollingNumbers ? null : _generate,
                    icon: const Icon(Icons.casino_outlined),
                    label: Text(_rollingNumbers ? '随机中…' : '生成'),
                  ),
                  if (_numbers.isNotEmpty) ...[
                    const SizedBox(height: AppTokens.spaceMd),
                    Wrap(
                      spacing: AppTokens.spaceSm,
                      runSpacing: AppTokens.spaceSm,
                      children: _numbers
                          .map((n) => Chip(label: Text('$n')))
                          .toList(),
                    ),
                  ],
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
                  Text('抛硬币', style: theme.textTheme.titleLarge),
                  const SizedBox(height: AppTokens.spaceMd),
                  FilledButton.icon(
                    onPressed: _rollingCoin ? null : _flip,
                    icon: const Icon(Icons.flip),
                    label: Text(_rollingCoin ? '抛掷中…' : '抛一次'),
                  ),
                  if (_coin != null) ...[
                    const SizedBox(height: AppTokens.spaceMd),
                    Text(
                      _coin! ? '正面' : '反面',
                      style: theme.textTheme.displayLarge,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
