import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/format.dart';
import '../data/scanning/scanner.dart';
import 'backend_providers.dart';
import 'library_providers.dart';
import 'toast_provider.dart';
import 'ui_prefs_provider.dart';

class ScanViewState {
  const ScanViewState({
    this.scanning = false,
    this.mode = 'quick',
    this.done = 0,
    this.total = 0,
    this.current = '',
    this.targets = const [],
    this.startedAt = 0,
    this.lastDone = 0,
    this.summary,
    this.error,
  });

  final bool scanning;
  final String mode;
  final int done;
  final int total;
  final String current;
  final List<String> targets;
  final int startedAt;
  final int lastDone;
  final Map<String, dynamic>? summary;
  final String? error;

  /// 统计区的扫描进度文字（旧版 `pollScan` 中的 `#stats`）。
  String get progressLabel {
    final where = current.isNotEmpty ? current : targets.join('、');
    return '${scanModeLabel(mode)} · $where · $done/${total > 0 ? total : '?'}';
  }
}

final scanControllerProvider = NotifierProvider<ScanController, ScanViewState>(
  ScanController.new,
);

/// 扫描状态机：把仓库扫描器的实时进度同步到界面，并在完成时弹出汇总 Toast。
class ScanController extends Notifier<ScanViewState> {
  Timer? _timer;
  int _runSeq = 0;

  @override
  ScanViewState build() {
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
    });
    return const ScanViewState();
  }

  bool get scanning => state.scanning;

  ScanViewState _snapshot(ScanState s, {required bool scanning}) =>
      ScanViewState(
        scanning: scanning,
        mode: s.mode,
        done: s.done,
        total: s.total,
        current: s.current,
        targets: List<String>.of(s.targets),
        startedAt: s.startedAt,
        lastDone: s.lastDone,
        summary: s.summary,
        error: s.error,
      );

  void _sync(ScanState s) {
    final next = _snapshot(s, scanning: s.running);
    final prev = state;
    if (prev.scanning == next.scanning &&
        prev.mode == next.mode &&
        prev.done == next.done &&
        prev.total == next.total &&
        prev.current == next.current &&
        prev.startedAt == next.startedAt &&
        prev.error == next.error &&
        identical(prev.summary, next.summary)) {
      return;
    }
    state = next;
  }

  /// 由 `Backend.requestScan` 校验通过后回调；实际执行扫描并驱动进度。
  Future<void> startFromBody(Map<String, dynamic> body) async {
    final repo = ref.read(libraryRepositoryProvider);
    final modeRaw = body['mode'];
    final mode = modeRaw is String ? modeRaw : 'quick';
    final seq = ++_runSeq;
    _timer?.cancel();
    _timer = null;
    state = ScanViewState(scanning: true, mode: mode);
    final future = repo.scan(
      mode: body['mode'],
      roots: body['roots'],
      dirs: body['dirs'],
    );
    final scanner = repo.lastScanner;
    if (scanner != null) {
      _sync(scanner.state);
      _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (seq != _runSeq) return;
        final current = repo.lastScanner;
        if (current != null) _sync(current.state);
      });
    }
    try {
      await future;
    } catch (e) {
      _timer?.cancel();
      _timer = null;
      if (seq != _runSeq) return;
      state = ScanViewState(scanning: false, mode: mode, error: '$e');
      ref.read(toastProvider.notifier).show('扫描失败：$e');
      return;
    }
    _timer?.cancel();
    _timer = null;
    if (seq != _runSeq) return;
    final finalScanner = repo.lastScanner;
    final st = finalScanner?.state;
    if (st == null) {
      state = ScanViewState(scanning: false, mode: mode);
      return;
    }
    state = _snapshot(st, scanning: false);
    final summary = st.summary;
    if (summary != null) {
      ref
          .read(toastProvider.notifier)
          .show(scanSummaryToast(summary: summary, failed: st.error != null));
    }
  }
}

/// 通过 Backend 发起扫描（与 AI 任务互斥、参数校验），并负责启动提示与偏好记忆。
///
/// 返回 true 表示扫描已开始。
Future<bool> requestScanWithToast(
  WidgetRef ref,
  Map<String, dynamic>? body, {
  bool rememberPrefs = false,
}) async {
  final backend = ref.read(backendProvider);
  final result = await backend.requestScan(body);
  if (!result.ok) {
    ref
        .read(toastProvider.notifier)
        .show('${result.body['error'] ?? '扫描启动失败'}');
    return false;
  }
  final mode = body?['mode'] is String ? body!['mode'] as String : 'quick';
  final prefs = ref.read(uiPrefsProvider.notifier);
  if (rememberPrefs) {
    final rootsRaw = body?['roots'];
    final dirsRaw = body?['dirs'];
    prefs.setScanPrefs(
      mode: mode,
      roots: rootsRaw is List ? [for (final r in rootsRaw) '$r'] : null,
      dirs: dirsRaw is List ? [for (final d in dirsRaw) '$d'] : const [],
    );
  } else if (body?['mode'] is String) {
    prefs.setLastScanMode(mode);
  }
  ref.read(toastProvider.notifier).show('已开始${scanModeLabel(mode)}，后台进行');
  return true;
}
