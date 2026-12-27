import 'package:flutter_riverpod/flutter_riverpod.dart';

class ToastMessage {
  const ToastMessage(this.id, this.text);

  final int id;
  final String text;
}

/// 全局单条 Toast（旧版 `toast()`：新消息替换旧消息，3.8 秒后自动消失）。
final toastProvider = NotifierProvider<ToastNotifier, ToastMessage?>(
  ToastNotifier.new,
);

class ToastNotifier extends Notifier<ToastMessage?> {
  int _seq = 0;

  @override
  ToastMessage? build() => null;

  void show(String text) {
    if (text.isEmpty) return;
    _seq++;
    state = ToastMessage(_seq, text);
  }

  void clear([int? id]) {
    if (id != null && state?.id != id) return;
    state = null;
  }
}

/// 供 StateNotifier / ProviderContainer 等非 Widget 上下文使用。
void showToastRef(Ref ref, String text) {
  ref.read(toastProvider.notifier).show(text);
}
