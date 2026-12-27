import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';

/// 全局 Toast 宿主：叠在页面之上，底部居中显示最新一条消息，3.8 秒后自动收起。
class ToastHost extends ConsumerStatefulWidget {
  const ToastHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ToastHost> createState() => _ToastHostState();
}

class _ToastHostState extends ConsumerState<ToastHost> {
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _scheduleDismiss(ToastMessage? next) {
    _timer?.cancel();
    if (next == null) return;
    _timer = Timer(const Duration(milliseconds: 3800), () {
      if (!mounted) return;
      ref.read(toastProvider.notifier).clear(next.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ToastMessage?>(toastProvider, (_, next) => _scheduleDismiss(next));
    final toast = ref.watch(toastProvider);
    final archive = context.archive;
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          left: 24,
          right: 24,
          bottom: 34,
          child: Center(
            child: IgnorePointer(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.25),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: toast == null
                    ? const SizedBox.shrink(key: ValueKey('toast-none'))
                    : Container(
                        key: ValueKey('toast-${toast.id}'),
                        constraints: const BoxConstraints(maxWidth: 760),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1C1824).withValues(alpha: 0.97),
                          borderRadius: BorderRadius.circular(ArchiveRadii.pill),
                          border: Border.all(color: archive.tint(0.38)),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x99000000),
                              blurRadius: 28,
                              offset: Offset(0, 10),
                              spreadRadius: -8,
                            ),
                          ],
                        ),
                        child: Text(
                          toast.text,
                          textAlign: TextAlign.center,
                          // Toast 位于 MaterialApp.builder 中、不在 Material 之下，
                          // 不显式指定 none 会继承兜底样式的黄色双下划线。
                          style: TextStyle(
                            fontFamily: ArchiveFonts.sans,
                            fontFamilyFallback: ArchiveFonts.sansFallback,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            height: 1.4,
                            color: archive.text,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
