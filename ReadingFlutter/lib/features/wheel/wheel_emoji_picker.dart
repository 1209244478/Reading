import 'package:flutter/material.dart';

import '../../data/wheel_catalog.dart';

/// 表情选择弹层：转盘标题、子转盘标题、选项共用。
Future<String?> showWheelEmojiPicker(
  BuildContext context, {
  String? current,
}) =>
    showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('选择表情', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  TextButton(
                    onPressed: () => Navigator.pop(context, ''),
                    child: const Text('清除'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 260,
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 8,
                    crossAxisSpacing: 4,
                    mainAxisSpacing: 4,
                  ),
                  itemCount: wheelEmojis.length,
                  itemBuilder: (context, index) {
                    final emoji = wheelEmojis[index];
                    return InkWell(
                      onTap: () => Navigator.pop(context, emoji),
                      child: Container(
                        decoration: BoxDecoration(
                          color: emoji == current
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        alignment: Alignment.center,
                        child: Text(emoji, style: const TextStyle(fontSize: 24)),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
