import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend_providers.dart';
import 'library_providers.dart';
import 'toast_provider.dart';

const Object _keep = Object();

class BatchState {
  const BatchState({
    this.mode = false,
    this.selected = const {},
    this.type = 2,
    this.jobId,
    this.running = false,
    this.stopping = false,
    this.progressText = '',
    this.total = 0,
  });

  /// 是否处于批量选择模式。
  final bool mode;
  final Set<String> selected;

  /// 目标 Bangumi 收藏状态（1 想看 / 2 看过 / 3 在看 / 4 搁置 / 5 抛弃 / 0 取消收藏）。
  final int type;
  final String? jobId;
  final bool running;
  final bool stopping;
  final String progressText;
  final int total;

  bool get busy => jobId != null;

  BatchState copyWith({
    bool? mode,
    Set<String>? selected,
    int? type,
    Object? jobId = _keep,
    bool? running,
    bool? stopping,
    String? progressText,
    int? total,
  }) => BatchState(
    mode: mode ?? this.mode,
    selected: selected ?? this.selected,
    type: type ?? this.type,
    jobId: identical(jobId, _keep) ? this.jobId : jobId as String?,
    running: running ?? this.running,
    stopping: stopping ?? this.stopping,
    progressText: progressText ?? this.progressText,
    total: total ?? this.total,
  );
}

final batchProvider = NotifierProvider<BatchNotifier, BatchState>(
  BatchNotifier.new,
);

int _n(Object? v) => v is num ? v.toInt() : 0;

/// 批量修改 Bangumi 收藏状态（旧版 `batchMode` / `pollBatchJob` / `applyBatch`）。
class BatchNotifier extends Notifier<BatchState> {
  Timer? _timer;
  int _pollSeq = 0;

  @override
  BatchState build() {
    ref.onDispose(() {
      _pollSeq++;
      _timer?.cancel();
      _timer = null;
    });
    return const BatchState();
  }

  void toggleMode() {
    if (state.mode) {
      if (state.busy) {
        ref.read(toastProvider.notifier).show('批量任务进行中，请用「停止剩余」');
        return;
      }
      exitMode();
      return;
    }
    state = BatchState(mode: true, type: state.type);
  }

  void exitMode() {
    _pollSeq++;
    _timer?.cancel();
    _timer = null;
    state = BatchState(type: state.type);
  }

  void toggleSelect(String id) {
    if (id.isEmpty) return;
    final next = Set<String>.of(state.selected);
    if (!next.remove(id)) next.add(id);
    state = state.copyWith(selected: next);
  }

  void setType(int type) {
    if (state.type == type) return;
    state = state.copyWith(type: type);
  }

  Future<void> apply() async {
    if (state.busy || state.selected.isEmpty) return;
    final backend = ref.read(backendProvider);
    Map<String, dynamic> body;
    try {
      final result = await backend.bangumiBatchState({
        'showIds': state.selected.toList(),
        'type': state.type,
      });
      body = result.body;
    } catch (e) {
      if (ref.mounted) ref.read(toastProvider.notifier).show('批量修改失败：$e');
      return;
    }
    if (!ref.mounted) return;
    if (body['ok'] != true) {
      ref.read(toastProvider.notifier).show('${body['error'] ?? '批量修改启动失败'}');
      return;
    }
    final job = body['job'] is Map
        ? Map<String, dynamic>.from(body['job'] as Map)
        : const <String, dynamic>{};
    final id = '${job['id'] ?? ''}';
    if (id.isEmpty) {
      ref.read(toastProvider.notifier).show('批量修改启动失败');
      return;
    }
    final skippedRaw = job['skipped'];
    final skipped = skippedRaw is List
        ? skippedRaw.length
        : (skippedRaw is num ? skippedRaw.toInt() : 0);
    final total = _n(job['total']);
    state = state.copyWith(
      jobId: id,
      running: true,
      stopping: false,
      total: total,
      progressText:
          '已排队 ${total > 0 ? total : state.selected.length} 部'
          '${skipped > 0 ? '，跳过 $skipped' : ''}…',
    );
    _schedulePoll(id, Duration.zero);
  }

