// 通用组件：带占位文字的单行输入框。

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme.dart';
import 'selection_gestures.dart';

class InputBox extends StatefulWidget {
  const InputBox({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.placeholder,
    this.size = 13,
    this.weight = FontWeight.w500,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.color,
    this.maxLength,
  });

  /// 最多多少个字（按字符算，不是 UTF-16 单元）。
  final int? maxLength;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String placeholder;
  final double size;
  final FontWeight weight;
  final ValueChanged<String>? onChanged, onSubmitted;
  final bool autofocus;
  final Color? color;

  @override
  State<InputBox> createState() => _InputBoxState();
}

class _InputBoxState extends State<InputBox> {
  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        ListenableBuilder(
          listenable: widget.controller,
          builder: (_, _) => widget.controller.text.isEmpty
              ? IgnorePointer(
                  child: tx(
                    widget.placeholder,
                    widget.size,
                    w: widget.weight,
                    c: P.faint,
                  ),
                )
              : const SizedBox.shrink(),
        ),
        SelectionGestures(
          builder: (_, key) => EditableText(
            key: key,
            rendererIgnoresPointer: true,
            controller: widget.controller,
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            style: ts(widget.size, w: widget.weight, c: widget.color ?? P.ink),
            cursorColor: accent,
            inputFormatters: [
              if (widget.maxLength != null)
                LengthLimitingTextInputFormatter(widget.maxLength),
            ],
            backgroundCursorColor: P.muted,
            selectionColor: accent.withValues(alpha: 0.35),
            cursorWidth: 2,
            cursorRadius: const Radius.circular(1),
            onChanged: widget.onChanged,
            onSubmitted: widget.onSubmitted,
            maxLines: 1,
          ),
        ),
      ],
    );
  }
}
