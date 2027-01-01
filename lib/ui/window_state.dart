// 窗口状态：由原生 runner 通过 yesplaymusic/window 的 state 回报。
// 默认值保持窗口存在/激活/非最大化/非全屏，表单里只读即可。

import 'package:flutter/foundation.dart';

final windowMaximized = ValueNotifier<bool>(false);
final windowActive = ValueNotifier<bool>(true);
final windowFullScreen = ValueNotifier<bool>(false);
