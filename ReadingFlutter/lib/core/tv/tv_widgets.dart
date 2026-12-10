import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tv_theme.dart';

/// TV 遥控器焦点感知按钮：聚焦时亮黄填充 + 放大 + 硬阴影（新粗野主义）。
/// 自动处理 OK/回车键激活。
class TvActionChip extends StatefulWidget {
  const TvActionChip({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.accent,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final Color? accent;
  final bool autofocus;

  @override
  State<TvActionChip> createState() => _TvActionChipState();
}

class _TvActionChipState extends State<TvActionChip> {
  bool _focused = false;
  late final FocusNode _node;

  @override
  void initState() {
    super.initState();
    _node = FocusNode(debugLabel: 'TvActionChip:${widget.label}');
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _node.requestFocus());
    }
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final bg = _focused ? (widget.accent ?? TvTokens.yellow) : TvTokens.ink;
    final fg = _focused ? TvTokens.ink : TvTokens.paper;
    return Focus(
      focusNode: _node,
      onKeyEvent: _handleKey,
      onFocusChange: (hasFocus) => setState(() => _focused = hasFocus),
      child: AnimatedScale(
        scale: _focused ? TvTokens.focusScale : 1.0,
        duration: TvTokens.focusMotion,
        curve: Curves.easeOutQuint,
        child: AnimatedContainer(
          duration: TvTokens.focusMotion,
          constraints: const BoxConstraints(minHeight: 56, minWidth: 120),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(TvTokens.cardRadius),
            boxShadow: _focused
                ? const [BoxShadow(offset: Offset(6, 6), color: TvTokens.ink)]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, color: fg, size: 22),
                const SizedBox(width: 8),
              ],
              Text(
                widget.label,
                style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 16),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// TV 端卡片：聚焦时黄色描边 + 硬阴影。用于书架/合集网格。
class TvFocusCard extends StatefulWidget {
  const TvFocusCard({super.key, required this.child, required this.onTap});

  final Widget child;
  final VoidCallback onTap;

  @override
  State<TvFocusCard> createState() => _TvFocusCardState();
}

class _TvFocusCardState extends State<TvFocusCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: (node, event) {
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      onFocusChange: (v) => setState(() => _focused = v),
      child: AnimatedScale(
        scale: _focused ? TvTokens.focusScale : 1.0,
        duration: TvTokens.focusMotion,
        child: AnimatedContainer(
          duration: TvTokens.focusMotion,
          decoration: BoxDecoration(
            color: TvTokens.surface,
            borderRadius: BorderRadius.circular(TvTokens.cardRadius),
            border: _focused
                ? Border.all(color: TvTokens.yellow, width: 4)
                : Border.all(color: TvTokens.surfaceAlt, width: 1),
            boxShadow: _focused
                ? const [BoxShadow(offset: Offset(8, 8), color: TvTokens.ink)]
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: widget.onTap, child: widget.child),
        ),
      ),
    );
  }
}
