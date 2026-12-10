import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_tokens.dart';
import '../../core/theme/responsive.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import 'wheel_emoji_picker.dart';

/// 转盘编辑页：表情、标签、三个开关、多子转盘、选项权重与临时禁用初始值。
class WheelEditorPage extends ConsumerStatefulWidget {
  const WheelEditorPage({
    super.key,
    this.wheelId = 0,
    this.templateId = 0,
  });
  final int wheelId;

  /// 非 0 时表示从模板新建：预填内容但不写库，保存时才创建转盘。
  final int templateId;

  @override
  ConsumerState<WheelEditorPage> createState() => _WheelEditorPageState();
}

class _WheelEditorPageState extends ConsumerState<WheelEditorPage> {
  final _titleController = TextEditingController();
  final _subtitleController = TextEditingController();
  final _optionController = TextEditingController();
  final _tagController = TextEditingController();
  final _layerTitleController = TextEditingController();

  List<WheelLayer> _layers = [];
  List<String> _tags = [];
  String _emoji = '😀';
  int _spinSeconds = 4;
  bool _allowDuplicates = true;
  bool _useWeight = true;
  bool _showWeight = false;
  int _layerIndex = 0;
  int? _createdAt;
  bool _loaded = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.templateId != 0) {
      final templateWheel = await ref
          .read(libraryRepositoryProvider)
          .wheelFromTemplate(widget.templateId);
      if (templateWheel != null) _applyWheel(templateWheel);
      if (mounted) setState(() => _loaded = true);
      return;
    }
    if (widget.wheelId == 0) {
      _titleController.text = '我的转盘';
      _layers = [
        WheelLayer(
          title: '选项',
          options: [
            WheelOption(label: '选项 A', emoji: '🍔'),
            WheelOption(label: '选项 B', emoji: '🍜'),
            WheelOption(label: '选项 C', emoji: '🍕'),
          ],
        ),
      ];
      setState(() => _loaded = true);
      return;
    }
    final wheel =
        await ref.read(libraryRepositoryProvider).wheel(widget.wheelId);
    if (wheel == null) {
      if (mounted) setState(() => _loaded = true);
      return;
    }
    _applyWheel(wheel);
    if (mounted) setState(() => _loaded = true);
  }

  void _applyWheel(Wheel wheel) {
    _titleController.text = wheel.title;
    _subtitleController.text = wheel.subtitle;
    _layers = wheel.layers
        .map((l) => WheelLayer(
              title: l.title,
              emoji: l.emoji,
              options: List<WheelOption>.from(l.options),
            ))
        .toList();
    if (_layers.isEmpty) {
      _layers = [WheelLayer(title: '选项', options: <WheelOption>[])];
    }
    _tags = List<String>.from(wheel.tags);
    _emoji = wheel.emoji;
    _spinSeconds = wheel.spinSeconds;
    _allowDuplicates = wheel.allowDuplicates;
    _useWeight = wheel.useWeight;
    _showWeight = wheel.showWeight;
    _createdAt = widget.templateId != 0 ? null : wheel.createdAt;
    _layerIndex = 0;
    _layerTitleController.text = _layer.title;
  }

  WheelLayer get _layer => _layers[_layerIndex.clamp(0, _layers.length - 1)];

  @override
  void dispose() {
    _titleController.dispose();
    _subtitleController.dispose();
    _optionController.dispose();
    _tagController.dispose();
    _layerTitleController.dispose();
    super.dispose();
  }

  void _setLayer(WheelLayer layer) {
    _layers[_layerIndex] = layer;
    setState(() {});
  }

  void _addOption() {
    final label = _optionController.text.trim();
    if (label.isEmpty) return;
    _setLayer(_layer.copyWith(
      options: [
        ..._layer.options,
        WheelOption(label: label, weight: 1),
      ],
    ));
    _optionController.clear();
  }

  void _addTag() {
    final tag = _tagController.text.trim();
    if (tag.isEmpty || _tags.contains(tag)) return;
    setState(() {
      _tags.add(tag);
      _tagController.clear();
    });
  }

  void _addLayer() {
    setState(() {
      _layers.add(WheelLayer(
        title: '子转盘 ${_layers.length + 1}',
        options: [
          WheelOption(label: '选项 A', emoji: '🎲'),
          WheelOption(label: '选项 B', emoji: '🎯'),
        ],
      ));
      _layerIndex = _layers.length - 1;
      _layerTitleController.text = _layer.title;
    });
  }

  void _removeLayer(int index) {
    if (_layers.length <= 1) return;
    setState(() {
      _layers.removeAt(index);
      _layerIndex = _layerIndex.clamp(0, _layers.length - 1);
      _layerTitleController.text = _layer.title;
    });
  }

  Future<void> _pickWheelEmoji() async {
    final emoji = await showWheelEmojiPicker(context, current: _emoji);
    if (emoji != null) setState(() => _emoji = emoji);
  }

  Future<void> _pickLayerEmoji() async {
    final emoji = await showWheelEmojiPicker(context, current: _layer.emoji);
    if (emoji != null) _setLayer(_layer.copyWith(emoji: emoji));
  }

  Future<void> _pickOptionEmoji(int index) async {
    final emoji = await showWheelEmojiPicker(context,
        current: _layer.options[index].emoji);
    if (emoji == null) return;
    final options = List<WheelOption>.from(_layer.options);
    options[index] = options[index].copyWith(emoji: emoji);
    _setLayer(_layer.copyWith(options: options));
  }

  Future<bool> _persist() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      _toast('请填写转盘名称');
      return false;
    }
    final allOptions = _layers.expand((l) => l.options).toList();
    if (allOptions.isEmpty) {
      _toast('至少添加一个选项');
      return false;
    }
    if (_layers.any((l) => l.title.trim().isEmpty)) {
      _toast('请填写子转盘名称');
      return false;
    }
    setState(() => _saving = true);
    try {
      final layers = [
        for (var i = 0; i < _layers.length; i++)
          WheelLayer(
            title: i == _layerIndex
                ? _layerTitleController.text.trim()
                : _layers[i].title,
            emoji: _layers[i].emoji,
            options: _layers[i].options,
          ),
      ];
      final wheel = Wheel(
        id: widget.wheelId == 0 ? null : widget.wheelId,
        title: title,
        subtitle: _subtitleController.text.trim(),
        emoji: _emoji,
        layers: layers,
        spinSeconds: _spinSeconds,
        allowDuplicates: _allowDuplicates,
        useWeight: _useWeight,
        showWeight: _showWeight,
        createdAt: _createdAt ?? DateTime.now().millisecondsSinceEpoch,
        tags: _tags,
      );
      await ref.read(libraryRepositoryProvider).saveWheel(wheel);
      // 关键：编辑页保存后必须让列表、标签和详情 provider 失效，
      // 否则返回列表页 / 旋转页看到的还是编辑前的数据。
      ref.invalidate(wheelsProvider);
      ref.invalidate(wheelTagsProvider);
      if (widget.wheelId != 0) {
        ref.invalidate(wheelProvider(widget.wheelId));
      }
      return true;
    } catch (e) {
      if (mounted) _toast('保存失败: $e');
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveAndPop() async {
    // 带回 true：调用方（尤其是旋转页）据此重新加载刚保存的转盘。
    if (await _persist() && mounted) context.pop(true);
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final landscape = Responsive.isLandscape(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    // 本页是独立 push 路由，不在 AppShell 内：横屏时左右安全区要自己避让。
    final edgePadding = EdgeInsets.only(
      left: AppTokens.spaceMd + viewPadding.left,
      right: AppTokens.spaceMd + viewPadding.right,
      top: AppTokens.spaceSm,
      bottom: AppTokens.spaceMd + viewPadding.bottom,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.wheelId == 0 ? '新建转盘' : '编辑转盘'),
        actions: [
          IconButton(
            tooltip: '保存',
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check),
            onPressed: _saving ? null : _saveAndPop,
          ),
        ],
      ),
      body: landscape
          ? Padding(
              padding: edgePadding,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.only(right: AppTokens.spaceSm),
                      children: [
                        _centered(basicWidth, [
                          ..._basicSections(),
                          const SizedBox(height: AppTokens.spaceMd),
                          _tagSection(),
                          const SizedBox(height: AppTokens.spaceMd),
                          _layerSection(),
                        ]),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.only(left: AppTokens.spaceSm),
                      children: [
                        _centered(optionWidth, [
                          _optionSection(),
                          const SizedBox(height: AppTokens.spaceMd),
                          _settingSection(),
                          const SizedBox(height: AppTokens.spaceMd),
                          _saveButton(),
                        ]),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : ListView(
              padding: edgePadding,
              children: [
                _centered(portraitWidth, [
                  ..._basicSections(),
                  const SizedBox(height: AppTokens.spaceMd),
                  _tagSection(),
                  const SizedBox(height: AppTokens.spaceMd),
                  _layerSection(),
                  const SizedBox(height: AppTokens.spaceMd),
                  _optionSection(),
                  const SizedBox(height: AppTokens.spaceMd),
                  _settingSection(),
                  const SizedBox(height: AppTokens.spaceLg),
                  _saveButton(),
                ]),
              ],
            ),
    );
  }

  static const double portraitWidth = 600;
  static const double basicWidth = 560;
  static const double optionWidth = 600;

  /// 限宽居中：横竖屏都不让内容无限拉伸，避免平板上控件散落。
  Widget _centered(double maxWidth, List<Widget> children) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  /// 带图标标题的分区卡片，统一视觉层级与间距。
  Widget _sectionCard({
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: AppTokens.spaceSm),
                Text(
                  title,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.spaceMd),
            ...children,
          ],
        ),
      ),
    );
  }

  List<Widget> _basicSections() {
    return [
      _sectionCard(
        icon: Icons.tune,
        title: '转盘信息',
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              child: Text(_emoji.isEmpty ? '🎲' : _emoji,
                  style: const TextStyle(fontSize: 24)),
            ),
            title: const Text('转盘表情'),
            trailing: TextButton(
                onPressed: _pickWheelEmoji, child: const Text('更换')),
          ),
          TextField(
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: '转盘名称',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppTokens.spaceSm),
          TextField(
            controller: _subtitleController,
            decoration: const InputDecoration(
              labelText: '副标题（可选）',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _tagSection() {
    return _sectionCard(
      icon: Icons.sell_outlined,
      title: '标签',
      children: [
        Wrap(
          spacing: AppTokens.spaceSm,
          runSpacing: AppTokens.spaceSm,
          children: [
            for (final tag in _tags)
              Chip(
                label: Text(tag),
                onDeleted: () => setState(() => _tags.remove(tag)),
              ),
          ],
        ),
        const SizedBox(height: AppTokens.spaceSm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _tagController,
                decoration: const InputDecoration(
                  labelText: '新标签',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _addTag(),
              ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            TextButton(onPressed: _addTag, child: const Text('添加')),
          ],
        ),
      ],
    );
  }

  Widget _layerSection() {
    return _sectionCard(
      icon: Icons.layers_outlined,
      title: '子转盘（${_layers.length}）',
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _addLayer,
            icon: const Icon(Icons.add_circle_outline),
            label: const Text('添加子转盘'),
          ),
        ),
        Wrap(
          spacing: AppTokens.spaceSm,
          runSpacing: AppTokens.spaceSm,
          children: [
            for (var i = 0; i < _layers.length; i++)
              ChoiceChip(
                label: Text(_layers[i].displayTitle),
                selected: i == _layerIndex,
                onSelected: (_) => setState(() {
                  _layerIndex = i;
                  _layerTitleController.text = _layers[i].title;
                }),
              ),
          ],
        ),
        const SizedBox(height: AppTokens.spaceSm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _layerTitleController,
                decoration: const InputDecoration(
                  labelText: '子转盘名称',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => _setLayer(_layer.copyWith(title: v)),
              ),
            ),
            _iconAction(
              icon: Text(_layer.emoji.isEmpty ? '🎲' : _layer.emoji,
                  style: const TextStyle(fontSize: 20)),
              tooltip: '子转盘表情',
              onPressed: _pickLayerEmoji,
            ),
            if (_layers.length > 1)
              _iconAction(
                icon: const Icon(Icons.delete_outline),
                tooltip: '删除这个子转盘',
                color: Colors.redAccent,
                onPressed: () => _removeLayer(_layerIndex),
              ),
          ],
        ),
      ],
    );
  }

  Widget _optionSection() {
    return _sectionCard(
      icon: Icons.list_alt,
      title: '选项（${_layer.options.length}）',
      children: [
        ..._layer.options.asMap().entries.map(
              (entry) => _optionTile(entry.key, entry.value),
            ),
        const SizedBox(height: AppTokens.spaceSm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _optionController,
                decoration: const InputDecoration(
                  labelText: '新选项',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _addOption(),
              ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            FilledButton(
                onPressed: _addOption, child: const Text('添加')),
          ],
        ),
      ],
    );
  }

  /// 选项卡片：emoji 按钮 + 纯文字 label（不再重复 emoji）+ 权重步进 + 禁用 + 删除。
  Widget _optionTile(int index, WheelOption option) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: AppTokens.spaceSm),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.spaceSm, vertical: AppTokens.spaceXs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _iconAction(
                  icon: Text(option.emoji.isEmpty ? '▪️' : option.emoji,
                      style: const TextStyle(fontSize: 20)),
                  tooltip: '选项表情',
                  onPressed: () => _pickOptionEmoji(index),
                ),
                Expanded(
                  child: Text(
                    option.label.isEmpty ? '（未命名）' : option.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTokens.fontBody,
                      color: option.disabled
                          ? theme.colorScheme.onSurface.withValues(alpha: 0.5)
                          : theme.colorScheme.onSurface,
                      decoration:
                          option.disabled ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                _iconAction(
                  icon: const Icon(Icons.delete_outline, size: 20),
                  tooltip: '删除选项',
                  color: Colors.redAccent,
                  onPressed: () => _setLayer(_layer.copyWith(
                    options: List<WheelOption>.from(_layer.options)
                      ..removeAt(index),
                  )),
                ),
              ],
            ),
            if (_useWeight)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  const Text('权重'),
                  _iconAction(
                    icon: const Icon(Icons.remove_circle_outline, size: 20),
                    tooltip: '减小权重',
                    onPressed: () => _updateOption(index,
                        weight: (option.weight - 1).clamp(1, 999)),
                  ),
                  SizedBox(
                    width: 28,
                    child: Center(child: Text('${option.weight}')),
                  ),
                  _iconAction(
                    icon: const Icon(Icons.add_circle_outline, size: 20),
                    tooltip: '增大权重',
                    onPressed: () => _updateOption(index,
                        weight: (option.weight + 1).clamp(1, 999)),
                  ),
                ],
              ),
            // 选项级「临时禁用」暂时隐藏：当前无使用场景，
            // 需要禁用请到转盘旋转页点扇区（那里才是真正生效的地方）。
          ],
        ),
      ),
    );
  }

  void _updateOption(int index, {int? weight}) {
    final options = List<WheelOption>.from(_layer.options);
    options[index] = options[index].copyWith(weight: weight);
    _setLayer(_layer.copyWith(options: options));
  }

  /// 统一 48dp 点击热区的图标按钮。
  Widget _iconAction({
    required Widget icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color? color,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: icon,
      color: color,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      onPressed: onPressed,
    );
  }

  Widget _settingSection() {
    return _sectionCard(
      icon: Icons.settings_outlined,
      title: '设置',
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('允许重复'),
          subtitle: const Text('关闭后抽中的选项会临时禁用，直到点重置'),
          value: _allowDuplicates,
          onChanged: (v) => setState(() => _allowDuplicates = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('使用权重'),
          subtitle: const Text('关闭后所有选项等概率'),
          value: _useWeight,
          onChanged: (v) => setState(() => _useWeight = v),
        ),
        // 显示权重依附于使用权重：关闭使用权重后该设置无意义，直接隐藏。
        if (_useWeight)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('显示权重'),
            subtitle: const Text('在转盘扇区上显示权重数字'),
            value: _showWeight,
            onChanged: (v) => setState(() => _showWeight = v),
          ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('旋转时长'),
          trailing: DropdownButton<int>(
            value: _spinSeconds,
            items: const [
              DropdownMenuItem(value: 2, child: Text('2 秒')),
              DropdownMenuItem(value: 4, child: Text('4 秒')),
              DropdownMenuItem(value: 6, child: Text('6 秒')),
              DropdownMenuItem(value: 8, child: Text('8 秒')),
            ],
            onChanged: (v) => setState(() => _spinSeconds = v ?? 4),
          ),
        ),
      ],
    );
  }

  Widget _saveButton() {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: _saving ? null : _saveAndPop,
        icon: const Icon(Icons.save_outlined),
        label: Text(_saving ? '保存中…' : '保存转盘'),
      ),
    );
  }
}

