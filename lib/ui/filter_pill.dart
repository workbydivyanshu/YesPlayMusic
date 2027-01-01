// 通用组件：筛选输入胶囊（240×40）。

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme.dart';
import 'input_box.dart';
import 'icons.dart';
import 'tap.dart';

/// 列表筛选用的 240×40 搜索胶囊：放大镜 + 输入框 + 非空时的清除按钮。
/// 焦点变化或文本变化时自己重建（背景色、清除按钮显隐）。
class FilterPill extends StatelessWidget {
  const FilterPill({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.placeholder,
    this.onChanged,
    this.onEscape,
    this.width = 240,
    this.height = 40,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String placeholder;
  final ValueChanged<String>? onChanged;

  /// Called for Esc while the field has focus. Returning handled stops it.
  final KeyEventResult Function()? onEscape;
  final double width, height;

  void _clear() {
    controller.clear();
    onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        final bg = P.dark
            ? (focused ? wa(0.12) : wa(0.08))
            : (focused ? ba(0.10) : ba(0.06));
        return GestureDetector(
          onTap: focusNode.requestFocus,
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, e) {
              if (onEscape == null ||
                  e is! KeyDownEvent ||
                  e.logicalKey != LogicalKeyboardKey.escape) {
                return KeyEventResult.ignored;
              }
              return onEscape!();
            },
            child: AnimatedContainer(
              duration: fast,
              width: width,
              height: height,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: squircle(height / 2, color: bg),
              child: Row(
                children: [
                  Ico('search', size: 16, color: P.faint),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InputBox(
                      controller: controller,
                      focusNode: focusNode,
                      placeholder: placeholder,
                      onChanged: onChanged,
                    ),
                  ),
                  if (controller.text.isNotEmpty)
                    Tap(
                      onTap: _clear,
                      builder: (_, h, _) =>
                          Ico('close', size: 16, color: h ? P.ink : P.faint),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