  Future<void> onCancel() async {
    if (state.busy) {
      try {
        ref.read(backendProvider).bangumiBatchCancel();
      } catch (_) {}
      if (!ref.mounted) return;
      state = state.copyWith(stopping: true);
      ref.read(toastProvider.notifier).show('已停止剩余修改，当前一条完成后结束');
      return;
    }
    exitMode();
  }

  void _schedulePoll(String jobId, Duration delay) {
    final seq = ++_pollSeq;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_poll(jobId, seq)));
  }

  Future<void> _poll(String jobId, int seq) async {
    if (seq != _pollSeq || state.jobId != jobId || !ref.mounted) return;
    Map<String, dynamic>? job;
    try {
      final r = ref.read(backendProvider).bangumiBatchStatus();
      if (r['job'] is Map) job = Map<String, dynamic>.from(r['job'] as Map);
    } catch (_) {
      if (seq == _pollSeq && ref.mounted) {
        _schedulePoll(jobId, const Duration(milliseconds: 2000));
      }
      return;
    }
    if (seq != _pollSeq || state.jobId != jobId || !ref.mounted) return;
    if (job == null || '${job['id']}' != jobId) {
      ref.read(toastProvider.notifier).show('批量任务状态丢失（服务可能重启过）');
      _finishAndExit();
      return;
    }
    if (job['running'] == true) {
      final current = job['current'] is String ? job['current'] as String : '';
      final text =
          '正在修改 ${_n(job['done'])}/${_n(job['total'])} · 成功 ${_n(job['ok'])}'
          ' · 失败 ${_n(job['failed'])}${current.isNotEmpty ? ' · $current' : ''}';
      state = state.copyWith(
        running: true,
        progressText: text,
        total: _n(job['total']),
      );
      _schedulePoll(jobId, const Duration(milliseconds: 1200));
      return;
    }
    final ok = _n(job['ok']);
    final failed = _n(job['failed']);
    final skipped = _n(job['skipped']);
    final errors = job['errors'] is List ? job['errors'] as List : const [];
    ref
        .read(toastProvider.notifier)
        .show('批量修改完成：成功 $ok，失败 $failed${skipped > 0 ? '，跳过 $skipped' : ''}');
    if (errors.isNotEmpty) {
      final first = '${errors.first}';
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 1400), () {
          if (ref.mounted) {
            ref.read(toastProvider.notifier).show('失败示例：$first');
          }
        }),
      );
    }
    _finishAndExit();
    try {
      await ref.read(libraryDataProvider.notifier).refresh();
    } catch (_) {}
  }

  void _finishAndExit() {
    _pollSeq++;
    _timer?.cancel();
    _timer = null;
    state = BatchState(type: state.type);
  }

  /// 接回仍在运行的后台批量任务（旧版页面加载 1.2 秒后调用 `restoreBatchJob`）。
  Future<void> restore() async {
    if (!ref.mounted) return;
    try {
      final r = ref.read(backendProvider).bangumiBatchStatus();
      final raw = r['job'];
      if (raw is! Map) return;
      final job = Map<String, dynamic>.from(raw);
      if (job['running'] != true) return;
      final id = '${job['id']}';
      if (id.isEmpty) return;
      final current = job['current'] is String ? job['current'] as String : '';
      state = BatchState(
        mode: true,
        type: _n(job['type']),
        jobId: id,
        running: true,
        progressText:
            '正在修改 ${_n(job['done'])}/${_n(job['total'])} · 成功 ${_n(job['ok'])}'
            ' · 失败 ${_n(job['failed'])}${current.isNotEmpty ? ' · $current' : ''}',
        total: _n(job['total']),
      );
      _schedulePoll(id, Duration.zero);
    } catch (_) {}
  }
}
